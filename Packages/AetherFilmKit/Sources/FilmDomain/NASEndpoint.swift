import Foundation

public enum NASProtocolKind: String, Codable, Hashable, Sendable {
    case smb
    case webdav
}

/// Parses user-pasted NAS addresses such as `smb://user@host:445/share/dir`,
/// `https://user@host:5244/dav/Movies`, `\\host\share\dir`, or `host:port/share`.
/// Embedded passwords are stripped and never retained in the parsed result.
public struct ParsedNASEndpoint: Equatable, Hashable, Sendable {
    public let kind: NASProtocolKind
    public let host: String
    public let port: UInt16?
    public let share: String
    public let directory: String
    public let username: String
    public let useHTTPS: Bool

    public init(
        kind: NASProtocolKind,
        host: String,
        port: UInt16? = nil,
        share: String = "",
        directory: String = "",
        username: String = "",
        useHTTPS: Bool = false
    ) {
        self.kind = kind
        self.host = host
        self.port = port
        self.share = share
        self.directory = directory
        self.username = username
        self.useHTTPS = useHTTPS
    }

    public static func parse(_ raw: String, defaultProtocol: NASProtocolKind = .smb) -> ParsedNASEndpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }

        // Windows UNC path: \\host\share\sub\dir
        if trimmed.hasPrefix("\\\\") {
            let body = String(trimmed.dropFirst(2))
            let parts = body.split(separator: "\\", omittingEmptySubsequences: true).map(String.init)
            guard let hostPart = parts.first, !hostPart.isEmpty else { return nil }
            let (host, port) = splitHostPort(hostPart)
            guard isValidHost(host) else { return nil }
            let share = parts.count >= 2 ? parts[1] : ""
            let directory = parts.count >= 3 ? parts.dropFirst(2).joined(separator: "/") : ""
            guard let normalizedDir = try? SMBPath.normalized(directory) else { return nil }
            return ParsedNASEndpoint(
                kind: .smb,
                host: host,
                port: port,
                share: share,
                directory: normalizedDir,
                username: "",
                useHTTPS: false
            )
        }

        // Detect explicit scheme
        let kind: NASProtocolKind
        let useHTTPS: Bool
        let remainder: String
        if let schemeRange = trimmed.range(of: "://") {
            let scheme = trimmed[..<schemeRange.lowerBound].lowercased()
            remainder = String(trimmed[schemeRange.upperBound...])
            switch scheme {
            case "smb", "cifs":
                kind = .smb
                useHTTPS = false
            case "http", "dav":
                kind = .webdav
                useHTTPS = false
            case "https", "davs":
                kind = .webdav
                useHTTPS = true
            default:
                return nil
            }
        } else {
            kind = defaultProtocol
            useHTTPS = defaultProtocol == .webdav
            remainder = trimmed
        }

        guard !remainder.isEmpty else { return nil }

        // Separate authority from path (and ignore query/fragment if pasted from a browser URL)
        let withoutQueryOrFragment: String
        if let cutIndex = remainder.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            withoutQueryOrFragment = String(remainder[..<cutIndex])
        } else {
            withoutQueryOrFragment = remainder
        }

        let authority: String
        let rawPath: String
        if let slashIndex = withoutQueryOrFragment.firstIndex(of: "/") {
            authority = String(withoutQueryOrFragment[..<slashIndex])
            rawPath = String(withoutQueryOrFragment[slashIndex...])
        } else {
            authority = withoutQueryOrFragment
            rawPath = ""
        }

        guard !authority.isEmpty else { return nil }

        // Extract optional userinfo (user or user:pass or domain;user:pass), stripping password
        let username: String
        let hostPortPart: String
        if let atIndex = authority.lastIndex(of: "@") {
            let userInfo = String(authority[..<atIndex])
            hostPortPart = String(authority[authority.index(after: atIndex)...])
            let rawUser: String
            if let colon = userInfo.firstIndex(of: ":") {
                rawUser = String(userInfo[..<colon])
            } else {
                rawUser = userInfo
            }
            username = (rawUser.removingPercentEncoding ?? rawUser)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            username = ""
            hostPortPart = authority
        }

        let (host, port) = splitHostPort(hostPortPart)
        guard isValidHost(host) else { return nil }

        let decodedSegments = rawPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { segment -> String in
                let s = String(segment)
                return s.removingPercentEncoding ?? s
            }

        let share: String
        let directory: String
        switch kind {
        case .smb:
            if let first = decodedSegments.first {
                guard first != ".", first != "..", !first.contains("\\") else { return nil }
                share = first
                let tail = decodedSegments.dropFirst().joined(separator: "/")
                guard let normalizedDir = try? SMBPath.normalized(tail) else { return nil }
                directory = normalizedDir
            } else {
                share = ""
                directory = ""
            }
        case .webdav:
            share = ""
            let joined = decodedSegments.joined(separator: "/")
            guard let normalizedDir = try? SMBPath.normalized(joined) else { return nil }
            directory = normalizedDir
        }

        let resolvedHTTPS: Bool
        if kind == .webdav, !trimmed.contains("://"), let port {
            resolvedHTTPS = port == 443 || port == 5006
        } else {
            resolvedHTTPS = useHTTPS
        }

        return ParsedNASEndpoint(
            kind: kind,
            host: host,
            port: port,
            share: share,
            directory: directory,
            username: username,
            useHTTPS: resolvedHTTPS
        )
    }

    private static func splitHostPort(_ input: String) -> (String, UInt16?) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // IPv6 bracket notation: [::1]:445 or [::1]
        if trimmed.hasPrefix("[") {
            guard let closeBracket = trimmed.firstIndex(of: "]") else { return ("", nil) }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket])
            let after = trimmed[trimmed.index(after: closeBracket)...]
            if after.isEmpty {
                return (host, nil)
            }
            guard after.hasPrefix(":"),
                  let portValue = UInt16(after.dropFirst()),
                  portValue > 0 else {
                return ("", nil)
            }
            return (host, portValue)
        }

        // Plain IPv4 or hostname with optional :port
        if let colon = trimmed.lastIndex(of: ":"), trimmed.firstIndex(of: ":") == colon {
            let host = String(trimmed[..<colon])
            let portString = String(trimmed[trimmed.index(after: colon)...])
            guard !portString.isEmpty, let portValue = UInt16(portString), portValue > 0 else {
                return ("", nil)
            }
            return (host, portValue)
        }

        return (trimmed, nil)
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty,
              !host.contains("/"),
              !host.contains("\\"),
              !host.contains("@"),
              !host.contains(where: { $0.isWhitespace }) else {
            return false
        }
        return true
    }
}
