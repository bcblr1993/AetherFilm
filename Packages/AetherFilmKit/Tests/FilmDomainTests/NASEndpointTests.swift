import Foundation
import Testing
@testable import FilmDomain

@Suite struct NASEndpointTests {
    @Test func parsesSMBURLAndStripsEmbeddedPassword() throws {
        let parsed = try #require(ParsedNASEndpoint.parse("smb://chenyn:super-secret@192.168.50.4:445/nas/videos/4K"))
        #expect(parsed.kind == .smb)
        #expect(parsed.host == "192.168.50.4")
        #expect(parsed.port == 445)
        #expect(parsed.share == "nas")
        #expect(parsed.directory == "videos/4K")
        #expect(parsed.username == "chenyn")
        #expect(parsed.useHTTPS == false)
    }

    @Test func parsesWebDAVHTTPAndHTTPSURLs() throws {
        let http = try #require(ParsedNASEndpoint.parse("http://viewer:pw@192.168.50.4:5244/dav/Movies"))
        #expect(http.kind == .webdav)
        #expect(http.host == "192.168.50.4")
        #expect(http.port == 5244)
        #expect(http.share.isEmpty)
        #expect(http.directory == "dav/Movies")
        #expect(http.username == "viewer")
        #expect(http.useHTTPS == false)

        let https = try #require(ParsedNASEndpoint.parse("https://admin@nas.local/webdav/%E7%94%B5%E5%BD%B1"))
        #expect(https.kind == .webdav)
        #expect(https.host == "nas.local")
        #expect(https.port == nil)
        #expect(https.directory == "webdav/电影")
        #expect(https.username == "admin")
        #expect(https.useHTTPS == true)
    }

    @Test func parsesBareHostPortShareAndUNCAndIPv6() throws {
        let bareSMB = try #require(ParsedNASEndpoint.parse("192.168.50.4:1445/nas/videos", defaultProtocol: .smb))
        #expect(bareSMB.kind == .smb)
        #expect(bareSMB.host == "192.168.50.4")
        #expect(bareSMB.port == 1445)
        #expect(bareSMB.share == "nas")
        #expect(bareSMB.directory == "videos")

        let bareWebDAV = try #require(ParsedNASEndpoint.parse("192.168.50.4:5244/dav", defaultProtocol: .webdav))
        #expect(bareWebDAV.kind == .webdav)
        #expect(bareWebDAV.port == 5244)
        #expect(bareWebDAV.directory == "dav")
        #expect(bareWebDAV.useHTTPS == false)

        let unc = try #require(ParsedNASEndpoint.parse("\\\\192.168.50.4\\nas\\videos"))
        #expect(unc.kind == .smb)
        #expect(unc.host == "192.168.50.4")
        #expect(unc.share == "nas")
        #expect(unc.directory == "videos")

        let ipv6 = try #require(ParsedNASEndpoint.parse("smb://[::1]:445/nas"))
        #expect(ipv6.host == "::1")
        #expect(ipv6.port == 445)
        #expect(ipv6.share == "nas")
    }

    @Test func rejectsUnsupportedSchemesAndTraversal() {
        #expect(ParsedNASEndpoint.parse("") == nil)
        #expect(ParsedNASEndpoint.parse("   ") == nil)
        #expect(ParsedNASEndpoint.parse("ftp://192.168.50.4/nas") == nil)
        #expect(ParsedNASEndpoint.parse("smb://192.168.50.4/../secrets") == nil)
        #expect(ParsedNASEndpoint.parse("smb://192.168.50.4/nas/../../etc") == nil)
    }

    @Test func smbConnectionTrimsInputAndOmitsDefaultPort445() throws {
        let defaultPort = try SMBConnection(
            name: "Home",
            host: " 192.168.50.4 ",
            port: 445,
            share: " /nas/ ",
            rootPath: " /videos/ "
        ).validated()
        #expect(defaultPort.host == "192.168.50.4")
        #expect(defaultPort.share == "nas")
        #expect(defaultPort.rootPath == "videos")
        #expect(defaultPort.endpoint?.absoluteString == "smb://192.168.50.4")
        #expect(defaultPort.endpoint?.port == nil)

        let customPort = try SMBConnection(
            name: "Custom",
            host: "192.168.50.4",
            port: 1445,
            share: "nas"
        ).validated()
        #expect(customPort.endpoint?.absoluteString == "smb://192.168.50.4:1445")
        #expect(customPort.endpoint?.port == 1445)
    }
}
