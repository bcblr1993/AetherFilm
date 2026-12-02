import Foundation
@preconcurrency import Network
import FilmDomain

/// Lightweight read-only SMB 2.1 (`0x0210`) Guest `IPC$` `NetrShareEnum` (`srvsvc`) enumerator.
/// Works around `AMSMB2`/`libsmb2`'s SMB 3.1.1 guest `TREE_CONNECT` signing bug on Samba 4.x
/// so users can discover shares (e.g. `["nas"]`) before entering credentials.
enum SMB2GuestShareEnumerator {
    static let maxResponseBytes = 256 * 1_024

    static func enumerate(host: String, port: Int, timeout: TimeInterval = 4) async throws -> [SMBShare] {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0, port <= 65535 else {
            throw FilmError.invalidConnection
        }
        let boundedTimeout = max(0.5, min(timeout, 10))
        return try await withTimeout(seconds: boundedTimeout) {
            do {
                return try await enumerateOnce(host: host, port: nwPort, username: "guest")
            } catch let error as SMBError where error == .guestAccessDenied {
                try Task.checkCancellation()
                return try await enumerateOnce(host: host, port: nwPort, username: "")
            }
        }
    }

    private static func enumerateOnce(host: String, port: NWEndpoint.Port, username: String) async throws -> [SMBShare] {
        let queue = DispatchQueue(label: "com.aethernative.film.smb2-guest-enum")
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        return try await withTaskCancellationHandler {
            defer { connection.cancel() }
            try await connectTCP(connection, queue: queue)

            // 1. SMB2 NEGOTIATE (SMB 2.1 only)
            let negResp = try await transactSMB2(connection, packet: SMB2GuestShareWire.buildNegotiate())
            let negHeader = try SMB2GuestShareWire.parseHeader(negResp)
            guard negHeader.status == 0 else {
                throw SMBError.connectionFailed
            }

            // 2. SMB2 SESSION_SETUP Round 1 (NTLMSSP Negotiate)
            let ss1Resp = try await transactSMB2(connection, packet: SMB2GuestShareWire.buildSessionSetupNegotiate(messageID: 1))
            let ss1Header = try SMB2GuestShareWire.parseHeader(ss1Resp)
            guard ss1Header.status == SMB2GuestShareWire.statusMoreProcessingRequired || ss1Header.status == 0 else {
                throw mapGuestStatus(ss1Header.status)
            }
            let sessionID = ss1Header.sessionID

            // 3. SMB2 SESSION_SETUP Round 2 (NTLMSSP Guest / Anonymous Auth)
            if ss1Header.status == SMB2GuestShareWire.statusMoreProcessingRequired {
                let ss2Resp = try await transactSMB2(
                    connection,
                    packet: SMB2GuestShareWire.buildSessionSetupGuestAuth(
                        messageID: 2,
                        sessionID: sessionID,
                        username: username
                    )
                )
                let ss2Header = try SMB2GuestShareWire.parseHeader(ss2Resp)
                guard ss2Header.status == 0 else {
                    throw mapGuestStatus(ss2Header.status)
                }
            }

            // 4. SMB2 TREE_CONNECT to \\host\IPC$
            let tcResp = try await transactSMB2(
                connection,
                packet: SMB2GuestShareWire.buildTreeConnect(messageID: 3, sessionID: sessionID, host: host)
            )
            let tcHeader = try SMB2GuestShareWire.parseHeader(tcResp)
            guard tcHeader.status == 0 else {
                throw mapGuestStatus(tcHeader.status)
            }
            let treeID = tcHeader.treeID

            // 5. SMB2 CREATE named pipe "srvsvc"
            let createResp = try await transactSMB2(
                connection,
                packet: SMB2GuestShareWire.buildCreateSrvsvc(messageID: 4, sessionID: sessionID, treeID: treeID)
            )
            let createHeader = try SMB2GuestShareWire.parseHeader(createResp)
            guard createHeader.status == 0 else {
                throw mapGuestStatus(createHeader.status)
            }
            let fileID = try SMB2GuestShareWire.parseCreateFileID(createResp)

            // 6. DCERPC Bind to srvsvc v3.0 via FSCTL_PIPE_TRANSCEIVE
            let bindPDU = SMB2GuestShareWire.buildDCERPCBind()
            let bindResp = try await transactSMB2(
                connection,
                packet: SMB2GuestShareWire.buildPipeTransceive(
                    messageID: 5,
                    sessionID: sessionID,
                    treeID: treeID,
                    fileID: fileID,
                    payload: bindPDU
                )
            )
            let bindHeader = try SMB2GuestShareWire.parseHeader(bindResp)
            guard bindHeader.status == 0 else {
                throw SMBError.invalidResponse
            }
            let bindOutput = try SMB2GuestShareWire.parseIoctlOutput(bindResp)
            try SMB2GuestShareWire.verifyDCERPCBindAck(bindOutput)

            // 7. DCERPC Request NetrShareEnum (Level 1)
            let enumPDU = SMB2GuestShareWire.buildNetrShareEnumRequest(host: host)
            let enumResp = try await transactSMB2(
                connection,
                packet: SMB2GuestShareWire.buildPipeTransceive(
                    messageID: 6,
                    sessionID: sessionID,
                    treeID: treeID,
                    fileID: fileID,
                    payload: enumPDU
                )
            )
            let enumHeader = try SMB2GuestShareWire.parseHeader(enumResp)
            guard enumHeader.status == 0 || enumHeader.status == SMB2GuestShareWire.statusBufferOverflow else {
                throw mapGuestStatus(enumHeader.status)
            }
            let firstFrag = try SMB2GuestShareWire.parseIoctlOutput(enumResp)
            var (stubPayload, isLastFrag) = try SMB2GuestShareWire.extractDCERPCResponseStub(firstFrag)

            var nextMessageID: UInt64 = 7
            while !isLastFrag && stubPayload.count < maxResponseBytes && nextMessageID < 32 {
                let readResp = try await transactSMB2(
                    connection,
                    packet: SMB2GuestShareWire.buildReadPipe(
                        messageID: nextMessageID,
                        sessionID: sessionID,
                        treeID: treeID,
                        fileID: fileID,
                        length: 16_384
                    )
                )
                nextMessageID += 1
                let readHeader = try SMB2GuestShareWire.parseHeader(readResp)
                guard readHeader.status == 0 || readHeader.status == SMB2GuestShareWire.statusBufferOverflow else {
                    break
                }
                let frag = try SMB2GuestShareWire.parseReadOutput(readResp)
                let (fragStub, last) = try SMB2GuestShareWire.extractDCERPCResponseStub(frag)
                stubPayload.append(fragStub)
                isLastFrag = last
            }

            // Best-effort SMB2 CLOSE
            let closePacket = SMB2GuestShareWire.buildClose(
                messageID: nextMessageID,
                sessionID: sessionID,
                treeID: treeID,
                fileID: fileID
            )
            _ = try? await transactSMB2(connection, packet: closePacket)

            return try SMB2GuestShareWire.parseNetrShareEnumStub(stubPayload)
        } onCancel: {
            connection.cancel()
        }
    }

    private static func mapGuestStatus(_ status: UInt32) -> SMBError {
        switch status {
        case SMB2GuestShareWire.statusAccessDenied,
             SMB2GuestShareWire.statusLogonFailure:
            return .guestAccessDenied
        default:
            return .connectionFailed
        }
    }

    private static func connectTCP(_ connection: NWConnection, queue: DispatchQueue) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let gate = OnceContinuationGate(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.resume(.success(()))
                case .waiting(let error):
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        gate.resume(.failure(SMBError.localNetworkPermissionDenied))
                    } else if case .posix(let code) = error, code == .ECONNREFUSED {
                        gate.resume(.failure(SMBError.connectionFailed))
                    }
                case .failed:
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        gate.resume(.failure(SMBError.localNetworkPermissionDenied))
                    } else {
                        gate.resume(.failure(SMBError.connectionFailed))
                    }
                case .cancelled:
                    gate.resume(.failure(CancellationError()))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    private final class OnceContinuationGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, any Error>?

        init(_ continuation: CheckedContinuation<Void, any Error>) {
            self.continuation = continuation
        }

        func resume(_ result: Result<Void, any Error>) {
            let cont = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                defer { self.continuation = nil }
                return self.continuation
            }
            cont?.resume(with: result)
        }
    }

    private static func transactSMB2(_ connection: NWConnection, packet: Data) async throws -> Data {
        var framed = Data(capacity: 4 + packet.count)
        let len = UInt32(packet.count)
        framed.append(0x00)
        framed.append(UInt8((len >> 16) & 0xFF))
        framed.append(UInt8((len >> 8) & 0xFF))
        framed.append(UInt8(len & 0xFF))
        framed.append(packet)

        try await sendAll(connection, data: framed)
        for _ in 0..<8 {
            let nbHeader = try await receiveExact(connection, length: 4)
            let payloadLen = (Int(nbHeader[1]) << 16) | (Int(nbHeader[2]) << 8) | Int(nbHeader[3])
            guard payloadLen >= 64, payloadLen <= maxResponseBytes else {
                throw SMBError.invalidResponse
            }
            let response = try await receiveExact(connection, length: payloadLen)
            let header = try SMB2GuestShareWire.parseHeader(response)
            // Samba 4.x may emit interim async STATUS_PENDING (0x00000103) frames on named-pipe
            // IOCTL/FSCTL_PIPE_TRANSCEIVE before delivering the real reply frame.
            if header.status == SMB2GuestShareWire.statusPending {
                continue
            }
            return response
        }
        throw SMBError.invalidResponse
    }

    private static func sendAll(_ connection: NWConnection, data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if error != nil {
                    continuation.resume(throwing: SMBError.connectionFailed)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private static func receiveExact(_ connection: NWConnection, length: Int) async throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(length)
        while buffer.count < length {
            try Task.checkCancellation()
            let remaining = length - buffer.count
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, error in
                    if error != nil {
                        continuation.resume(throwing: SMBError.connectionFailed)
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(throwing: SMBError.connectionFailed)
                    } else {
                        continuation.resume(throwing: SMBError.invalidResponse)
                    }
                }
            }
            buffer.append(chunk)
        }
        return buffer
    }

    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .milliseconds(Int(seconds * 1_000)))
                throw SMBError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }
}

/// Pure, bounds-checked SMB2 + DCERPC + NDR packet builder and parser for guest share discovery.
enum SMB2GuestShareWire {
    static let smb2Magic: [UInt8] = [0xFE, 0x53, 0x4D, 0x42]
    static let statusPending: UInt32 = 0x0000_0103
    static let statusMoreProcessingRequired: UInt32 = 0xC000_0016
    static let statusAccessDenied: UInt32 = 0xC000_0022
    static let statusLogonFailure: UInt32 = 0xC000_006D
    static let statusBufferOverflow: UInt32 = 0x8000_0005

    struct Header: Equatable, Sendable {
        let status: UInt32
        let command: UInt16
        let treeID: UInt32
        let sessionID: UInt64
    }

    static func buildHeader(
        command: UInt16,
        messageID: UInt64,
        sessionID: UInt64 = 0,
        treeID: UInt32 = 0,
        creditCharge: UInt16 = 1
    ) -> Data {
        var data = Data(capacity: 64)
        data.append(contentsOf: smb2Magic)
        data.appendLE(UInt16(64))        // StructureSize
        data.appendLE(creditCharge)      // CreditCharge
        data.appendLE(UInt32(0))         // Status
        data.appendLE(command)           // Command
        data.appendLE(UInt16(128))       // CreditRequest
        data.appendLE(UInt32(0))         // Flags (unsigned)
        data.appendLE(UInt32(0))         // NextCommand
        data.appendLE(messageID)         // MessageId
        data.appendLE(UInt32(0))         // Reserved / ProcessId
        data.appendLE(treeID)            // TreeId
        data.appendLE(sessionID)         // SessionId
        data.append(Data(count: 16))     // Signature
        return data
    }

    static func parseHeader(_ packet: Data) throws -> Header {
        guard packet.count >= 64,
              packet[0] == smb2Magic[0], packet[1] == smb2Magic[1],
              packet[2] == smb2Magic[2], packet[3] == smb2Magic[3] else {
            throw SMBError.invalidResponse
        }
        return Header(
            status: packet.readUInt32LE(at: 8),
            command: packet.readUInt16LE(at: 12),
            treeID: packet.readUInt32LE(at: 36),
            sessionID: packet.readUInt64LE(at: 40)
        )
    }

    static func buildNegotiate() -> Data {
        var packet = buildHeader(command: 0x0000, messageID: 0, creditCharge: 0)
        packet.appendLE(UInt16(36))      // StructureSize
        packet.appendLE(UInt16(1))       // DialectCount
        packet.appendLE(UInt16(0x0001))  // SecurityMode: signing enabled
        packet.appendLE(UInt16(0))       // Reserved
        packet.appendLE(UInt32(0))       // Capabilities
        var uuid = UUID().uuid
        withUnsafeBytes(of: &uuid) { packet.append(contentsOf: $0) } // ClientGuid (16B)
        packet.appendLE(UInt64(0))       // ClientStartTime
        packet.appendLE(UInt16(0x0210))  // Dialect: SMB 2.1
        return packet
    }

    static func buildSessionSetupNegotiate(messageID: UInt64) -> Data {
        var ntlm = Data(capacity: 32)
        ntlm.append(contentsOf: "NTLMSSP\0".utf8)
        ntlm.appendLE(UInt32(1))             // NTLMSSP_NEGOTIATE
        ntlm.appendLE(UInt32(0x0008_0205))   // UNICODE | REQUEST_TARGET | NTLM | EXTENDED_SESSIONSECURITY
        ntlm.append(Data(count: 16))         // Empty Domain + Workstation fields
        return buildSessionSetup(messageID: messageID, sessionID: 0, securityBuffer: ntlm)
    }

    static func buildSessionSetupGuestAuth(messageID: UInt64, sessionID: UInt64, username: String = "guest") -> Data {
        let userBytes = utf16LE(username)
        let payloadOffset: UInt32 = 64
        var ntlm = Data(capacity: 64 + userBytes.count)
        ntlm.append(contentsOf: "NTLMSSP\0".utf8)
        ntlm.appendLE(UInt32(3))             // NTLMSSP_AUTH (guest / anonymous)
        // 1. LmChallengeResponse (empty)
        ntlm.appendLE(UInt16(0)); ntlm.appendLE(UInt16(0)); ntlm.appendLE(payloadOffset)
        // 2. NtChallengeResponse (empty)
        ntlm.appendLE(UInt16(0)); ntlm.appendLE(UInt16(0)); ntlm.appendLE(payloadOffset)
        // 3. DomainName (empty)
        ntlm.appendLE(UInt16(0)); ntlm.appendLE(UInt16(0)); ntlm.appendLE(payloadOffset)
        // 4. UserName (UTF-16LE "guest" or empty for anonymous)
        ntlm.appendLE(UInt16(userBytes.count))
        ntlm.appendLE(UInt16(userBytes.count))
        ntlm.appendLE(payloadOffset)
        // 5. Workstation (empty)
        let endOffset = payloadOffset + UInt32(userBytes.count)
        ntlm.appendLE(UInt16(0)); ntlm.appendLE(UInt16(0)); ntlm.appendLE(endOffset)
        // 6. EncryptedRandomSessionKey (empty)
        ntlm.appendLE(UInt16(0)); ntlm.appendLE(UInt16(0)); ntlm.appendLE(endOffset)
        // NegotiateFlags
        ntlm.appendLE(UInt32(0x0000_0205))   // UNICODE | REQUEST_TARGET | NTLM
        ntlm.append(userBytes)
        return buildSessionSetup(messageID: messageID, sessionID: sessionID, securityBuffer: ntlm)
    }

    private static func buildSessionSetup(messageID: UInt64, sessionID: UInt64, securityBuffer: Data) -> Data {
        var packet = buildHeader(command: 0x0001, messageID: messageID, sessionID: sessionID)
        packet.appendLE(UInt16(25))                      // StructureSize
        packet.append(UInt8(0))                          // Flags
        packet.append(UInt8(0x01))                       // SecurityMode
        packet.appendLE(UInt32(0))                       // Capabilities
        packet.appendLE(UInt32(0))                       // Channel
        packet.appendLE(UInt16(64 + 24))                 // SecurityBufferOffset
        packet.appendLE(UInt16(securityBuffer.count))    // SecurityBufferLength
        packet.appendLE(UInt64(0))                       // PreviousSessionId
        packet.append(securityBuffer)
        return packet
    }

    static func buildTreeConnect(messageID: UInt64, sessionID: UInt64, host: String) -> Data {
        let uncBytes = utf16LE("\\\\\(host)\\IPC$")
        var packet = buildHeader(command: 0x0003, messageID: messageID, sessionID: sessionID)
        packet.appendLE(UInt16(9))               // StructureSize
        packet.appendLE(UInt16(0))               // Reserved
        packet.appendLE(UInt16(64 + 8))          // PathOffset
        packet.appendLE(UInt16(uncBytes.count))  // PathLength
        packet.append(uncBytes)
        return packet
    }

    static func buildCreateSrvsvc(messageID: UInt64, sessionID: UInt64, treeID: UInt32) -> Data {
        let nameBytes = utf16LE("srvsvc")
        var packet = buildHeader(command: 0x0005, messageID: messageID, sessionID: sessionID, treeID: treeID)
        packet.appendLE(UInt16(57))              // StructureSize
        packet.append(UInt8(0))                  // SecurityFlags
        packet.append(UInt8(0))                  // RequestedOplockLevel
        packet.appendLE(UInt32(2))               // ImpersonationLevel: Impersonation
        packet.appendLE(UInt64(0))               // SmbCreateFlags
        packet.appendLE(UInt64(0))               // Reserved
        packet.appendLE(UInt32(0x0012_019F))     // DesiredAccess
        packet.appendLE(UInt32(0))               // FileAttributes
        packet.appendLE(UInt32(0x0000_0007))     // ShareAccess: R|W|D
        packet.appendLE(UInt32(1))               // CreateDisposition: FILE_OPEN
        packet.appendLE(UInt32(0))               // CreateOptions
        packet.appendLE(UInt16(64 + 56))         // NameOffset
        packet.appendLE(UInt16(nameBytes.count)) // NameLength
        packet.appendLE(UInt32(0))               // CreateContextsOffset
        packet.appendLE(UInt32(0))               // CreateContextsLength
        packet.append(nameBytes)
        return packet
    }

    static func parseCreateFileID(_ packet: Data) throws -> Data {
        guard packet.count >= 64 + 80 else { throw SMBError.invalidResponse }
        return packet.subdata(in: 128..<144)
    }

    static func buildPipeTransceive(
        messageID: UInt64,
        sessionID: UInt64,
        treeID: UInt32,
        fileID: Data,
        payload: Data
    ) -> Data {
        var packet = buildHeader(command: 0x000B, messageID: messageID, sessionID: sessionID, treeID: treeID)
        packet.appendLE(UInt16(57))              // StructureSize
        packet.appendLE(UInt16(0))               // Reserved
        packet.appendLE(UInt32(0x0011_C017))     // FSCTL_PIPE_TRANSCEIVE
        packet.append(fileID)                    // FileId (16B)
        packet.appendLE(UInt32(64 + 56))         // InputOffset
        packet.appendLE(UInt32(payload.count))   // InputCount
        packet.appendLE(UInt32(0))               // MaxInputResponse
        packet.appendLE(UInt32(0))               // OutputOffset
        packet.appendLE(UInt32(0))               // OutputCount
        packet.appendLE(UInt32(65_536))          // MaxOutputResponse
        packet.appendLE(UInt32(0x0000_0001))     // Flags: SMB2_0_IOCTL_IS_FSCTL
        packet.appendLE(UInt32(0))               // Reserved2
        packet.append(payload)
        return packet
    }

    static func parseIoctlOutput(_ packet: Data) throws -> Data {
        guard packet.count >= 64 + 48 else { throw SMBError.invalidResponse }
        let outOffset = Int(packet.readUInt32LE(at: 64 + 32))
        let outCount = Int(packet.readUInt32LE(at: 64 + 36))
        guard outOffset >= 64, outCount > 0, outOffset + outCount <= packet.count else {
            throw SMBError.invalidResponse
        }
        return packet.subdata(in: outOffset..<(outOffset + outCount))
    }

    static func buildReadPipe(
        messageID: UInt64,
        sessionID: UInt64,
        treeID: UInt32,
        fileID: Data,
        length: UInt32
    ) -> Data {
        var packet = buildHeader(command: 0x0008, messageID: messageID, sessionID: sessionID, treeID: treeID)
        packet.appendLE(UInt16(49))      // StructureSize
        packet.append(UInt8(0))          // Padding
        packet.append(UInt8(0))          // Flags
        packet.appendLE(length)          // Length
        packet.appendLE(UInt64(0))       // Offset
        packet.append(fileID)            // FileId (16B)
        packet.appendLE(UInt32(0))       // MinimumCount
        packet.appendLE(UInt32(0))       // Channel
        packet.appendLE(UInt32(0))       // RemainingBytes
        packet.appendLE(UInt16(0))       // ReadChannelInfoOffset
        packet.appendLE(UInt16(0))       // ReadChannelInfoLength
        packet.append(UInt8(0))          // Buffer (1 byte required)
        return packet
    }

    static func parseReadOutput(_ packet: Data) throws -> Data {
        guard packet.count >= 64 + 16 else { throw SMBError.invalidResponse }
        let dataOffset = Int(packet[64 + 2])
        let dataLength = Int(packet.readUInt32LE(at: 64 + 4))
        guard dataOffset >= 64, dataLength > 0, dataOffset + dataLength <= packet.count else {
            throw SMBError.invalidResponse
        }
        return packet.subdata(in: dataOffset..<(dataOffset + dataLength))
    }

    static func buildClose(messageID: UInt64, sessionID: UInt64, treeID: UInt32, fileID: Data) -> Data {
        var packet = buildHeader(command: 0x0006, messageID: messageID, sessionID: sessionID, treeID: treeID)
        packet.appendLE(UInt16(24))      // StructureSize
        packet.appendLE(UInt16(0))       // Flags
        packet.appendLE(UInt32(0))       // Reserved
        packet.append(fileID)            // FileId (16B)
        return packet
    }

    // MARK: - DCERPC / NDR

    static func buildDCERPCBind() -> Data {
        var pdu = Data(capacity: 72)
        pdu.append(contentsOf: [5, 0, 11, 0x03])            // v5.0, Bind (11), FIRST|LAST
        pdu.append(contentsOf: [0x10, 0x00, 0x00, 0x00])    // Little-endian NDR
        pdu.appendLE(UInt16(72))                            // frag_length
        pdu.appendLE(UInt16(0))                             // auth_length
        pdu.appendLE(UInt32(1))                             // call_id
        pdu.appendLE(UInt16(4280))                          // max_xmit_frag
        pdu.appendLE(UInt16(4280))                          // max_recv_frag
        pdu.appendLE(UInt32(0))                             // assoc_group_id
        pdu.append(contentsOf: [1, 0, 0, 0])                // n_context_elem = 1
        pdu.appendLE(UInt16(0))                             // p_cont_id = 0
        pdu.append(contentsOf: [1, 0])                      // n_transfer_syn = 1
        // srvsvc UUID: 4b324fc8-1670-01d3-1278-5a47bf6ee188 v3.0
        pdu.append(contentsOf: [
            0xC8, 0x4F, 0x32, 0x4B, 0x70, 0x16, 0xD3, 0x01,
            0x12, 0x78, 0x5A, 0x47, 0xBF, 0x6E, 0xE1, 0x88
        ])
        pdu.appendLE(UInt32(3))
        // NDR transfer syntax: 8a885d04-1ceb-11c9-9fe8-08002b104860 v2.0
        pdu.append(contentsOf: [
            0x04, 0x5D, 0x88, 0x8A, 0xEB, 0x1C, 0xC9, 0x11,
            0x9F, 0xE8, 0x08, 0x00, 0x2B, 0x10, 0x48, 0x60
        ])
        pdu.appendLE(UInt32(2))
        return pdu
    }

    static func verifyDCERPCBindAck(_ data: Data) throws {
        // PTYPE == 12 (BindAck)
        guard data.count >= 24, data[0] == 5, data[2] == 12 else {
            throw SMBError.invalidResponse
        }
    }

    static func buildNetrShareEnumRequest(host: String) -> Data {
        var stub = Data()
        // ServerName: unique pointer to conformant varying UTF-16LE string "\\<host>\0"
        let serverStr = "\\\\\(host)\0"
        let serverUnits = Array(serverStr.utf16)
        stub.appendLE(UInt32(0x0002_0000))              // Referent ID
        stub.appendLE(UInt32(serverUnits.count))        // MaxCount
        stub.appendLE(UInt32(0))                        // Offset
        stub.appendLE(UInt32(serverUnits.count))        // ActualCount
        for unit in serverUnits { stub.appendLE(unit) }
        while stub.count % 4 != 0 { stub.append(0) }

        // InfoStruct: Level = 1, Union switch = 1, SHARE_INFO_1_CONTAINER* -> { 0, NULL }
        stub.appendLE(UInt32(1))                        // Level
        stub.appendLE(UInt32(1))                        // Switch
        stub.appendLE(UInt32(0x0002_0004))              // Container ptr
        stub.appendLE(UInt32(0))                        // EntriesRead
        stub.appendLE(UInt32(0))                        // Buffer ptr (NULL)

        // PreferedMaximumLength
        stub.appendLE(UInt32(0xFFFF_FFFF))

        // ResumeHandle: unique pointer -> 0
        stub.appendLE(UInt32(0x0002_0008))
        stub.appendLE(UInt32(0))

        var pdu = Data(capacity: 24 + stub.count)
        pdu.append(contentsOf: [5, 0, 0, 0x03])         // v5.0, Request (0), FIRST|LAST
        pdu.append(contentsOf: [0x10, 0x00, 0x00, 0x00])
        pdu.appendLE(UInt16(24 + stub.count))           // frag_length
        pdu.appendLE(UInt16(0))                         // auth_length
        pdu.appendLE(UInt32(2))                         // call_id
        pdu.appendLE(UInt32(stub.count))                // alloc_hint
        pdu.appendLE(UInt16(0))                         // p_cont_id
        pdu.appendLE(UInt16(15))                        // opnum = 15 (NetrShareEnum)
        pdu.append(stub)
        return pdu
    }

    static func extractDCERPCResponseStub(_ pdu: Data) throws -> (stub: Data, isLastFragment: Bool) {
        guard pdu.count >= 24, pdu[0] == 5, pdu[2] == 2 else { // PTYPE == 2 (Response)
            throw SMBError.invalidResponse
        }
        let flags = pdu[3]
        let fragLength = Int(pdu.readUInt16LE(at: 8))
        let authLength = Int(pdu.readUInt16LE(at: 10))
        guard fragLength >= 24, fragLength <= pdu.count, fragLength - 24 >= authLength else {
            throw SMBError.invalidResponse
        }
        let stubEnd = fragLength - authLength
        return (pdu.subdata(in: 24..<stubEnd), (flags & 0x02) != 0)
    }

    static func parseNetrShareEnumStub(_ stub: Data) throws -> [SMBShare] {
        var cursor = NDRCursor(data: stub)
        let level = try cursor.readUInt32()
        let switchVal = try cursor.readUInt32()
        guard level == 1, switchVal == 1 else { throw SMBError.invalidResponse }

        let containerPtr = try cursor.readUInt32()
        guard containerPtr != 0 else { return [] }

        let entriesRead = Int(try cursor.readUInt32())
        let bufferPtr = try cursor.readUInt32()
        guard entriesRead > 0, entriesRead <= 4_096, bufferPtr != 0 else { return [] }

        let maxCount = Int(try cursor.readUInt32())
        guard maxCount >= entriesRead, maxCount <= 4_096 else { throw SMBError.invalidResponse }

        struct RawEntry {
            let namePtr: UInt32
            let type: UInt32
            let remarkPtr: UInt32
        }

        var rawEntries: [RawEntry] = []
        rawEntries.reserveCapacity(entriesRead)
        for _ in 0..<entriesRead {
            let namePtr = try cursor.readUInt32()
            let type = try cursor.readUInt32()
            let remarkPtr = try cursor.readUInt32()
            rawEntries.append(RawEntry(namePtr: namePtr, type: type, remarkPtr: remarkPtr))
        }

        var shares: [SMBShare] = []
        for entry in rawEntries {
            let name = entry.namePtr != 0 ? try cursor.readConformantVaryingUTF16String() : ""
            let remark = entry.remarkPtr != 0 ? try cursor.readConformantVaryingUTF16String() : ""
            let isSpecial = (entry.type & 0x8000_0000) != 0
            let baseType = entry.type & 0x0FFF_FFFF
            // STYPE_DISKTREE == 0
            guard !isSpecial, baseType == 0, !name.isEmpty, !name.hasSuffix("$") else {
                continue
            }
            shares.append(SMBShare(name: name, comment: remark))
        }
        return shares.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func utf16LE(_ string: String) -> Data {
        var data = Data(capacity: string.utf16.count * 2)
        for unit in string.utf16 {
            data.appendLE(unit)
        }
        return data
    }
}

private struct NDRCursor {
    let data: Data
    var offset: Int = 0

    mutating func align(_ boundary: Int) {
        let rem = offset % boundary
        if rem != 0 {
            offset += boundary - rem
        }
    }

    mutating func readUInt32() throws -> UInt32 {
        align(4)
        guard offset + 4 <= data.count else { throw SMBError.invalidResponse }
        let val = data.readUInt32LE(at: offset)
        offset += 4
        return val
    }

    mutating func readConformantVaryingUTF16String() throws -> String {
        align(4)
        let maxCount = Int(try readUInt32())
        let strOffset = Int(try readUInt32())
        let actualCount = Int(try readUInt32())
        guard maxCount >= 0, strOffset >= 0, actualCount >= 0, actualCount <= maxCount, actualCount <= 1_024 else {
            throw SMBError.invalidResponse
        }
        let byteLen = actualCount * 2
        guard offset + byteLen <= data.count else { throw SMBError.invalidResponse }
        var units: [UInt16] = []
        units.reserveCapacity(actualCount)
        for i in 0..<actualCount {
            let lo = UInt16(data[offset + i * 2])
            let hi = UInt16(data[offset + i * 2 + 1])
            units.append(lo | (hi << 8))
        }
        offset += byteLen
        while units.last == 0 { _ = units.popLast() }
        return String(decoding: units, as: UTF16.self)
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt64) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readUInt16LE(at index: Int) -> UInt16 {
        let base = startIndex + index
        return UInt16(self[base]) | (UInt16(self[base + 1]) << 8)
    }

    func readUInt32LE(at index: Int) -> UInt32 {
        let base = startIndex + index
        return UInt32(self[base])
            | (UInt32(self[base + 1]) << 8)
            | (UInt32(self[base + 2]) << 16)
            | (UInt32(self[base + 3]) << 24)
    }

    func readUInt64LE(at index: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(at: index))
        let hi = UInt64(readUInt32LE(at: index + 4))
        return lo | (hi << 32)
    }
}
