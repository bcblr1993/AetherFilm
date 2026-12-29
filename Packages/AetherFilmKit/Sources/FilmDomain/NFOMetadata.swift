import Foundation

public struct NFOMetadata: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case movie
        case episode
        case tvshow
    }

    public var kind: Kind
    public var title: String?
    public var originalTitle: String?
    public var showTitle: String?
    public var tagline: String?
    public var plot: String?
    public var year: Int?
    public var runtimeMinutes: Int?
    public var rating: Double?
    public var season: Int?
    public var episode: Int?
    public var genres: [String]
    public var directors: [String]
    public var actors: [String]
    public var studio: String?

    public init(
        kind: Kind = .movie,
        title: String? = nil,
        originalTitle: String? = nil,
        showTitle: String? = nil,
        tagline: String? = nil,
        plot: String? = nil,
        year: Int? = nil,
        runtimeMinutes: Int? = nil,
        rating: Double? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        genres: [String] = [],
        directors: [String] = [],
        actors: [String] = [],
        studio: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.originalTitle = originalTitle
        self.showTitle = showTitle
        self.tagline = tagline
        self.plot = plot
        self.year = year
        self.runtimeMinutes = runtimeMinutes
        self.rating = rating
        self.season = season
        self.episode = episode
        self.genres = genres
        self.directors = directors
        self.actors = actors
        self.studio = studio
    }
}

public enum NFOParser {
    public static func parse(_ data: Data) -> NFOMetadata? {
        guard !data.isEmpty else { return nil }
        let delegate = NFOXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse(), let kind = delegate.rootKind else { return nil }
        return delegate.build(kind: kind)
    }
}

private final class NFOXMLDelegate: NSObject, XMLParserDelegate {
    var rootKind: NFOMetadata.Kind?
    private var elementStack: [String] = []
    private var currentText = ""

    private var title: String?
    private var originalTitle: String?
    private var showTitle: String?
    private var tagline: String?
    private var plot: String?
    private var outline: String?
    private var year: Int?
    private var runtimeMinutes: Int?
    private var rating: Double?
    private var defaultRating: Double?
    private var inDefaultRating = false
    private var season: Int?
    private var episode: Int?
    private var genres: [String] = []
    private var directors: [String] = []
    private var actors: [String] = []
    private var studio: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        if elementStack.isEmpty {
            switch lower {
            case "movie": rootKind = .movie
            case "episodedetails": rootKind = .episode
            case "tvshow": rootKind = .tvshow
            default: rootKind = nil
            }
        }
        if lower == "rating" && attributeDict["default"]?.lowercased() == "true" {
            inDefaultRating = true
        }
        elementStack.append(lower)
        currentText = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = elementStack.count >= 2 ? elementStack[elementStack.count - 2] : nil

        if !trimmed.isEmpty {
            switch lower {
            case "title":
                if elementStack.count == 2, title == nil { title = trimmed }
            case "originaltitle":
                if originalTitle == nil { originalTitle = trimmed }
            case "showtitle":
                if showTitle == nil { showTitle = trimmed }
            case "tagline":
                if tagline == nil { tagline = trimmed }
            case "plot":
                if plot == nil { plot = trimmed }
            case "outline":
                if outline == nil { outline = trimmed }
            case "year":
                if year == nil, let value = Int(trimmed), (1900...2099).contains(value) { year = value }
            case "runtime":
                if runtimeMinutes == nil {
                    let digits = trimmed.prefix { $0.isNumber }
                    if let minutes = Int(digits), minutes > 0 { runtimeMinutes = minutes }
                }
            case "rating":
                if parent != "ratings", let value = Double(trimmed), value >= 0, value <= 10 {
                    if rating == nil { rating = value }
                }
            case "value":
                if parent == "rating", let value = Double(trimmed), value >= 0, value <= 10 {
                    if inDefaultRating {
                        defaultRating = value
                    } else if rating == nil {
                        rating = value
                    }
                }
            case "season":
                if season == nil, let value = Int(trimmed), value >= 0 { season = value }
            case "episode":
                if episode == nil, let value = Int(trimmed), value >= 0 { episode = value }
            case "genre":
                if !genres.contains(trimmed) { genres.append(trimmed) }
            case "director":
                if !directors.contains(trimmed) { directors.append(trimmed) }
            case "name":
                if parent == "actor", !actors.contains(trimmed) { actors.append(trimmed) }
            case "studio":
                if studio == nil { studio = trimmed }
            default:
                break
            }
        }

        if lower == "rating" {
            inDefaultRating = false
        }
        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
        currentText = ""
    }

    func build(kind: NFOMetadata.Kind) -> NFOMetadata {
        NFOMetadata(
            kind: kind,
            title: title,
            originalTitle: originalTitle,
            showTitle: showTitle,
            tagline: tagline,
            plot: plot ?? outline,
            year: year,
            runtimeMinutes: runtimeMinutes,
            rating: defaultRating ?? rating,
            season: season,
            episode: episode,
            genres: genres,
            directors: directors,
            actors: actors,
            studio: studio
        )
    }
}

public struct TVSeasonGroup: Identifiable, Equatable, Hashable, Sendable {
    public let seasonNumber: Int
    public let episodes: [MediaItem]

    public var id: Int { seasonNumber }
    public var title: String { seasonNumber > 0 ? "第 \(seasonNumber) 季" : "特别篇" }

    public init(seasonNumber: Int, episodes: [MediaItem]) {
        self.seasonNumber = seasonNumber
        self.episodes = episodes
    }
}

public struct TVShowGroup: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let seasons: [TVSeasonGroup]

    public var allEpisodes: [MediaItem] {
        seasons.flatMap(\.episodes)
    }

    public var totalEpisodes: Int {
        seasons.reduce(0) { $0 + $1.episodes.count }
    }

    public init(id: String, title: String, seasons: [TVSeasonGroup]) {
        self.id = id
        self.title = title
        self.seasons = seasons
    }

    public func unwatchedCount(progress: [String: PlaybackProgress]) -> Int {
        allEpisodes.filter { progress[$0.id]?.isWatched != true }.count
    }

    public func nextUnwatchedEpisode(progress: [String: PlaybackProgress]) -> MediaItem? {
        if let inProgress = allEpisodes.first(where: { progress[$0.id]?.canContinue == true }) {
            return inProgress
        }
        return allEpisodes.first(where: { progress[$0.id]?.isWatched != true }) ?? allEpisodes.first
    }
}

public struct OrganizedMediaLibrary: Equatable, Sendable {
    public let movies: [MediaItem]
    public let shows: [TVShowGroup]

    public init(movies: [MediaItem], shows: [TVShowGroup]) {
        self.movies = movies
        self.shows = shows
    }
}

public enum MediaLibraryOrganizer {
    public static func organize(_ items: [MediaItem]) -> OrganizedMediaLibrary {
        let videos = items.filter(\.isVideo)
        var movies: [MediaItem] = []
        var groupedShows: [String: (displayTitle: String, episodes: [MediaItem])] = [:]

        for item in videos {
            let meta = item.metadata
            if meta.season != nil || meta.episode != nil {
                let rawTitle = meta.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let showTitle = rawTitle.isEmpty ? item.title : rawTitle
                let key = showTitle.lowercased()
                if var existing = groupedShows[key] {
                    existing.episodes.append(item)
                    groupedShows[key] = existing
                } else {
                    groupedShows[key] = (showTitle, [item])
                }
            } else {
                movies.append(item)
            }
        }

        let sortedMovies = MediaFormats.sorted(movies, by: .name, ascending: true)
        let shows: [TVShowGroup] = groupedShows.map { key, group in
            let bySeason = Dictionary(grouping: group.episodes) { $0.metadata.season ?? 1 }
            let seasons = bySeason.keys.sorted().map { seasonNum -> TVSeasonGroup in
                let episodes = (bySeason[seasonNum] ?? []).sorted { lhs, rhs in
                    let lEp = lhs.metadata.episode ?? Int.max
                    let rEp = rhs.metadata.episode ?? Int.max
                    if lEp != rEp { return lEp < rEp }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
                return TVSeasonGroup(seasonNumber: seasonNum, episodes: episodes)
            }
            return TVShowGroup(id: key, title: group.displayTitle, seasons: seasons)
        }.sorted { lhs, rhs in
            lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }

        return OrganizedMediaLibrary(movies: sortedMovies, shows: shows)
    }
}

public extension MediaFormats {
    static let nfo: Set<String> = ["nfo"]
    static let artwork: Set<String> = ["jpg", "jpeg", "png", "webp"]

    static func matchingNFO(for video: MediaItem, in items: [MediaItem]) -> MediaItem? {
        let videoStem = video.title.lowercased()
        let nfos = items.filter { !$0.isDirectory && nfo.contains($0.fileExtension) }
        if let exact = nfos.first(where: { $0.title.lowercased() == videoStem }) {
            return exact
        }
        let fallbackNames = ["movie.nfo", "tvshow.nfo"]
        for name in fallbackNames {
            if let match = nfos.first(where: { $0.name.lowercased() == name }) {
                return match
            }
        }
        return nil
    }

    static func matchingArtwork(for video: MediaItem, in items: [MediaItem]) -> MediaItem? {
        let videoStem = video.title.lowercased()
        let images = items.filter { !$0.isDirectory && artwork.contains($0.fileExtension) }
        let stemSuffixes = ["", "-poster", "-thumb", "-fanart", ".poster"]
        for suffix in stemSuffixes {
            let target = videoStem + suffix
            if let match = images.first(where: { $0.title.lowercased() == target }) {
                return match
            }
        }
        let folderArt = ["poster", "folder", "cover", "fanart", "backdrop"]
        for stem in folderArt {
            if let match = images.first(where: { $0.title.lowercased() == stem }) {
                return match
            }
        }
        return nil
    }
}
