import Foundation
import CoreFoundation

/// Normalizes external subtitle payloads (SRT/ASS/SSA/VTT/SUB) into clean UTF-8
/// without ever mutating the user's original files.
public enum SubtitleNormalizer: Sendable {
    private static var gb18030Encoding: String.Encoding {
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }

    private static var big5Encoding: String.Encoding {
        let cfEncoding = CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }

    /// Converts arbitrary subtitle bytes into UTF-8 `Data`.
    ///
    /// Detection order:
    /// 1. UTF-8 BOM (stripped for parser compatibility)
    /// 2. Strict UTF-8
    /// 3. UTF-16LE / UTF-16BE BOM
    /// 4. GB18030 (`CFStringEncodings.GB_18030_2000`) / Big5 disambiguation
    /// 5. Windows-1252 / ISO-Latin-1 fallback
    public static func normalizeToUTF8Data(_ raw: Data) -> Data {
        guard !raw.isEmpty else { return raw }

        // 1. UTF-8 BOM (EF BB BF)
        if raw.count >= 3,
           raw[raw.startIndex] == 0xEF,
           raw[raw.index(after: raw.startIndex)] == 0xBB,
           raw[raw.index(raw.startIndex, offsetBy: 2)] == 0xBF {
            let body = Data(raw.dropFirst(3))
            if let text = String(data: body, encoding: .utf8) {
                return Data(text.utf8)
            }
        }

        // 2. Strict UTF-8
        if String(data: raw, encoding: .utf8) != nil {
            return raw
        }

        // 3. UTF-16LE / UTF-16BE BOM
        if raw.count >= 2 {
            let b0 = raw[raw.startIndex]
            let b1 = raw[raw.index(after: raw.startIndex)]
            if b0 == 0xFF && b1 == 0xFE {
                if let text = String(data: Data(raw.dropFirst(2)), encoding: .utf16LittleEndian) {
                    return Data(text.utf8)
                }
            } else if b0 == 0xFE && b1 == 0xFF {
                if let text = String(data: Data(raw.dropFirst(2)), encoding: .utf16BigEndian) {
                    return Data(text.utf8)
                }
            }
        }

        // 4. GB18030 -> Big5 (disambiguate when both decoders accept the byte stream)
        let gbText = String(data: raw, encoding: gb18030Encoding)
        let big5Text = String(data: raw, encoding: big5Encoding)
        switch (gbText, big5Text) {
        case let (gb?, big5?):
            if prefersBig5(big5: big5, overGB18030: gb) {
                return Data(big5.utf8)
            }
            return Data(gb.utf8)
        case let (gb?, nil):
            return Data(gb.utf8)
        case let (nil, big5?):
            return Data(big5.utf8)
        case (nil, nil):
            break
        }

        // 5. Windows-1252 / ISO-Latin-1 fallback
        if let text = String(data: raw, encoding: .windowsCP1252) {
            return Data(text.utf8)
        }
        if let text = String(data: raw, encoding: .isoLatin1) {
            return Data(text.utf8)
        }
        return raw
    }

    /// Writes a normalized UTF-8 copy of `data` into `directory` and returns the new file URL.
    public static func writeUTF8Copy(from data: Data, pathExtension: String, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let normalized = normalizeToUTF8Data(data)
        let trimmedExt = pathExtension
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
            .lowercased()
        let ext = trimmedExt.isEmpty ? "srt" : trimmedExt
        let destination = directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        try normalized.write(to: destination, options: .atomic)
        return destination
    }

    /// Reads `sourceURL` without modifying it and writes a normalized UTF-8 copy into `directory`.
    public static func writeUTF8Copy(fromFile sourceURL: URL, in directory: URL) throws -> URL {
        let raw = try Data(contentsOf: sourceURL)
        return try writeUTF8Copy(from: raw, pathExtension: sourceURL.pathExtension, in: directory)
    }

    /// Big5 Level-1 lead bytes (0xA4..0xA9) map to Hiragana, Katakana, Greek, Cyrillic,
    /// and box-drawing glyphs when mis-decoded as GB18030. When both decoders succeed,
    /// prefer Big5 only if GB18030 produces clearly garbled non-CJK artifacts while Big5
    /// yields clean CJK ideographs and punctuation.
    private static func prefersBig5(big5: String, overGB18030 gb: String) -> Bool {
        let gbMetrics = cjkQualityMetrics(gb)
        let big5Metrics = cjkQualityMetrics(big5)
        if gbMetrics.unexpected > big5Metrics.unexpected && big5Metrics.cjk >= gbMetrics.cjk {
            return true
        }
        return false
    }

    private static func cjkQualityMetrics(_ text: String) -> (cjk: Int, unexpected: Int) {
        var cjk = 0
        var unexpected = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x80 { continue }
            if (0x4E00...0x9FFF).contains(v) || (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v) {
                cjk += 1
            } else if (0x3040...0x30FF).contains(v) // Hiragana / Katakana
                        || (0x0370...0x04FF).contains(v) // Greek / Cyrillic
                        || (0x2500...0x259F).contains(v) // Box drawing / block elements
                        || (0xE000...0xF8FF).contains(v) // Private Use Area
                        || v == 0xFFFD { // Replacement character
                unexpected += 1
            }
        }
        return (cjk, unexpected)
    }
}
