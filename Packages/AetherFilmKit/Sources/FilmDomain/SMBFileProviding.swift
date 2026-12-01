import Foundation

public struct SMBShare: Equatable, Hashable, Sendable {
    public let name: String
    public let comment: String

    public init(name: String, comment: String = "") {
        self.name = name
        self.comment = comment
    }
}

public protocol SMBFileProviding: Sendable {
    func testConnection(_ connection: SMBConnection, credentials: SMBCredentials) async throws
    func listShares(_ connection: SMBConnection, credentials: SMBCredentials) async throws -> [SMBShare]
    func listDirectory(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> [MediaItem]
    func fileSize(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> Int64
    func readFile(_ connection: SMBConnection, credentials: SMBCredentials, path: String, range: Range<Int64>) async throws -> Data
}

public extension SMBFileProviding {
    func listShares(_ connection: SMBConnection, credentials: SMBCredentials) async throws -> [SMBShare] {
        []
    }
}

public protocol WebDAVFileProviding: SMBFileProviding {
    func testWebDAVConnection(_ connection: WebDAVConnection, password: String) async throws
    func listWebDAVDirectory(_ connection: WebDAVConnection, password: String, path: String) async throws -> [MediaItem]
    func webdavFileSize(_ connection: WebDAVConnection, password: String, path: String) async throws -> Int64
    func readWebDAVFile(_ connection: WebDAVConnection, password: String, path: String, range: Range<Int64>) async throws -> Data
}
