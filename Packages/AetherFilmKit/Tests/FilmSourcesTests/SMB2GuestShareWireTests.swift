import Foundation
@preconcurrency import Network
import Testing
import FilmDomain
@testable import FilmSources

@Suite struct SMB2GuestShareWireTests {
    @Test func buildsValidSMB2NegotiateAndTreeConnectPackets() throws {
        let neg = SMB2GuestShareWire.buildNegotiate()
        let negHeader = try SMB2GuestShareWire.parseHeader(neg)
        #expect(negHeader.command == 0x0000)
        // SMB 2.1 dialect 0x0210 at end of negotiate packet
        #expect(neg.suffix(2) == Data([0x10, 0x02]))

        let tree = SMB2GuestShareWire.buildTreeConnect(messageID: 3, sessionID: 42, host: "192.168.50.4")
        let treeHeader = try SMB2GuestShareWire.parseHeader(tree)
        #expect(treeHeader.command == 0x0003)
        #expect(treeHeader.sessionID == 42)
        // Verify UTF-16LE \\192.168.50.4\IPC$ is embedded without :445
        let uncUTF16 = Array("\\\\192.168.50.4\\IPC$".utf16)
        var expectedPath = Data()
        for unit in uncUTF16 {
            expectedPath.append(UInt8(unit & 0xFF))
            expectedPath.append(UInt8(unit >> 8))
        }
        #expect(tree.range(of: expectedPath) != nil)
    }

    @Test func parsesNetrShareEnumNDRStubAndFiltersSpecialShares() throws {
        var stub = Data()
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            Swift.withUnsafeBytes(of: &le) { stub.append(contentsOf: $0) }
        }
        func appendNDRString(_ s: String) {
            let units = Array((s + "\0").utf16)
            appendU32(UInt32(units.count)) // maxCount
            appendU32(0)                   // offset
            appendU32(UInt32(units.count)) // actualCount
            for u in units {
                stub.append(UInt8(u & 0xFF))
                stub.append(UInt8(u >> 8))
            }
            while stub.count % 4 != 0 { stub.append(0) }
        }

        // InfoStruct: Level 1, Switch 1, ContainerPtr != 0
        appendU32(1)
        appendU32(1)
        appendU32(0x0002_0004)
        // 3 entries: "nas" (DISKTREE), "IPC$" (STYPE_IPC | STYPE_SPECIAL), "Media" (DISKTREE)
        appendU32(3) // EntriesRead
        appendU32(0x0002_0008) // BufferPtr
        appendU32(3) // Conformant array MaxCount

        // Entry 0: nas
        appendU32(0x0002_0010); appendU32(0x0000_0000); appendU32(0x0002_0014)
        // Entry 1: IPC$
        appendU32(0x0002_0018); appendU32(0x8000_0003); appendU32(0x0002_001C)
        // Entry 2: Media
        appendU32(0x0002_0020); appendU32(0x0000_0000); appendU32(0x0000_0000)

        // Deferred strings in entry order
        appendNDRString("nas")
        appendNDRString("Raspberry Pi NAS")
        appendNDRString("IPC$")
        appendNDRString("IPC Service")
        appendNDRString("Media")

        // Trailing TotalEntries, ResumeHandle, WinError
        appendU32(3)
        appendU32(0)
        appendU32(0)

        let shares = try SMB2GuestShareWire.parseNetrShareEnumStub(stub)
        #expect(shares == [
            SMBShare(name: "Media", comment: ""),
            SMBShare(name: "nas", comment: "Raspberry Pi NAS")
        ])
    }

    @Test func rejectsTruncatedOrMalformedNDRStub() {
        #expect(throws: SMBError.self) {
            _ = try SMB2GuestShareWire.parseNetrShareEnumStub(Data([1, 0, 0, 0]))
        }
    }

    @Test func guestAuthPacketEncodesGuestUsernameAndAnonymousFallback() {
        let guestPacket = SMB2GuestShareWire.buildSessionSetupGuestAuth(messageID: 2, sessionID: 7, username: "guest")
        var guestUTF16 = Data()
        for unit in "guest".utf16 {
            guestUTF16.append(UInt8(unit & 0xFF))
            guestUTF16.append(UInt8(unit >> 8))
        }
        #expect(guestPacket.range(of: guestUTF16) != nil)

        let anonPacket = SMB2GuestShareWire.buildSessionSetupGuestAuth(messageID: 2, sessionID: 7, username: "")
        #expect(anonPacket.range(of: guestUTF16) == nil)
    }

    @Test func enumerateTimesOutPromptlyWhenPeerAcceptsAndNeverReplies() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params, on: .any)
        let queue = DispatchQueue(label: "com.aethernative.film.test-blackhole")
        let accepted = AcceptedConnectionsBox()
        listener.newConnectionHandler = { conn in
            accepted.append(conn)
            conn.start(queue: queue)
        }
        defer {
            listener.cancel()
            accepted.cancelAll()
        }

        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            let gate = PortGate(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let boundPort = listener.port {
                        gate.resume(.success(boundPort))
                    }
                case .failed(let err):
                    gate.resume(.failure(err))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }

        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: SMBError.timedOut) {
            _ = try await SMB2GuestShareEnumerator.enumerate(
                host: "127.0.0.1",
                port: Int(port.rawValue),
                timeout: 0.6
            )
        }
        let elapsed = start.duration(to: clock.now)
        #expect(elapsed < .seconds(1.5))
    }

    @Test func enumerateSkipsInterimStatusPendingFramesAndReturnsShares() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params, on: .any)
        let queue = DispatchQueue(label: "com.aethernative.film.test-status-pending")
        let accepted = AcceptedConnectionsBox()
        let stub = Self.makeNetrShareEnumStub(entries: [
            (name: "nas", type: 0x0000_0000, comment: ""),
            (name: "IPC$", type: 0x8000_0003, comment: "IPC Service"),
            (name: "Movies", type: 0x0000_0000, comment: "4K")
        ])

        listener.newConnectionHandler = { conn in
            accepted.append(conn)
            conn.start(queue: queue)
            MockSMB2PendingServer(connection: conn, enumStub: stub).start()
        }
        defer {
            listener.cancel()
            accepted.cancelAll()
        }

        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            let gate = PortGate(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let boundPort = listener.port {
                        gate.resume(.success(boundPort))
                    }
                case .failed(let err):
                    gate.resume(.failure(err))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }

        let shares = try await SMB2GuestShareEnumerator.enumerate(
            host: "127.0.0.1",
            port: Int(port.rawValue),
            timeout: 3
        )
        #expect(shares == [
            SMBShare(name: "Movies", comment: "4K"),
            SMBShare(name: "nas", comment: "")
        ])
    }

    private static func makeNetrShareEnumStub(entries: [(name: String, type: UInt32, comment: String)]) -> Data {
        var stub = Data()
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            Swift.withUnsafeBytes(of: &le) { stub.append(contentsOf: $0) }
        }
        func appendNDRString(_ s: String) {
            let units = Array((s + "\0").utf16)
            appendU32(UInt32(units.count))
            appendU32(0)
            appendU32(UInt32(units.count))
            for u in units {
                stub.append(UInt8(u & 0xFF))
                stub.append(UInt8(u >> 8))
            }
            while stub.count % 4 != 0 { stub.append(0) }
        }

        appendU32(1) // Level
        appendU32(1) // Switch
        appendU32(0x0002_0004) // ContainerPtr
        appendU32(UInt32(entries.count)) // EntriesRead
        appendU32(0x0002_0008) // BufferPtr
        appendU32(UInt32(entries.count)) // MaxCount

        for (idx, entry) in entries.enumerated() {
            let basePtr = UInt32(0x0002_0010 + idx * 8)
            appendU32(basePtr)
            appendU32(entry.type)
            appendU32(entry.comment.isEmpty ? 0 : basePtr + 4)
        }
        for entry in entries {
            appendNDRString(entry.name)
            if !entry.comment.isEmpty {
                appendNDRString(entry.comment)
            }
        }
        appendU32(UInt32(entries.count)) // TotalEntries
        appendU32(0) // ResumeHandle
        appendU32(0) // WinError
        return stub
    }
}

private final class MockSMB2PendingServer: @unchecked Sendable {
    private let connection: NWConnection
    private let enumStub: Data
    private var sessionSetupCount = 0
    private var ioctlCount = 0

    init(connection: NWConnection, enumStub: Data) {
        self.connection = connection
        self.enumStub = enumStub
    }

    func start() {
        handleNextFrame()
    }

    private func handleNextFrame() {
        readExact(4, accumulated: Data()) { [self] nbHeader in
            guard let nbHeader, nbHeader.count == 4 else { return }
            let len = (Int(nbHeader[1]) << 16) | (Int(nbHeader[2]) << 8) | Int(nbHeader[3])
            guard len >= 64 else { return }
            self.readExact(len, accumulated: Data()) { [self] req in
                guard let req, let header = try? SMB2GuestShareWire.parseHeader(req) else { return }
                let sessionID: UInt64 = 0x1122_3344_5566_7788
                let treeID: UInt32 = 0x0000_0007
                var wireBatch = Data()

                switch header.command {
                case 0x0000: // NEGOTIATE
                    wireBatch.append(Self.frame(Self.makeSMB2Header(status: 0, command: 0x0000)))
                case 0x0001: // SESSION_SETUP
                    self.sessionSetupCount += 1
                    let status: UInt32 = self.sessionSetupCount == 1
                        ? SMB2GuestShareWire.statusMoreProcessingRequired
                        : 0
                    wireBatch.append(Self.frame(Self.makeSMB2Header(status: status, command: 0x0001, sessionID: sessionID)))
                case 0x0003: // TREE_CONNECT
                    wireBatch.append(Self.frame(Self.makeSMB2Header(status: 0, command: 0x0003, treeID: treeID, sessionID: sessionID)))
                case 0x0005: // CREATE
                    var resp = Self.makeSMB2Header(status: 0, command: 0x0005, treeID: treeID, sessionID: sessionID)
                    resp.append(Data(count: 64))
                    resp.append(Data(repeating: 0xAB, count: 16))
                    wireBatch.append(Self.frame(resp))
                case 0x000B: // IOCTL FSCTL_PIPE_TRANSCEIVE
                    self.ioctlCount += 1
                    if self.ioctlCount == 1 {
                        // Emit 1 interim STATUS_PENDING frame before the real DCERPC BindAck
                        wireBatch.append(Self.frame(Self.makeInterimPending(command: 0x000B, sessionID: sessionID)))
                        var bindAck = Data([5, 0, 12, 0x03, 0x10, 0x00, 0x00, 0x00])
                        Self.appendU16LE(&bindAck, 24)
                        Self.appendU16LE(&bindAck, 0)
                        bindAck.append(Data(count: 12))
                        wireBatch.append(Self.frame(Self.makeIoctlResponse(command: 0x000B, treeID: treeID, sessionID: sessionID, output: bindAck)))
                    } else {
                        // Emit 2 interim STATUS_PENDING frames before the real NetrShareEnum response
                        wireBatch.append(Self.frame(Self.makeInterimPending(command: 0x000B, sessionID: sessionID)))
                        wireBatch.append(Self.frame(Self.makeInterimPending(command: 0x000B, sessionID: sessionID)))
                        var pdu = Data([5, 0, 2, 0x03, 0x10, 0x00, 0x00, 0x00])
                        Self.appendU16LE(&pdu, UInt16(24 + self.enumStub.count))
                        Self.appendU16LE(&pdu, 0)
                        Self.appendU32LE(&pdu, 2) // call_id
                        Self.appendU32LE(&pdu, UInt32(self.enumStub.count)) // alloc_hint
                        Self.appendU16LE(&pdu, 0) // p_cont_id
                        pdu.append(contentsOf: [0, 0]) // cancel_count + reserved
                        pdu.append(self.enumStub)
                        wireBatch.append(Self.frame(Self.makeIoctlResponse(command: 0x000B, treeID: treeID, sessionID: sessionID, output: pdu)))
                    }
                case 0x0006: // CLOSE
                    wireBatch.append(Self.frame(Self.makeSMB2Header(status: 0, command: 0x0006, treeID: treeID, sessionID: sessionID)))
                default:
                    return
                }

                self.connection.send(content: wireBatch, completion: .contentProcessed { [self] error in
                    guard error == nil else { return }
                    if header.command != 0x0006 {
                        self.handleNextFrame()
                    }
                })
            }
        }
    }

    private func readExact(_ length: Int, accumulated: Data, completion: @escaping @Sendable (Data?) -> Void) {
        let remaining = length - accumulated.count
        if remaining == 0 {
            completion(accumulated)
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [self] data, _, _, error in
            guard error == nil, let data, !data.isEmpty else {
                completion(nil)
                return
            }
            var next = accumulated
            next.append(data)
            self.readExact(length, accumulated: next, completion: completion)
        }
    }

    private static func appendU16LE(_ data: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendU32LE(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendU64LE(_ data: inout Data, _ v: UInt64) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func makeSMB2Header(
        status: UInt32,
        command: UInt16,
        flags: UInt32 = 0x0000_0001,
        messageID: UInt64 = 0,
        treeID: UInt32 = 0,
        sessionID: UInt64 = 0
    ) -> Data {
        var h = Data(capacity: 64)
        h.append(contentsOf: SMB2GuestShareWire.smb2Magic)
        appendU16LE(&h, 64)
        appendU16LE(&h, 0)
        appendU32LE(&h, status)
        appendU16LE(&h, command)
        appendU16LE(&h, 1)
        appendU32LE(&h, flags)
        appendU32LE(&h, 0)
        appendU64LE(&h, messageID)
        appendU32LE(&h, 0)
        appendU32LE(&h, treeID)
        appendU64LE(&h, sessionID)
        h.append(Data(count: 16))
        return h
    }

    private static func makeInterimPending(command: UInt16, sessionID: UInt64) -> Data {
        var pkt = makeSMB2Header(
            status: SMB2GuestShareWire.statusPending,
            command: command,
            flags: 0x0000_0003,
            sessionID: sessionID
        )
        appendU16LE(&pkt, 9)
        pkt.append(Data(count: 7))
        return pkt
    }

    private static func makeIoctlResponse(command: UInt16, treeID: UInt32, sessionID: UInt64, output: Data) -> Data {
        var pkt = makeSMB2Header(status: 0, command: command, treeID: treeID, sessionID: sessionID)
        appendU16LE(&pkt, 49)
        appendU16LE(&pkt, 0)
        appendU32LE(&pkt, 0x0011_C017)
        pkt.append(Data(repeating: 0xAB, count: 16))
        appendU32LE(&pkt, 0)
        appendU32LE(&pkt, 0)
        appendU32LE(&pkt, UInt32(64 + 48))
        appendU32LE(&pkt, UInt32(output.count))
        appendU32LE(&pkt, 0)
        appendU32LE(&pkt, 0)
        pkt.append(output)
        return pkt
    }

    private static func frame(_ payload: Data) -> Data {
        var out = Data(capacity: 4 + payload.count)
        let len = UInt32(payload.count)
        out.append(0x00)
        out.append(UInt8((len >> 16) & 0xFF))
        out.append(UInt8((len >> 8) & 0xFF))
        out.append(UInt8(len & 0xFF))
        out.append(payload)
        return out
    }
}

private final class PortGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<NWEndpoint.Port, any Error>?
    init(_ continuation: CheckedContinuation<NWEndpoint.Port, any Error>) { self.continuation = continuation }
    func resume(_ result: Result<NWEndpoint.Port, any Error>) {
        let cont = lock.withLock { () -> CheckedContinuation<NWEndpoint.Port, any Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        cont?.resume(with: result)
    }
}

private final class AcceptedConnectionsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    func append(_ conn: NWConnection) { lock.withLock { connections.append(conn) } }
    func cancelAll() {
        let all = lock.withLock {
            let copy = connections
            connections.removeAll()
            return copy
        }
        for c in all { c.cancel() }
    }
}
