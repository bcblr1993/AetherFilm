import Foundation
import CoreFoundation
import Testing
@testable import FilmSources

@Suite struct SubtitleNormalizerTests {
    private static var gb18030Encoding: String.Encoding {
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }

    private static var big5Encoding: String.Encoding {
        let cfEncoding = CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }

    @Test func normalizesUTF8AndStripsUTF8BOM() {
        let text = "1\n00:00:01,000 --> 00:00:03,000\n你好，世界！\n"
        let plainUTF8 = Data(text.utf8)
        #expect(SubtitleNormalizer.normalizeToUTF8Data(plainUTF8) == plainUTF8)

        var bomUTF8 = Data([0xEF, 0xBB, 0xBF])
        bomUTF8.append(plainUTF8)
        let normalized = SubtitleNormalizer.normalizeToUTF8Data(bomUTF8)
        #expect(String(data: normalized, encoding: .utf8) == text)
        #expect(!normalized.starts(with: [0xEF, 0xBB, 0xBF]))
    }

    @Test func normalizesUTF16LEAndUTF16BEWithBOM() throws {
        let text = "1\n00:00:01,000 --> 00:00:03,000\n中文 UTF-16 字幕测试\n"

        var leData = Data([0xFF, 0xFE])
        leData.append(try #require(text.data(using: .utf16LittleEndian)))
        let leNormalized = SubtitleNormalizer.normalizeToUTF8Data(leData)
        #expect(String(data: leNormalized, encoding: .utf8) == text)

        var beData = Data([0xFE, 0xFF])
        beData.append(try #require(text.data(using: .utf16BigEndian)))
        let beNormalized = SubtitleNormalizer.normalizeToUTF8Data(beData)
        #expect(String(data: beNormalized, encoding: .utf8) == text)
    }

    @Test func normalizesGB18030SimplifiedChineseSubtitle() throws {
        let text = "1\n00:00:01,000 --> 00:00:04,000\n你好世界，这是简体中文 GB18030 字幕。\n"
        let gbBytes = try #require(text.data(using: Self.gb18030Encoding))
        #expect(String(data: gbBytes, encoding: .utf8) == nil)

        let normalized = SubtitleNormalizer.normalizeToUTF8Data(gbBytes)
        #expect(String(data: normalized, encoding: .utf8) == text)
    }

    @Test func normalizesBig5TraditionalChineseSubtitle() throws {
        let text = "1\n00:00:01,000 --> 00:00:04,000\n繁體中文測試字幕：你好世界！\n"
        let big5Bytes = try #require(text.data(using: Self.big5Encoding))
        #expect(String(data: big5Bytes, encoding: .utf8) == nil)

        let normalized = SubtitleNormalizer.normalizeToUTF8Data(big5Bytes)
        #expect(String(data: normalized, encoding: .utf8) == text)
    }

    @Test func writeUTF8CopyFromFilePreservesOriginalBytes() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("SubtitleNormalizerTests-\(UUID())")
        let cacheDir = tempDir.appendingPathComponent("Cache")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let text = "1\n00:00:02,000 --> 00:00:05,000\n原始文件不能被修改。\n"
        let gbBytes = try #require(text.data(using: Self.gb18030Encoding))
        let originalURL = tempDir.appendingPathComponent("movie.chs.srt")
        try gbBytes.write(to: originalURL)

        let copiedURL = try SubtitleNormalizer.writeUTF8Copy(fromFile: originalURL, in: cacheDir)
        #expect(copiedURL.pathExtension == "srt")
        #expect(copiedURL.standardizedFileURL != originalURL.standardizedFileURL)
        #expect(try String(contentsOf: copiedURL, encoding: .utf8) == text)
        #expect(try Data(contentsOf: originalURL) == gbBytes)
    }
}
