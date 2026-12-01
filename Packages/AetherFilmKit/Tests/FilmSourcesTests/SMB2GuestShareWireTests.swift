import Foundation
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
}
