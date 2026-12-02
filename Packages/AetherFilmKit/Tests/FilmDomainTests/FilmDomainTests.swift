import Foundation
import Testing
@testable import FilmDomain

@Suite struct FilmDomainTests {
    @Test func identitiesIncludeSourceAndPreserveChinesePaths() {
        let source = UUID()
        let first = MediaItem(name: "电影 01.mkv", path: "剧集/电影 01.mkv", sourceID: source)
        let same = MediaItem(name: "显示名称.mkv", path: "剧集/电影 01.mkv", sourceID: source)
        let other = MediaItem(name: first.name, path: first.path, sourceID: UUID())
        #expect(first.id == same.id)
        #expect(first.id != other.id)
        #expect(first.isVideo && first.title == "电影 01")
        #expect(first.localURL == nil)
    }

    @Test func directoriesSortFirstAndEpisodesSortNaturally() {
        let items = ["episode10.mkv", "episode2.mkv", "episode1.mkv"].map { MediaItem(name: $0, path: $0) }
        let folder = MediaItem(name: "Z", path: "Z", isDirectory: true)
        #expect(MediaFormats.sorted(items + [folder]).map(\.name) == ["Z", "episode1.mkv", "episode2.mkv", "episode10.mkv"])
        #expect(!folder.isVideo)
        #expect(MediaItem(name: "中文.ASS", path: "中文.ASS").isSubtitle)
    }

    @Test func progressClampsInvalidAndOutOfBoundsValues() {
        for value in [Double.nan, .infinity, -.infinity, -50] {
            let progress = PlaybackProgress(itemID: "a", position: value, duration: value)
            #expect(progress.position == 0 && progress.duration == 0 && progress.fraction == 0)
            #expect(!progress.canContinue)
        }
        let clamped = PlaybackProgress(itemID: "a", position: 900, duration: 100)
        #expect(clamped.position == 100 && clamped.isWatched && clamped.resumePosition == 0)
    }

    @Test func shortVideosRemainResumableBeforeCompletion() {
        let halfway = PlaybackProgress(itemID: "a", position: 5, duration: 10)
        #expect(halfway.canContinue && !halfway.isWatched && halfway.resumePosition == 5)
        #expect(PlaybackProgress(itemID: "a", position: 9.5, duration: 10).isWatched)
        #expect(!PlaybackProgress(itemID: "a", position: 0, duration: 10).canContinue)
    }

    @Test func unconfirmedSeekRemainsResumableAfterPersistence() throws {
        let checkpoint = PlaybackProgress(itemID: "a", position: 11.5, duration: 12, allowsAutomaticWatched: false)
        let data = try JSONEncoder().encode(checkpoint)
        let restored = try JSONDecoder().decode(PlaybackProgress.self, from: data)
        #expect(!restored.isWatched && restored.canContinue)
        #expect(restored.resumePosition == 11.5)

        let confirmed = PlaybackProgress(itemID: restored.itemID, position: 11.5, duration: 12)
        #expect(confirmed.isWatched && confirmed.resumePosition == 0)
        let marked = PlaybackProgress(itemID: "a", position: 0, duration: 12, isWatched: true, allowsAutomaticWatched: false)
        #expect(marked.isWatched)
    }

    @Test func relativePathNormalizationDoesNotDecodeLiteralNames() throws {
        #expect(try SMBPath.normalized("//电影/./第一集.mkv/") == "电影/第一集.mkv")
        #expect(try SMBPath.normalized("literal%2Fname.mkv") == "literal%2Fname.mkv")
        #expect(try SMBPath.joining("电影", "100% #1.mkv") == "电影/100% #1.mkv")
        for path in ["../movie", "a/../b", "a\\b", "a\0b"] {
            #expect(throws: FilmError.self) { try SMBPath.normalized(path) }
        }
    }

    @Test func directoryBoundaryIsNotAStringPrefix() throws {
        #expect(try SMBPath.isWithin("Movies/a.mkv", root: "Movies"))
        #expect(try SMBPath.isWithin("Movies", root: "Movies"))
        #expect(try !SMBPath.isWithin("MoviesElsewhere/a.mkv", root: "Movies"))
        #expect(try !SMBPath.isWithin("Movie", root: "Movies"))
    }

    @Test func connectionConfigurationCannotContainURLCredentials() throws {
        let connection = SMBConnection(name: "Home", host: "nas.local", share: "Video", username: "viewer")
        #expect(try connection.validated().endpoint?.user == nil)
        let json = String(decoding: try JSONEncoder().encode(connection), as: UTF8.self)
        #expect(!json.contains("password"))
        for host in ["smb://nas", "user@nas", "nas/a", "bad host"] {
            #expect(throws: FilmError.self) { try SMBConnection(name: "", host: host, share: "video").validated() }
        }
        #expect(throws: FilmError.self) { try SMBConnection(name: "", host: "nas", port: 0, share: "video").validated() }
    }

    @Test func rangesMatchHTTPSeekSemantics() throws {
        #expect(try ByteRange(header: nil, size: 100).length == 100)
        #expect(try ByteRange(header: "bytes=10-19", size: 100).length == 10)
        #expect(try ByteRange(header: "bytes=90-", size: 100).upperBound == 99)
        #expect(try ByteRange(header: "bytes=-20", size: 100).lowerBound == 80)
        #expect(try ByteRange(header: "bytes=-200", size: 100).length == 100)
        #expect(try ByteRange(header: "bytes=90-999", size: 100).length == 10)
        for header in ["bytes=100-", "bytes=10-9", "bytes=-0", "bytes=0-1,5-6", "bytes=a-b", "items=0-1", "bytes=0-9223372036854775808"] {
            #expect(throws: FilmError.self) { try ByteRange(header: header, size: 100) }
        }
        #expect(throws: FilmError.self) { try ByteRange(header: nil, size: 0) }
    }

    @Test func smartMetadataParsesResolutionHDRCodecsSeasonEpisodeAndYear() {
        let episode = MediaItem(
            name: "Severance.S02E04.2160p.WEB-DL.DV.HDR10.HEVC.Atmos-GROUP.mkv",
            path: "TV/Severance.S02E04.2160p.WEB-DL.DV.HDR10.HEVC.Atmos-GROUP.mkv"
        )
        #expect(episode.title == "Severance.S02E04.2160p.WEB-DL.DV.HDR10.HEVC.Atmos-GROUP")
        let meta = episode.metadata
        #expect(meta.cleanTitle == "Severance")
        #expect(meta.season == 2 && meta.episode == 4 && meta.episodeCode == "S02E04")
        #expect(meta.resolution == "4K")
        #expect(meta.hdrFormat == "DoVi")
        #expect(meta.videoCodec == "HEVC")
        #expect(meta.audioCodec == "Atmos")
        #expect(meta.source == "WEB-DL")
        #expect(meta.badges.contains("S02E04"))
        #expect(meta.badges.contains("4K"))
        #expect(meta.badges.contains("DoVi"))
        #expect(meta.badges.contains("HEVC"))
        #expect(meta.badges.contains("Atmos"))

        let movie = MediaItem(
            name: "Dune.Part.Two.2024.1080p.BluRay.REMUX.AVC.TrueHD.7.1.mkv",
            path: "Movies/Dune.Part.Two.2024.1080p.BluRay.REMUX.AVC.TrueHD.7.1.mkv"
        )
        let movieMeta = movie.metadata
        #expect(movieMeta.cleanTitle == "Dune Part Two")
        #expect(movieMeta.year == 2024)
        #expect(movieMeta.season == nil && movieMeta.episode == nil)
        #expect(movieMeta.resolution == "1080p")
        #expect(movieMeta.videoCodec == "H.264")
        #expect(movieMeta.audioCodec == "TrueHD")
        #expect(movieMeta.source == "Remux")

        let chineseEpisode = MediaItem(name: "漫长的季节.第08集.4K.HDR10+.x265.DTS-HD.mp4", path: "漫长的季节.第08集.4K.HDR10+.x265.DTS-HD.mp4")
        #expect(chineseEpisode.metadata.cleanTitle == "漫长的季节")
        #expect(chineseEpisode.metadata.episode == 8 && chineseEpisode.metadata.episodeCode == "E08")
        #expect(chineseEpisode.metadata.resolution == "4K")
        #expect(chineseEpisode.metadata.hdrFormat == "HDR10+")
        #expect(chineseEpisode.metadata.videoCodec == "HEVC")
        #expect(chineseEpisode.metadata.audioCodec == "DTS-HD")
    }

    @Test func smartMetadataHandlesNumericMovieTitlesLeadingGroupsAndTrailingSeparators() {
        let warFilm = MediaItem(name: "[SubGroup].1917.2019.1080p.mkv", path: "Movies/[SubGroup].1917.2019.1080p.mkv")
        #expect(warFilm.metadata.cleanTitle == "1917")
        #expect(warFilm.metadata.year == 2019)
        #expect(warFilm.metadata.resolution == "1080p")

        let wongKarWai = MediaItem(name: "2046.2004.1080p.mkv", path: "Movies/2046.2004.1080p.mkv")
        #expect(wongKarWai.metadata.cleanTitle == "2046")
        #expect(wongKarWai.metadata.year == 2004)

        let bladeRunner = MediaItem(name: "Blade.Runner.2049.2017.2160p.mkv", path: "Movies/Blade.Runner.2049.2017.2160p.mkv")
        #expect(bladeRunner.metadata.cleanTitle == "Blade Runner 2049")
        #expect(bladeRunner.metadata.year == 2017)

        let dashShow = MediaItem(name: "Show - S01E05.mkv", path: "TV/Show - S01E05.mkv")
        #expect(dashShow.metadata.cleanTitle == "Show")
        #expect(dashShow.metadata.season == 1 && dashShow.metadata.episode == 5)

        let hyphenMovie = MediaItem(name: "Spider-Man.2002.1080p.mkv", path: "Movies/Spider-Man.2002.1080p.mkv")
        #expect(hyphenMovie.metadata.cleanTitle == "Spider-Man")
        #expect(hyphenMovie.metadata.year == 2002)
    }

    @Test func smartSubtitleMatchingSupportsCommaSeparatedLanguagePreferences() {
        let video = MediaItem(name: "Movie.2024.mkv", path: "Movie.2024.mkv")
        let exact = MediaItem(name: "Movie.2024.srt", path: "Movie.2024.srt")
        let eng = MediaItem(name: "Movie.2024.eng.srt", path: "Movie.2024.eng.srt")
        let chi = MediaItem(name: "Movie.2024.chi.srt", path: "Movie.2024.chi.srt")
        let zhHans = MediaItem(name: "Movie.2024.zh-Hans.ass", path: "Movie.2024.zh-Hans.ass")

        let preferEnglish = MediaFormats.matchingSubtitles(
            for: video,
            in: [exact, chi, zhHans, eng],
            preferredLanguage: "en,eng"
        )
        #expect(preferEnglish.first?.name == "Movie.2024.eng.srt")

        let preferChineseList = MediaFormats.matchingSubtitles(
            for: video,
            in: [exact, eng, chi, zhHans],
            preferredLanguage: "zh,zho,chi"
        )
        #expect(preferChineseList.prefix(2).map(\.name) == ["Movie.2024.chi.srt", "Movie.2024.zh-Hans.ass"])
    }

    @Test func smartSubtitleMatchingFindsLanguageSuffixedSidecarsWithoutCrossEpisodeCollisions() {
        let ep1 = MediaItem(name: "Show.S01E01.mkv", path: "Show/Show.S01E01.mkv")
        let exact = MediaItem(name: "Show.S01E01.srt", path: "Show/Show.S01E01.srt")
        let english = MediaItem(name: "Show.S01E01.en.srt", path: "Show/Show.S01E01.en.srt")
        let chinese = MediaItem(name: "Show.S01E01.zh-Hans.ass", path: "Show/Show.S01E01.zh-Hans.ass")
        let ep2Sub = MediaItem(name: "Show.S01E02.srt", path: "Show/Show.S01E02.srt")
        let ep10Sub = MediaItem(name: "Show.S01E010.srt", path: "Show/Show.S01E010.srt")

        let matched = MediaFormats.matchingSubtitles(
            for: ep1,
            in: [ep1, english, ep2Sub, chinese, exact, ep10Sub],
            preferredLanguage: "zh-Hans"
        )
        #expect(matched.map(\.name) == ["Show.S01E01.zh-Hans.ass", "Show.S01E01.srt", "Show.S01E01.en.srt"])
        #expect(MediaFormats.subtitleLanguageTag(for: chinese, video: ep1) == "zh-Hans")
        #expect(MediaFormats.subtitleLanguageTag(for: exact, video: ep1) == nil)
    }

    @Test func multiDimensionalSortAndWatchFiltersRespectDirectoriesAndProgress() {
        let folder = MediaItem(name: "Folder", path: "Folder", isDirectory: true)
        let smallNew = MediaItem(name: "B.mkv", path: "B.mkv", size: 100, modifiedAt: Date(timeIntervalSince1970: 200))
        let largeOld = MediaItem(name: "A.mkv", path: "A.mkv", size: 500, modifiedAt: Date(timeIntervalSince1970: 100))
        let unwatched = MediaItem(name: "C.mkv", path: "C.mkv", size: 300, modifiedAt: Date(timeIntervalSince1970: 150))

        let bySizeDesc = MediaFormats.sorted([smallNew, folder, largeOld, unwatched], by: .fileSize, ascending: false)
        #expect(bySizeDesc.map(\.name) == ["Folder", "A.mkv", "C.mkv", "B.mkv"])

        let byDateDesc = MediaFormats.sorted([smallNew, folder, largeOld, unwatched], by: .modifiedDate, ascending: false)
        #expect(byDateDesc.map(\.name) == ["Folder", "B.mkv", "C.mkv", "A.mkv"])

        let progress: [String: PlaybackProgress] = [
            smallNew.id: PlaybackProgress(itemID: smallNew.id, position: 30, duration: 100),
            largeOld.id: PlaybackProgress(itemID: largeOld.id, position: 100, duration: 100, isWatched: true)
        ]
        let favorites: Set<String> = [unwatched.id]

        #expect(MediaFormats.filtered([folder, smallNew, largeOld, unwatched], filter: .inProgress, progress: progress, favorites: favorites, includeDirectories: false).map(\.name) == ["B.mkv"])
        #expect(MediaFormats.filtered([folder, smallNew, largeOld, unwatched], filter: .watched, progress: progress, favorites: favorites, includeDirectories: false).map(\.name) == ["A.mkv"])
        #expect(MediaFormats.filtered([folder, smallNew, largeOld, unwatched], filter: .unwatched, progress: progress, favorites: favorites, includeDirectories: false).map(\.name) == ["C.mkv"])
        #expect(MediaFormats.filtered([folder, smallNew, largeOld, unwatched], filter: .favorites, progress: progress, favorites: favorites, includeDirectories: false).map(\.name) == ["C.mkv"])
    }

    @Test func webdavConnectionDirectStreamAndPlaylistValidation() throws {
        let webdav = try WebDAVConnection(name: "Alist", host: "nas.local", port: 5244, rootPath: "/dav/Movies/", username: "admin", useHTTPS: false).validated()
        #expect(webdav.endpoint?.absoluteString == "http://nas.local:5244/dav/Movies")
        #expect(webdav.endpoint?.user == nil)
        #expect(throws: FilmError.self) {
            try WebDAVConnection(name: "Bad", host: "user@nas.local", port: 443).validated()
        }

        let stream = try MediaItem.directStream(title: "Live 4K HDR", urlString: "https://example.com/live/index.m3u8")
        #expect(stream.isDirectStream && stream.isVideo && stream.localURL == nil)
        #expect(stream.streamURL?.absoluteString == "https://example.com/live/index.m3u8")
        #expect(throws: FilmError.self) {
            try MediaItem.directStream(title: "Bad", urlString: "https://user:pass@example.com/video.mp4")
        }
        #expect(throws: FilmError.self) {
            try MediaItem.directStream(title: "BadScheme", urlString: "ftp://example.com/video.mp4")
        }

        var playlist = MediaPlaylist(name: "科幻精选")
        playlist = playlist.adding(stream.id).adding(stream.id)
        #expect(playlist.itemIDs == [stream.id])
        playlist = playlist.removing(stream.id)
        #expect(playlist.itemIDs.isEmpty)
    }
}
