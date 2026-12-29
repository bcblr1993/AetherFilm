import Foundation
import Testing
import FilmDomain

@Suite struct MediaServerAndNFOTests {
    @Test func parsesMovieNFOWithRatingsGenresCastAndPlot() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <movie>
          <title>星际穿越</title>
          <originaltitle>Interstellar</originaltitle>
          <tagline>Mankind was born on Earth. It was never meant to die here.</tagline>
          <plot>一队探险家利用虫洞穿越星际寻找人类新家园。</plot>
          <year>2014</year>
          <runtime>169</runtime>
          <ratings>
            <rating name="imdb" max="10" default="true">
              <value>8.7</value>
            </rating>
          </ratings>
          <genre>科幻</genre>
          <genre>冒险</genre>
          <director>克里斯托弗·诺兰</director>
          <studio>Paramount</studio>
          <actor><name>马修·麦康纳</name></actor>
          <actor><name>安妮·海瑟薇</name></actor>
        </movie>
        """

        let info = try #require(NFOParser.parse(Data(xml.utf8)))
        #expect(info.kind == .movie)
        #expect(info.title == "星际穿越")
        #expect(info.originalTitle == "Interstellar")
        #expect(info.tagline == "Mankind was born on Earth. It was never meant to die here.")
        #expect(info.plot == "一队探险家利用虫洞穿越星际寻找人类新家园。")
        #expect(info.year == 2014)
        #expect(info.runtimeMinutes == 169)
        #expect(info.rating == 8.7)
        #expect(info.genres == ["科幻", "冒险"])
        #expect(info.directors == ["克里斯托弗·诺兰"])
        #expect(info.actors == ["马修·麦康纳", "安妮·海瑟薇"])
        #expect(info.studio == "Paramount")
    }

    @Test func parsesEpisodeDetailsNFOAndRejectsMalformedXML() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <episodedetails>
          <title>冬日将至</title>
          <showtitle>权力的游戏</showtitle>
          <season>1</season>
          <episode>1</episode>
          <rating>9.1</rating>
          <plot>守夜人巡逻遇险，临冬城迎来国王一行。</plot>
        </episodedetails>
        """

        let info = try #require(NFOParser.parse(Data(xml.utf8)))
        #expect(info.kind == .episode)
        #expect(info.title == "冬日将至")
        #expect(info.showTitle == "权力的游戏")
        #expect(info.season == 1)
        #expect(info.episode == 1)
        #expect(info.rating == 9.1)

        #expect(NFOParser.parse(Data("not xml at all <<<".utf8)) == nil)
    }

    @Test func matchesSidecarNFOAndArtworkWithoutCrossEpisodeCollisions() {
        let ep1 = MediaItem(name: "Dune.Prophecy.S01E01.2160p.mkv", path: "TV/Dune.Prophecy.S01E01.2160p.mkv")
        let ep2 = MediaItem(name: "Dune.Prophecy.S01E02.2160p.mkv", path: "TV/Dune.Prophecy.S01E02.2160p.mkv")
        let ep1NFO = MediaItem(name: "Dune.Prophecy.S01E01.2160p.nfo", path: "TV/Dune.Prophecy.S01E01.2160p.nfo")
        let ep2NFO = MediaItem(name: "Dune.Prophecy.S01E02.2160p.nfo", path: "TV/Dune.Prophecy.S01E02.2160p.nfo")
        let showNFO = MediaItem(name: "tvshow.nfo", path: "TV/tvshow.nfo")
        let poster = MediaItem(name: "poster.jpg", path: "TV/poster.jpg")
        let ep1Thumb = MediaItem(name: "Dune.Prophecy.S01E01.2160p-thumb.jpg", path: "TV/Dune.Prophecy.S01E01.2160p-thumb.jpg")
        let all = [ep1, ep2, ep1NFO, ep2NFO, showNFO, poster, ep1Thumb]

        #expect(MediaFormats.matchingNFO(for: ep1, in: all)?.id == ep1NFO.id)
        #expect(MediaFormats.matchingNFO(for: ep2, in: all)?.id == ep2NFO.id)
        #expect(MediaFormats.matchingNFO(for: ep1, in: [ep1, showNFO])?.id == showNFO.id)
        #expect(MediaFormats.matchingArtwork(for: ep1, in: all)?.id == ep1Thumb.id)
        #expect(MediaFormats.matchingArtwork(for: ep2, in: all)?.id == poster.id)
    }

    @Test func organizesLibraryIntoMoviesAndGroupedTVShowsBySeasonAndEpisode() {
        let movie1 = MediaItem(name: "Interstellar.2014.2160p.mkv", path: "/Movies/Interstellar.2014.2160p.mkv")
        let movie2 = MediaItem(name: "Blade.Runner.2049.2017.1080p.mp4", path: "/Movies/Blade.Runner.2049.2017.1080p.mp4")
        let s1e2 = MediaItem(name: "Severance.S01E02.1080p.mkv", path: "/TV/Severance.S01E02.1080p.mkv")
        let s1e1 = MediaItem(name: "Severance.S01E01.1080p.mkv", path: "/TV/Severance.S01E01.1080p.mkv")
        let s2e1 = MediaItem(name: "Severance.S02E01.2160p.mkv", path: "/TV/Severance.S02E01.2160p.mkv")

        let organized = MediaLibraryOrganizer.organize([movie1, movie2, s1e2, s1e1, s2e1])
        #expect(organized.movies.map(\.id) == [movie2.id, movie1.id])
        #expect(organized.shows.count == 1)

        let show = organized.shows[0]
        #expect(show.title == "Severance")
        #expect(show.seasons.map(\.seasonNumber) == [1, 2])
        #expect(show.seasons[0].episodes.map(\.id) == [s1e1.id, s1e2.id])
        #expect(show.seasons[1].episodes.map(\.id) == [s2e1.id])

        let progress: [String: PlaybackProgress] = [
            s1e1.id: PlaybackProgress(itemID: s1e1.id, position: 3000, duration: 3000, isWatched: true)
        ]
        #expect(show.unwatchedCount(progress: progress) == 2)
        #expect(show.nextUnwatchedEpisode(progress: progress)?.id == s1e2.id)
    }

    @Test func validatesMediaServerConnectionAndRejectsEmbeddedCredentials() throws {
        let valid = try MediaServerConnection(
            kind: .jellyfin,
            name: "Home Jellyfin",
            baseURL: "https://media.example.local:8920/jellyfin/",
            username: "viewer"
        ).validated()
        #expect(valid.baseURL == "https://media.example.local:8920/jellyfin")
        #expect(valid.endpoint == "https://media.example.local:8920/jellyfin")

        #expect(throws: FilmError.invalidConnection) {
            try MediaServerConnection(
                kind: .emby,
                name: "Bad",
                baseURL: "https://user:secret@media.example.local:8096",
                username: "user"
            ).validated()
        }
        #expect(throws: FilmError.invalidConnection) {
            try MediaServerConnection(
                kind: .jellyfin,
                name: "BadScheme",
                baseURL: "ftp://media.example.local",
                username: "user"
            ).validated()
        }
    }
}
