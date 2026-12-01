import Foundation

public struct MediaItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var path: String
    public var sourceID: UUID?
    public var isDirectory: Bool
    public var size: Int64?
    public var modifiedAt: Date?
    public var bookmark: Data?

    public init(name: String, path: String, sourceID: UUID? = nil, isDirectory: Bool = false,
                size: Int64? = nil, modifiedAt: Date? = nil, bookmark: Data? = nil) {
        self.id = "\(sourceID?.uuidString ?? "local"):\(path)"
        self.name = name
        self.path = path
        self.sourceID = sourceID
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.bookmark = bookmark
    }

    public var fileExtension: String { (name as NSString).pathExtension.lowercased() }
    public var title: String { (name as NSString).deletingPathExtension }
    public var streamURL: URL? {
        guard sourceID == nil, path.hasPrefix("http://") || path.hasPrefix("https://") else { return nil }
        return URL(string: path)
    }
    public var isDirectStream: Bool { streamURL != nil }
    public var isVideo: Bool { !isDirectory && (isDirectStream || MediaFormats.video.contains(fileExtension)) }
    public var isSubtitle: Bool { !isDirectory && MediaFormats.subtitle.contains(fileExtension) }
    public var localURL: URL? { sourceID == nil && streamURL == nil ? URL(fileURLWithPath: path) : nil }
    public var metadata: MediaMetadata { MediaMetadata.parse(from: title) }

    public static func directStream(title: String, urlString: String, modifiedAt: Date = Date()) throws -> MediaItem {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmedURL),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url else {
            throw FilmError.invalidConnection
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = cleanTitle.isEmpty ? (url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? host : url.lastPathComponent) : cleanTitle
        return MediaItem(name: displayName, path: url.absoluteString, sourceID: nil, isDirectory: false, modifiedAt: modifiedAt)
    }
}

public struct MediaMetadata: Equatable, Hashable, Sendable {
    public var cleanTitle: String
    public var year: Int?
    public var season: Int?
    public var episode: Int?
    public var resolution: String?
    public var hdrFormat: String?
    public var videoCodec: String?
    public var audioCodec: String?
    public var source: String?

    public var episodeCode: String? {
        if let season, let episode {
            return String(format: "S%02dE%02d", season, episode)
        } else if let episode {
            return String(format: "E%02d", episode)
        }
        return nil
    }

    public var badges: [String] {
        [
            episodeCode,
            year.map(String.init),
            resolution,
            hdrFormat,
            videoCodec,
            audioCodec,
            source
        ].compactMap { $0 }
    }

    private static let leadingBracketGroupRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:(?:\[[^\]]+\]|【[^】]+】)\s*[._\-\s]*)+"#
    )
    private static let seRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:s(\d{1,2})e(\d{1,3})|(\d{1,2})x(\d{1,3})|ep?(\d{1,3}))$"#,
        options: [.caseInsensitive]
    )
    private static let cnRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:第(\d{1,2})季)?第(\d{1,3})[集话話]"#
    )
    private static let techKeywords: Set<String> = [
        "2160p", "4k", "uhd", "1080p", "1080i", "fhd", "720p", "480p", "576p",
        "dv", "dovi", "hdr", "hdr10", "hdr10+", "hdr10plus", "hlg",
        "hevc", "x265", "h265", "avc", "x264", "h264", "av1", "vp9",
        "atmos", "truehd", "dts", "dts-hd", "dtshd", "ddp", "eac3", "ac3", "aac", "flac",
        "remux", "bluray", "bdrip", "brrip", "web-dl", "webdl", "webrip", "hdtv"
    ]

    public static func parse(from rawTitle: String) -> MediaMetadata {
        let strippedTitle: String = {
            guard let regex = leadingBracketGroupRegex else { return rawTitle }
            let range = NSRange(rawTitle.startIndex..<rawTitle.endIndex, in: rawTitle)
            let candidate = regex.stringByReplacingMatches(in: rawTitle, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return candidate.isEmpty ? rawTitle : candidate
        }()
        let lower = strippedTitle.lowercased()
        let tokens = strippedTitle
            .replacingOccurrences(of: "_", with: ".")
            .components(separatedBy: CharacterSet(charactersIn: ". []()"))
            .filter { !$0.isEmpty }
        let lowerTokens = tokens.map { $0.lowercased() }

        var season: Int?
        var episode: Int?
        var year: Int?
        var episodeCutoff: Int?
        var yearCutoff: Int?

        for (index, token) in tokens.enumerated() {
            let nsRange = NSRange(token.startIndex..<token.endIndex, in: token)
            if season == nil && episode == nil, let match = seRegex?.firstMatch(in: token, range: nsRange) {
                if let sRange = Range(match.range(at: 1), in: token), let eRange = Range(match.range(at: 2), in: token) {
                    season = Int(token[sRange])
                    episode = Int(token[eRange])
                    episodeCutoff = episodeCutoff ?? index
                } else if let sRange = Range(match.range(at: 3), in: token), let eRange = Range(match.range(at: 4), in: token) {
                    season = Int(token[sRange])
                    episode = Int(token[eRange])
                    episodeCutoff = episodeCutoff ?? index
                } else if let eRange = Range(match.range(at: 5), in: token) {
                    episode = Int(token[eRange])
                    episodeCutoff = episodeCutoff ?? index
                }
            }
            if episode == nil, let match = cnRegex?.firstMatch(in: token, range: nsRange) {
                if let sRange = Range(match.range(at: 1), in: token) {
                    season = Int(token[sRange])
                }
                if let eRange = Range(match.range(at: 2), in: token) {
                    episode = Int(token[eRange])
                    episodeCutoff = episodeCutoff ?? index
                }
            }
            if index > 0, token.count == 4, let parsedYear = Int(token), (1900...2099).contains(parsedYear) {
                year = parsedYear
                yearCutoff = index
            }
        }

        let resolution: String? = {
            if lowerTokens.contains(where: { ["2160p", "4k", "uhd"].contains($0) }) { return "4K" }
            if lowerTokens.contains(where: { ["1080p", "1080i", "fhd"].contains($0) }) { return "1080p" }
            if lowerTokens.contains(where: { ["720p", "hd"].contains($0) }) { return "720p" }
            if lowerTokens.contains(where: { ["480p", "576p", "sd"].contains($0) }) { return "480p" }
            return nil
        }()

        let hdrFormat: String? = {
            if lowerTokens.contains(where: { ["dv", "dovi"].contains($0) }) || lower.contains("dolby.vision") || lower.contains("dolby vision") {
                return "DoVi"
            }
            if lowerTokens.contains(where: { $0.hasPrefix("hdr10+") || $0 == "hdr10plus" }) || lower.contains("hdr10+") {
                return "HDR10+"
            }
            if lowerTokens.contains(where: { ["hdr", "hdr10", "hlg"].contains($0) }) {
                return "HDR"
            }
            return nil
        }()

        let videoCodec: String? = {
            if lowerTokens.contains(where: { ["hevc", "x265", "h265"].contains($0) || $0.hasPrefix("x265") || $0.hasPrefix("hevc") }) || lower.contains("h.265") {
                return "HEVC"
            }
            if lowerTokens.contains(where: { ["avc", "x264", "h264"].contains($0) || $0.hasPrefix("x264") || $0.hasPrefix("avc") }) || lower.contains("h.264") {
                return "H.264"
            }
            if lowerTokens.contains("av1") { return "AV1" }
            if lowerTokens.contains("vp9") { return "VP9" }
            return nil
        }()

        let audioCodec: String? = {
            if lowerTokens.contains(where: { $0.contains("atmos") }) { return "Atmos" }
            if lowerTokens.contains(where: { $0.contains("truehd") }) { return "TrueHD" }
            if lower.contains("dts-hd") || lower.contains("dtshd") || lower.contains("dts-ma") { return "DTS-HD" }
            if lowerTokens.contains(where: { $0 == "dts" || $0.hasPrefix("dts") }) { return "DTS" }
            if lowerTokens.contains(where: { ["ddp", "dd+", "eac3"].contains($0) || $0.hasPrefix("ddp") || $0.hasPrefix("eac3") }) || lower.contains("e-ac-3") {
                return "DD+"
            }
            if lowerTokens.contains(where: { ["ac3", "dd5"].contains($0) }) { return "AC3" }
            if lowerTokens.contains(where: { $0 == "flac" || $0.hasPrefix("flac") }) { return "FLAC" }
            if lowerTokens.contains(where: { $0 == "aac" || $0.hasPrefix("aac") }) { return "AAC" }
            return nil
        }()

        let source: String? = {
            if lowerTokens.contains("remux") { return "Remux" }
            if lowerTokens.contains(where: { ["bluray", "bdrip", "brrip", "uhdbluray"].contains($0) }) || lower.contains("blu-ray") {
                return "BluRay"
            }
            if lowerTokens.contains(where: { ["webdl", "webrip"].contains($0) }) || lower.contains("web-dl") || lower.contains("web-rip") {
                return "WEB-DL"
            }
            if lowerTokens.contains("hdtv") { return "HDTV" }
            return nil
        }()

        var cutoffTokenIndex: Int?
        switch (episodeCutoff, yearCutoff) {
        case let (ep?, yr?):
            cutoffTokenIndex = min(ep, yr)
        case let (ep?, nil):
            cutoffTokenIndex = ep
        case let (nil, yr?):
            cutoffTokenIndex = yr
        case (nil, nil):
            if let firstTech = lowerTokens.firstIndex(where: { techKeywords.contains($0) }), firstTech > 0 {
                cutoffTokenIndex = firstTech
            }
        }

        let separatorTrimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_–—:."))
        let cleanTitle: String
        if let cutoff = cutoffTokenIndex, cutoff > 0 {
            let candidate = tokens[..<cutoff].joined(separator: " ").trimmingCharacters(in: separatorTrimSet)
            cleanTitle = candidate.isEmpty ? strippedTitle : candidate
        } else {
            let candidate = strippedTitle.trimmingCharacters(in: separatorTrimSet)
            cleanTitle = candidate.isEmpty ? rawTitle : candidate
        }

        return MediaMetadata(
            cleanTitle: cleanTitle,
            year: year,
            season: season,
            episode: episode,
            resolution: resolution,
            hdrFormat: hdrFormat,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            source: source
        )
    }
}

public enum MediaSortOrder: String, Codable, CaseIterable, Sendable {
    case name
    case modifiedDate
    case fileSize

    public var label: String {
        switch self {
        case .name: "名称"
        case .modifiedDate: "修改时间"
        case .fileSize: "文件大小"
        }
    }
}

public enum MediaWatchFilter: String, Codable, CaseIterable, Sendable {
    case all
    case unwatched
    case inProgress
    case watched
    case favorites

    public var label: String {
        switch self {
        case .all: "全部"
        case .unwatched: "未观看"
        case .inProgress: "观看中"
        case .watched: "已看完"
        case .favorites: "收藏"
        }
    }
}

public enum MediaRepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case playNext
    case repeatAll
    case repeatOne

    public var label: String {
        switch self {
        case .off: "关闭连播"
        case .playNext: "顺播下一集"
        case .repeatAll: "列表循环"
        case .repeatOne: "单集循环"
        }
    }
}

public struct MediaPlaylist: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var itemIDs: [String]
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, itemIDs: [String] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.itemIDs = itemIDs
        self.createdAt = createdAt
    }

    public func adding(_ itemID: String) -> MediaPlaylist {
        guard !itemIDs.contains(itemID) else { return self }
        var copy = self
        copy.itemIDs.append(itemID)
        return copy
    }

    public func removing(_ itemID: String) -> MediaPlaylist {
        var copy = self
        copy.itemIDs.removeAll { $0 == itemID }
        return copy
    }
}

public enum MediaFormats {
    public static let video: Set<String> = ["mp4", "m4v", "mov", "mkv", "avi", "webm", "ts", "m2ts", "mpg", "mpeg", "wmv", "flv", "m3u8"]
    public static let subtitle: Set<String> = ["srt", "ass", "ssa", "vtt", "sub"]

    public static func sorted(_ items: [MediaItem], by order: MediaSortOrder = .name, ascending: Bool = true) -> [MediaItem] {
        items.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            switch order {
            case .name:
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                if comparison == .orderedSame { return lhs.id < rhs.id }
                return ascending ? (comparison == .orderedAscending) : (comparison == .orderedDescending)
            case .modifiedDate:
                let lDate = lhs.modifiedAt ?? .distantPast
                let rDate = rhs.modifiedAt ?? .distantPast
                if lDate != rDate {
                    return ascending ? (lDate < rDate) : (lDate > rDate)
                }
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
            case .fileSize:
                let lSize = lhs.size ?? -1
                let rSize = rhs.size ?? -1
                if lSize != rSize {
                    return ascending ? (lSize < rSize) : (lSize > rSize)
                }
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
            }
        }
    }

    public static func filtered(
        _ items: [MediaItem],
        filter: MediaWatchFilter,
        progress: [String: PlaybackProgress],
        favorites: Set<String>,
        includeDirectories: Bool = true
    ) -> [MediaItem] {
        guard filter != .all else { return items }
        return items.filter { item in
            if item.isDirectory { return includeDirectories }
            guard item.isVideo else { return false }
            let itemProgress = progress[item.id]
            switch filter {
            case .all:
                return true
            case .unwatched:
                guard let itemProgress else { return true }
                return !itemProgress.isWatched && !itemProgress.canContinue
            case .inProgress:
                return itemProgress?.canContinue == true
            case .watched:
                return itemProgress?.isWatched == true
            case .favorites:
                return favorites.contains(item.id)
            }
        }
    }

    public static func subtitleLanguageTag(for subtitle: MediaItem, video: MediaItem) -> String? {
        guard subtitle.isSubtitle else { return nil }
        let videoStem = video.title
        let subStem = subtitle.title
        if subStem.caseInsensitiveCompare(videoStem) == .orderedSame {
            return nil
        }
        guard subStem.count > videoStem.count,
              subStem.lowercased().hasPrefix(videoStem.lowercased()) else {
            return nil
        }
        let remainder = String(subStem.dropFirst(videoStem.count))
        guard let first = remainder.first, first == "." || first == "_" || first == "-" else {
            return nil
        }
        let tag = String(remainder.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "._- "))
        return tag.isEmpty ? nil : tag
    }

    public static func matchingSubtitles(
        for video: MediaItem,
        in items: [MediaItem],
        preferredLanguage: String = "zh-Hans"
    ) -> [MediaItem] {
        let videoStemLower = video.title.lowercased()
        let candidates = items.filter { candidate in
            guard candidate.isSubtitle else { return false }
            let subStemLower = candidate.title.lowercased()
            if subStemLower == videoStemLower { return true }
            return subtitleLanguageTag(for: candidate, video: video) != nil
        }
        let preferredCodes = preferredLanguage
            .lowercased()
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        let wantsChinese = preferredCodes.contains { code in
            code.hasPrefix("zh") || code.hasPrefix("chi") || code.hasPrefix("zho")
                || code.hasPrefix("chs") || code.hasPrefix("cht") || code == "cn" || code == "sc" || code == "tc"
        }
        return candidates.sorted { lhs, rhs in
            let lScore = subtitlePriorityScore(for: lhs, video: video, preferredCodes: preferredCodes, wantsChinese: wantsChinese)
            let rScore = subtitlePriorityScore(for: rhs, video: video, preferredCodes: preferredCodes, wantsChinese: wantsChinese)
            if lScore != rScore { return lScore > rScore }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func subtitlePriorityScore(
        for subtitle: MediaItem,
        video: MediaItem,
        preferredCodes: [String],
        wantsChinese: Bool
    ) -> Int {
        guard let tag = subtitleLanguageTag(for: subtitle, video: video)?.lowercased() else {
            return 50 // Exact filename match
        }
        guard !preferredCodes.isEmpty else { return 10 }
        let tagTokens = Set(
            tag.components(separatedBy: CharacterSet(charactersIn: "._- "))
                .filter { !$0.isEmpty }
        )
        for code in preferredCodes {
            if tag == code || tag.hasPrefix(code + "-") || tag.hasPrefix(code + "_") || tag.hasPrefix(code + ".") {
                return 100
            }
        }
        for code in preferredCodes where tagTokens.contains(code) {
            return 95
        }
        if wantsChinese {
            let chineseTokens: Set<String> = ["zh", "zho", "chi", "chs", "cht", "cn", "sc", "tc"]
            if !tagTokens.isDisjoint(with: chineseTokens)
                || tag.contains("zh") || tag.contains("chs") || tag.contains("cht")
                || tag.contains("中") || tag.contains("简") || tag.contains("繁") {
                return 90
            }
        }
        for code in preferredCodes {
            let prefPrefix = String(code.prefix(2))
            if prefPrefix.count == 2 && (tag == prefPrefix || tag.hasPrefix(prefPrefix + "-") || tag.hasPrefix(prefPrefix + "_") || tag.hasPrefix(prefPrefix + ".")) {
                return 85
            }
        }
        return 10
    }
}
