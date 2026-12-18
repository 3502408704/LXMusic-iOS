import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LXMusicIOSNative

final class CatalogQishuiTests: XCTestCase, @unchecked Sendable {
    private static let id = "7197717475881682977"
    private static var track: CatalogRow {
        ["id": id, "name": "测试歌曲", "duration": 292905, "artists": [["id": "6816659944444528642", "name": "歌手"]],
         "album": ["id": "7155891021140723715", "name": "专辑", "url_cover": ["uri": "cover", "urls": ["https://p3-luna.douyinpic.com/img/"], "template_prefix": "tplv-b829550vbb"]],
         "audio_info": ["play_url": "https://ignored.example/private"]]
    }
    private func fixture(_ reply: @escaping @Sendable (URLRequest) throws -> CatalogRow) -> NativeCatalog {
        NativeCatalog { request in
            (try JSONSerialization.data(withJSONObject: reply(request)), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
    func testTrackIdentityAndScriptPayloadPreserveLargeIDsWithoutMediaFields() {
        let item = NativeCatalog.qishuiItem(Self.track, .song)
        XCTAssertEqual(item.key, Self.id)
        XCTAssertEqual(item.fields["duration"], "292")
        XCTAssertEqual(item.subtitle, "歌手")
        XCTAssertEqual(item.artwork?.absoluteString, "https://p3-luna.douyinpic.com/img/cover~tplv-b829550vbb-image:480:480.image")
        let info = MusicScriptWire.musicInfo(item)
        XCTAssertEqual(info["source"] as? String, "qs")
        XCTAssertEqual(info["songmid"] as? String, Self.id)
        XCTAssertNil(info["audio_info"])
    }
    func testBoardsAndAlbumUseCompleteListsAndLocalSlices() async throws {
        let api = fixture { request in
            if request.url!.path.contains("charts") {
                return ["status_info": [:], "chart": ["count_tracks": 2, "track_ranks": [["track": Self.track], ["track": Self.track.merging(["id": "2"]) { _, n in n }]]]]
            }
            return ["status_info": [:], "album_info": ["count_tracks": 1], "tracks": [Self.track]]
        }
        let boards = try await api.collections(.qs, kind: .board)
        XCTAssertEqual(boards.count, 4)
        let last = try await api.tracksPage(boards[0], query: CatalogQuery(page: 2, pageSize: 1))
        XCTAssertEqual(last.items.map(\.key), ["2"])
        XCTAssertFalse(last.hasMore)
        let album = try await api.tracks(CatalogItem(site: .qs, kind: .album, key: "3", title: "Album"))
        XCTAssertEqual(album.first?.key, Self.id)
    }
    func testPlaylistUsesReturnedCursorAndSkipsNonTrackResources() async throws {
        let api = fixture { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! CatalogRow
            let first = body.text("cursor") == "0"
            if !first { XCTAssertEqual(body.text("cursor"), "opaque-next") }
            return ["status_info": [:], "has_more": first, "next_cursor": "opaque-next", "media_resources": [
                ["id": "99", "type": "video", "entity": ["video": ["video_id": "99", "vid": "v1e00not-a-catalog-id"]]],
                ["type": "track", "entity": ["track_wrapper": ["track": Self.track.merging(["id": first ? Self.id : "2"]) { _, n in n }]]]
            ]]
        }
        let list = CatalogItem(site: .qs, kind: .playlist, key: "7", title: "List")
        let first = try await api.tracksPage(list)
        let second = try await api.tracksPage(list, query: CatalogQuery(page: 2))
        XCTAssertTrue(first.hasMore)
        XCTAssertFalse(second.hasMore)
        XCTAssertEqual(second.items.map(\.key), ["2"])
    }
    func testMixedPlaylistCountsVideosWithoutShowingThemAsSongs() async throws {
        for paged in [false, true] {
            let api = fixture { request in
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! CatalogRow
                let first = body.text("cursor") == "0"
                let video: CatalogRow = ["id": "99", "type": "video", "entity": ["video": ["video_id": "99", "vid": "v1e00not-a-catalog-id"]]]
                let track: CatalogRow = ["id": Self.id, "type": "track", "entity": ["track_wrapper": ["track": Self.track]]]
                let second: CatalogRow = ["id": "2", "type": "track", "entity": ["track_wrapper": ["track": Self.track.merging(["id": "2"]) { _, n in n }]]]
                var response: CatalogRow = ["status_info": [:], "playlist": ["id": "7", "count_tracks": 3],
                    "media_resources": paged ? (first ? [video, track] : [second]) : [video, track, second],
                    "next_cursor": first ? "30" : "33"]
                if paged && first { response["has_more"] = true }
                return response
            }
            let playlist = CatalogItem(site: .qs, kind: .playlist, key: "7", title: "Mixed")
            let first = try await api.tracksPage(playlist)
            XCTAssertEqual(first.total, 2)
            let songs = try await MusicPlaylistImportModel.collectTracks { page in
                try await api.tracksPage(playlist, query: CatalogQuery(page: page))
            }
            XCTAssertEqual(songs.map(\.key), [Self.id, "2"])
        }
    }

    func testVideoOnlyPageAdvancesBeforeReturningTracks() async throws {
        let api = fixture { request in
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! CatalogRow
            let first = body.text("cursor") == "0"
            if !first { XCTAssertEqual(body.text("cursor"), "video-next") }
            var response: CatalogRow = ["status_info": [:], "playlist": ["id": "7", "count_tracks": 2], "next_cursor": "video-next",
                "media_resources": first
                    ? [["id": "99", "type": "video", "entity": ["video": ["video_id": "99", "vid": "v1e00not-a-catalog-id"]]]]
                    : [["id": Self.id, "type": "track", "entity": ["track_wrapper": ["track": Self.track]]]]]
            if first { response["has_more"] = true }
            return response
        }
        let playlist = CatalogItem(site: .qs, kind: .playlist, key: "7", title: "Mixed")
        let page = try await api.tracksPage(playlist)
        XCTAssertEqual(page.items.map(\.key), [Self.id])
        XCTAssertEqual(page.total, 1)
        XCTAssertFalse(page.hasMore)
    }

    func testVideoOnlyPlaylistIsEmptyAndMissingResourcesStillFail() async throws {
        for total in [1, 2] {
            for emptyTail in [false, true] {
                let api = fixture { request in
                    let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! CatalogRow
                    var response: CatalogRow = ["status_info": [:], "playlist": ["id": "7", "count_tracks": total]]
                    if body.text("cursor") == "0" {
                        response["media_resources"] = [["id": "99", "type": "video", "entity": ["video": ["video_id": "99", "vid": "v1e00not-a-catalog-id"]]]]
                        if emptyTail { response["has_more"] = true; response["next_cursor"] = "30" }
                    }
                    return response
                }
                do {
                    let page = try await api.tracksPage(CatalogItem(site: .qs, kind: .playlist, key: "7", title: "Videos"))
                    XCTAssertEqual(total, 1)
                    XCTAssertTrue(page.items.isEmpty)
                    XCTAssertEqual(page.total, 0)
                    XCTAssertFalse(page.hasMore)
                } catch NativeCatalogError.malformed { XCTAssertEqual(total, 2) }
            }
        }
    }

    func testVideoOnlyContinuationRejectsRepeatedResourcesAndCursors() async throws {
        for cycle in [true, false] {
            let api = fixture { request in
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! CatalogRow
                return ["status_info": [:], "playlist": ["id": "7", "count_tracks": 10], "has_more": true,
                    "next_cursor": cycle ? "repeat" : body.text("cursor") + "1",
                    "media_resources": [["id": "99", "type": "video", "entity": ["video": ["video_id": "99", "vid": "v1e00not-a-catalog-id"]]]]]
            }
            do {
                _ = try await api.tracksPage(CatalogItem(site: .qs, kind: .playlist, key: "7", title: "Videos"))
                XCTFail("Unbounded video continuation")
            } catch NativeCatalogError.malformed { }
        }
    }

    func testEmptyFinalPageRequiresPreviouslyLoadedTotal() async throws {
        for total in [1, 2] {
            let api = fixture { request in
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! CatalogRow
                var response: CatalogRow = ["status_info": [:], "playlist": ["id": "7", "count_tracks": total]]
                if body.text("cursor") == "0" {
                    response["has_more"] = true
                    response["next_cursor"] = "30"
                    response["media_resources"] = [["type": "track", "entity": ["track_wrapper": ["track": Self.track]]]]
                }
                return response
            }
            let playlist = CatalogItem(site: .qs, kind: .playlist, key: "7", title: "List")
            do {
                let songs = try await MusicPlaylistImportModel.collectTracks { page in
                    try await api.tracksPage(playlist, query: CatalogQuery(page: page))
                }
                XCTAssertEqual(total, 1)
                XCTAssertEqual(songs.map(\.key), [Self.id])
            } catch NativeCatalogError.malformed { XCTAssertEqual(total, 2) }
        }
    }

    func testPlaylistOmittedEndFlagRequiresAllTracks() async throws {
        let list = CatalogItem(site: .qs, kind: .playlist, key: "7", title: "List")
        for total in [1, 2, 3] {
            let api = fixture { request in
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! CatalogRow
                let first = body.text("cursor") == "0"
                let track = Self.track.merging(["id": first ? "1" : "2"]) { _, n in n }
                var data: CatalogRow = ["status_info": [:], "playlist": ["id": "7", "count_tracks": total],
                    "media_resources": [["type": "track", "entity": ["track_wrapper": ["track": track]]]],
                    "next_cursor": first ? "19" : "48"]
                if total > 1 && first { data["has_more"] = true }
                return data
            }
            do {
                let songs = try await MusicPlaylistImportModel.collectTracks { page in
                    try await api.tracksPage(list, query: CatalogQuery(page: page))
                }
                XCTAssertEqual(songs.map(\.key), total == 1 ? ["1"] : ["1", "2"])
                XCTAssertNotEqual(total, 3)
            } catch NativeCatalogError.malformed { XCTAssertEqual(total, 3) }
        }
    }

    func testMalformedOrIncompleteResponseIsNotAnEmptySuccess() async {
        for response: CatalogRow in [[:], ["status_info": ["code": 401]], ["status_info": [:], "album_info": ["count_tracks": 2], "tracks": [Self.track]]] {
            let bytes = try! JSONSerialization.data(withJSONObject: response)
            let api = NativeCatalog { request in (bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) }
            do { _ = try await api.tracks(CatalogItem(site: .qs, kind: .album, key: "3", title: "Album")); XCTFail("Incomplete") }
            catch { }
        }
    }
    func testRecommendationPagesShareOneSnapshot() async throws {
        actor Requests {
            var count = 0
            func record() -> Int { count += 1; return count }
        }
        let requests = Requests()
        let api = NativeCatalog { request in
            let count = await requests.record()
            XCTAssertEqual(count, 1, "Subsequent pages must not fetch a different recommendation set")
            let data: CatalogRow = ["status_info": [:], "inner_block": [["resources": [
                ["entity": ["playlist": ["id": "1", "title": "A"]]],
                ["entity": ["playlist": ["id": "2", "title": "B"]]]
            ]]]]
            return (try JSONSerialization.data(withJSONObject: data), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let first = try await api.collectionsPage(.qs, kind: .playlist, query: CatalogQuery(pageSize: 1))
        let second = try await api.collectionsPage(.qs, kind: .playlist, query: CatalogQuery(page: 2, pageSize: 1))
        XCTAssertEqual(first.items.map(\.key), ["1"])
        XCTAssertEqual(second.items.map(\.key), ["2"])
        XCTAssertFalse(second.hasMore)
    }
    func testSearchPreservesOrderAndUsesOnlyMatchedTrackIDs() async throws {
        let api = fixture { request in
            switch request.url?.path {
            case "/luna/pc/sug":
                func hit(_ type: String, _ id: String) -> CatalogRow {
                    ["content_type": type, "entity": [type: ["id": id]], "suggestion": "结果", "group_id": "999"]
                }
                return ["status_info": [:], "sugs": [hit("artist", "3"), hit("album", "4"), hit("playlist", "5"),
                    hit("track", Self.id), hit("track", "2"), hit("track", Self.id), hit("track", "../")]]
            case "/luna/media":
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! CatalogRow
                XCTAssertEqual(try body.list("media").map { $0.text("id") }, [Self.id, "2"])
                return ["status_info": [:], "media": ["2", "9", Self.id].map { id in
                    ["entity": ["track_wrapper": ["track": Self.track.merging(["id": id]) { _, n in n }]]]
                }]
            default: throw NativeCatalogError.unsupported
            }
        }
        let songs = try await api.searchPage("歌曲", site: .qs, kind: .song)
        XCTAssertEqual(songs.items.map(\.key), [Self.id, "2"])
        XCTAssertEqual(songs.items.first?.subtitle, "歌手")
        XCTAssertFalse(songs.hasMore)
    }

    func testSceneCategoriesUseFullPlaylistSearch() async throws {
        let api = fixture { request in
            if request.url?.path == "/luna/feed/mode" {
                let scene: CatalogRow = ["type": "scene_mode", "text": "粤语", "entity": ["feed_scene_mode": ["scene_mode_id": 10]]]
                return ["status_info": [:], "feed_mode_block": [["title": "场景音乐", "feed_mode": [scene, scene, ["type": "other", "text": "其他"]]]]]
            }
            XCTAssertEqual(request.url?.path, "/luna/pc/search/playlist")
            let params = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(params?.first { $0.name == "q" }?.value, "粤语")
            return Self.searchReply(.playlist, rows: [["id": "7", "title": "粤语精选", "type": 3]])
        }
        let categories = try await api.categories(.qs, kind: .playlist)
        XCTAssertEqual(categories.map(\.name), ["粤语"])
        XCTAssertEqual(categories.first?.group, "场景音乐")
        let page = try await api.collectionsPage(.qs, kind: .playlist, query: CatalogQuery(category: XCTUnwrap(categories.first).id))
        XCTAssertEqual(page.items.map(\.key), ["7"])
        XCTAssertEqual(page.items.map(\.title), ["粤语精选"])
        XCTAssertEqual(page.items.first?.fields["playlistType"], "3")
    }

    func testArtistTracksUseOpaqueCursor() async throws {
        let api = fixture { request in
            XCTAssertEqual(request.url?.path, "/luna/pc/artists/12/tracks")
            let params = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            let cursor = params?.first { $0.name == "cursor" }?.value
            if cursor == "0" { return ["status_info": [:], "tracks": [Self.track], "has_more": true, "next_cursor": "a+b"] }
            XCTAssertEqual(cursor, "a+b")
            return ["status_info": [:], "tracks": [["id": "20", "name": "下一首"]]]
        }
        let artist = CatalogItem(site: .qs, kind: .artist, key: "12", title: "歌手")
        let first = try await api.tracksPage(artist)
        let last = try await api.tracksPage(artist, query: CatalogQuery(page: 2))
        XCTAssertTrue(first.hasMore)
        XCTAssertFalse(last.hasMore)
        XCTAssertEqual(last.items.map(\.key), ["20"])
    }

    func testLyricUsesExactTrackAndKeepsRelativeWordTimes() async throws {
        let api = BuiltinLyrics { request in
            XCTAssertEqual(request.url?.path, "/luna/h5/seo_track")
            let response: CatalogRow = ["status_info": [:], "seo_track": ["track": ["id": Self.id]],
                "lyric": ["content": "[61234,700]<0,300,0>你<300,400,0>好\n[63000,600]再见"]]
            return (try JSONSerialization.data(withJSONObject: response), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let item = NativeCatalog.qishuiItem(Self.track, .song)
        let lrc = try await api.lyric(for: item)
        XCTAssertEqual(lrc, "[01:01.234]你好\n[01:03.000]再见")
        let raw = try await api.wordLyric(for: item)
        let lyrics = try XCTUnwrap(KaraokeLyrics.parse(kwlrc: raw))
        XCTAssertEqual(lyrics.lines[0].words[1].start, 61.534, accuracy: 0.0001)
    }

    func testPlaylistRejectsCyclicCursorAndDuplicateFinalTrack() async throws {
        for repeatedCursor in [true, false] {
            let api = fixture { request in
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! CatalogRow
                let first = body.text("cursor") == "0"
                var response: CatalogRow = ["status_info": [:], "next_cursor": "A", "playlist": ["count_tracks": 2],
                    "media_resources": [["type": "track", "entity": ["track_wrapper": ["track": Self.track]]]]]
                if first || repeatedCursor { response["has_more"] = true }
                return response
            }
            let item = CatalogItem(site: .qs, kind: .playlist, key: "7", title: "List")
            _ = try await api.tracksPage(item)
            do {
                _ = try await api.tracksPage(item, query: CatalogQuery(page: 2))
                XCTFail("Invalid continuation")
            } catch NativeCatalogError.malformed { }
        }
    }

    private static func searchReply(_ kind: CatalogKind = .playlist, rows: [CatalogRow], more: Bool = false, next: String = "") -> CatalogRow {
        ["status_info": [:], "result_groups": [["id": kind.rawValue + "s", "has_more": more, "next_cursor": next,
            "data": rows.map { ["meta": ["item_type": kind.rawValue], "entity": [kind.rawValue: $0], "group_id": "999"] }]]]
    }

    func testWebSearchFollowsServerCursorAndSessionWithoutDroppingRows() async throws {
        actor Session {
            var id: String?
            func check(_ value: String) {
                if let id { XCTAssertEqual(value, id) } else { id = value }
            }
        }
        let session = Session()
        let api = NativeCatalog { request in
            XCTAssertEqual(request.url?.path, "/luna/pc/search/playlist")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let params = Dictionary(uniqueKeysWithValues: URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(params["device_platform"], "web")
            XCTAssertEqual(params["channel"], "pc_web")
            XCTAssertEqual(params["q"], "粤语 & R&B")
            XCTAssertEqual(params["count"], "1")
            XCTAssertNotNil(UUID(uuidString: params["search_id"]!))
            await session.check(params["search_id"]!)
            let first = params["cursor"] == "0"
            if !first { XCTAssertEqual(params["cursor"], "20+a/b=") }
            let ids = first ? [Self.id, "7197717475881682978"] : ["7197717475881682979"]
            let data = Self.searchReply(rows: ids.map { ["id": $0, "title": "实体名称", "type": 2, "owner": ["nickname": "创建者"]] }, more: first, next: first ? "20+a/b=" : "")
            return (try JSONSerialization.data(withJSONObject: data), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let first = try await api.searchPage("粤语 & R&B", site: .qs, kind: .playlist, query: CatalogQuery(pageSize: 1))
        let second = try await api.searchPage("粤语 & R&B", site: .qs, kind: .playlist, query: CatalogQuery(page: 2, pageSize: 1))
        XCTAssertEqual(first.items.map(\.key), [Self.id, "7197717475881682978"])
        XCTAssertEqual(first.items.first?.subtitle, "创建者")
        XCTAssertEqual(first.items.first?.fields["playlistType"], "2")
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(second.items.map(\.key), ["7197717475881682979"])
        XCTAssertFalse(second.hasMore)
    }

    func testWebSearchRejectsGatedMalformedAndCyclicResults() async throws {
        for response: CatalogRow in [
            ["status_info": [:], "extra": ["empty_search": 1]],
            ["status_info": [:]],
            Self.searchReply(rows: [["id": "bad", "title": "坏 ID"]]),
            Self.searchReply(rows: [], more: true, next: "20"),
            Self.searchReply(rows: [["id": "7", "title": "重复游标"]], more: true, next: "0")
        ] {
            let bytes = try JSONSerialization.data(withJSONObject: response)
            let api = NativeCatalog { request in (bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) }
            do { _ = try await api.search("粤语", site: .qs, kind: .playlist); XCTFail("Invalid search must not become empty success") }
            catch { }
        }
        let api = fixture { _ in Self.searchReply(rows: [["id": "7", "title": "重复"]], more: true, next: "20") }
        _ = try await api.searchPage("粤语", site: .qs, kind: .playlist)
        do { _ = try await api.searchPage("粤语", site: .qs, kind: .playlist, query: CatalogQuery(page: 2)); XCTFail("Cyclic cursor") }
        catch NativeCatalogError.malformed { }
    }

    func testWebSearchTypesEmptyResultsAndCategoryKeyword() async throws {
        let api = fixture { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            if request.url?.path == "/luna/pc/search/album" {
                XCTAssertEqual(query?.first { $0.name == "q" }?.value, "歌手")
                return Self.searchReply(.album, rows: [["id": "4", "name": "专辑"]])
            }
            if request.url?.path == "/luna/pc/search/artist" { return Self.searchReply(.artist, rows: []) }
            XCTAssertEqual(query?.first { $0.name == "q" }?.value, "快乐")
            return Self.searchReply(rows: [["id": "5", "title": "快乐"]])
        }
        let albums = try await api.search("歌手", site: .qs, kind: .album)
        XCTAssertEqual(albums.map(\.key), ["4"])
        let artists = try await api.searchPage("空", site: .qs, kind: .artist)
        XCTAssertTrue(artists.items.isEmpty)
        XCTAssertFalse(artists.hasMore)
        let lists = try await api.collectionsPage(.qs, kind: .playlist, query: CatalogQuery(category: "快乐时光"))
        XCTAssertEqual(lists.items.map(\.key), ["5"])
    }

    func testPlaylistTypeAndExactTrackIdentityReachScript() async throws {
        let playlist = NativeCatalog.qishuiItem(["id": "7258186671043805223", "title": "歌单", "type": 2], .playlist)
        let api = fixture { request in
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! CatalogRow
            XCTAssertEqual(body.text("playlist_id"), playlist.key)
            XCTAssertEqual(body["playlist_type"] as? Int, 2)
            return ["status_info": [:], "playlist": ["id": playlist.key, "count_tracks": 1],
                "media_resources": [["id": Self.id, "type": "track", "entity": ["track_wrapper": ["track": Self.track]]]]]
        }
        let songs = try await api.tracks(playlist)
        let song = try XCTUnwrap(songs.first)
        XCTAssertEqual(song.key, Self.id)
        XCTAssertEqual(MusicScriptWire.musicInfo(song)["songmid"] as? String, Self.id)
        XCTAssertNotEqual(song.key, playlist.key)
    }

    func testPlaylistRejectsMismatchedPlaylistAndResourceIDs() async {
        for mismatch in ["playlist", "id", "resource_id"] {
            let api = fixture { _ in
                var resource: CatalogRow = ["type": "track", "entity": ["track_wrapper": ["track": Self.track]]]
                if mismatch != "playlist" { resource[mismatch] = "9" }
                return ["status_info": [:], "playlist": ["id": mismatch == "playlist" ? "8" : "7", "count_tracks": 1], "media_resources": [resource]]
            }
            do { _ = try await api.tracks(CatalogItem(site: .qs, kind: .playlist, key: "7", title: "List")); XCTFail("Wrong identity") }
            catch NativeCatalogError.malformed { }
            catch { XCTFail("Unexpected error: \(error)") }
        }
    }

    func testLyricRejectsWrongRecording() async throws {
        let api = fixture { _ in ["status_info": [:], "seo_track": ["track": ["id": "7"]],
            "lyric": ["content": "[300,800]<0,800,0>错"]] }
        do { _ = try await api.qishuiLyric(Self.id); XCTFail("Wrong song") }
        catch NativeCatalogError.malformed { }
    }

    func testSearchRestartClearsContinuationAndIsolatesQueries() async throws {
        let cursors = QishuiCursors()
        _ = try await cursors.record(key: "粤语", page: 1, cursor: "0", next: "20", ids: ["1"], total: nil,
                                     more: true, playlist: false, searchID: "old")
        _ = try await cursors.record(key: "快乐", page: 1, cursor: "0", next: "happy+20", ids: ["2"], total: nil,
                                     more: true, playlist: false, searchID: "happy")
        _ = try await cursors.record(key: "粤语", page: 1, cursor: "0", next: "20", ids: ["1"], total: nil,
                                     more: true, playlist: false, searchID: "new")
        do {
            _ = try await cursors.record(key: "粤语", page: 2, cursor: "20", next: "40", ids: ["3"], total: nil,
                                         more: true, playlist: false, searchID: "old")
            XCTFail("Stale session")
        } catch NativeCatalogError.unavailable { }
        _ = try await cursors.record(key: "粤语", page: 1, cursor: "0", next: "", ids: [], total: nil,
                                     more: false, playlist: false, searchID: "empty")
        do { _ = try await cursors.cursor("粤语", page: 2); XCTFail("Old continuation survived") }
        catch NativeCatalogError.unavailable { }
        let other = try await cursors.cursor("快乐", page: 2)
        XCTAssertEqual(other, "happy+20")
    }

    func testLivePlaylistSearchPaginationAndDetailIdentity() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LX_QISHUI_LIVE"] == "1")
        let api = NativeCatalog()
        for keyword in ["粤语", "快乐", "通勤"] {
            var ids = Set<String>()
            for page in 1...3 {
                let result = try await api.searchPage(keyword, site: .qs, kind: .playlist, query: CatalogQuery(page: page))
                XCTAssertTrue(result.hasMore, keyword)
                XCTAssertFalse(Set(result.items.map(\.key)).subtracting(ids).isEmpty, keyword)
                ids.formUnion(result.items.map(\.key))
                if page == 1 {
                    let playlist = try XCTUnwrap(result.items.first)
                    let songs = try await api.tracksPage(playlist)
                    XCTAssertFalse(songs.items.isEmpty, keyword)
                    for song in songs.items {
                        XCTAssertNotEqual(song.key, playlist.key)
                        XCTAssertEqual(MusicScriptWire.musicInfo(song)["songmid"] as? String, song.key)
                    }
                }
            }
            XCTAssertGreaterThan(ids.count, 20, keyword)
            print("Qishui playlist search \(keyword): \(ids.count) unique IDs across 3 pages")
        }
    }

    func testLiveMixedPlaylistLoadsSongs() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LX_QISHUI_LIVE"] == "1")
        let playlist = CatalogItem(site: .qs, kind: .playlist, key: "7705385467953365028", title: "专注模式", fields: ["playlistType": "2"])
        let api = NativeCatalog()
        let songs = try await MusicPlaylistImportModel.collectTracks { page in
            try await api.tracksPage(playlist, query: CatalogQuery(page: page))
        }
        XCTAssertFalse(songs.isEmpty)
        XCTAssertTrue(songs.allSatisfy { $0.kind == .song && $0.fields["songmid"] == $0.key })
        print("Qishui mixed playlist: \(songs.count) songs")
    }

    func testLiveQishuiSearchCategoriesLyricsAndCompletePlaylist() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LX_QISHUI_LIVE"] == "1")
        let api = NativeCatalog()
        let categories = try await api.categories(.qs, kind: .playlist)
        let genre = try XCTUnwrap(categories.first { $0.name == "粤语" })
        let lists = try await api.collectionsPage(.qs, kind: .playlist, query: CatalogQuery(category: genre.id))
        XCTAssertFalse(lists.items.isEmpty)
        for kind in CatalogKind.searchKinds {
            let results = try await api.search("成龙", site: .qs, kind: kind)
            let first = try XCTUnwrap(results.first, kind.rawValue)
            if kind != .song {
                let songs = try await api.tracksPage(first)
                XCTAssertFalse(songs.items.isEmpty, kind.rawValue)
            }
        }
        let item = NativeCatalog.qishuiItem(Self.track, .song)
        let lrc = try await BuiltinLyrics().lyric(for: item)
        XCTAssertTrue(BuiltinLyrics.timedLines(from: lrc).contains { $0.time != nil })
        let raw = try await BuiltinLyrics().wordLyric(for: item)
        XCTAssertTrue(KaraokeLyrics.parse(kwlrc: raw)?.lines.contains { $0.words.count > 1 } == true)
        let playlist = CatalogItem(site: .qs, kind: .playlist, key: "7031089117811738632", title: "慢跑")
        let songs = try await MusicPlaylistImportModel.collectTracks { page in
            try await api.tracksPage(playlist, query: CatalogQuery(page: page))
        }
        let first = try await api.tracksPage(playlist)
        XCTAssertEqual(songs.count, first.total)
    }

    func testLiveQishuiBrowse() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LX_QISHUI_LIVE"] == "1")
        let api = NativeCatalog()
        let boards = try await api.collections(.qs, kind: .board)
        let first = try await api.tracksPage(boards[0])
        print("QISHUI board page 1", first.items.count)
        let second = try await api.tracksPage(boards[0], query: CatalogQuery(page: 2))
        print("QISHUI board page 2", second.items.count)
        XCTAssertEqual(first.items.count + second.items.count, 50)
        let playlists = try await api.collections(.qs, kind: .playlist)
        print("QISHUI playlists", playlists.count)
        XCTAssertFalse(playlists.isEmpty)
        let songs = try await api.tracksPage(playlists[0])
        print("QISHUI playlist page 1", playlists[0].key, songs.items.count, songs.total as Any, songs.hasMore)
        XCTAssertFalse(songs.items.isEmpty)
        if songs.hasMore {
            let next = try await api.tracksPage(playlists[0], query: CatalogQuery(page: 2))
            XCTAssertFalse(next.items.isEmpty)
            XCTAssertTrue(Set(songs.items.map(\.id)).isDisjoint(with: next.items.map(\.id)))
        }
    }
}
