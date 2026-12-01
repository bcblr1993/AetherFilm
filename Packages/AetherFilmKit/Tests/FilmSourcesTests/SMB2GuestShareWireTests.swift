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
