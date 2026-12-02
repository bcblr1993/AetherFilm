import Foundation
import FilmDomain

/// Protocol-agnostic bounded byte-range reader consumed by `SMBStreamingServer`.
/// Decouples HTTP loopback streaming from SMB-specific connection types.
public protocol ByteRangeReadable: Sendable {
    func read(range: Range<Int64>) async throws -> Data
}

public struct SMBByteRangeReader: ByteRangeReadable {
    private let provider: any SMBFileProviding
    private let connection: SMBConnection
    private let credentials: SMBCredentials
    private let path: String

    public init(
        provider: any SMBFileProviding,
        connection: SMBConnection,
        credentials: SMBCredentials,
        path: String
    ) {
        self.provider = provider
        self.connection = connection
        self.credentials = credentials
        self.path = path
    }

    public func read(range: Range<Int64>) async throws -> Data {
        try await provider.readFile(connection, credentials: credentials, path: path, range: range)
    }
}

public struct WebDAVByteRangeReader: ByteRangeReadable {
    private let provider: any WebDAVFileProviding
    private let connection: WebDAVConnection
    private let password: String
    private let path: String

    public init(
        provider: any WebDAVFileProviding,
        connection: WebDAVConnection,
        password: String,
        path: String
    ) {
        self.provider = provider
        self.connection = connection
        self.password = password
        self.path = path
    }

    public func read(range: Range<Int64>) async throws -> Data {
        try await provider.readWebDAVFile(connection, password: password, path: path, range: range)
    }
}
