import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LXMusicIOSNative

@MainActor final class MusicAccountTests: XCTestCase {
    private func account(_ site: MusicSite) throws -> MusicAccount {
        let cookie: String = switch site {
        case .tx: "uin=o123; qm_keyst=fixture; euin=encoded"
        case .wy: "MUSIC_U=fixture"
        case .kg: "KugooID=123; t=fixture"
        default: "userid=123; websid=fixture"
        }
        var value = try MusicAccount(site: site, cookie: cookie)
        value.userID = "123"
        return value
    }
    private func api(_ site: MusicSite, _ reply: @escaping @Sendable (URLRequest) throws -> CatalogRow) throws -> MusicAccountPlaylists {
        let account = try account(site)
        return MusicAccountPlaylists(account: account) { request in
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertTrue(MusicAccount.accepts(host: request.url!.host!, site: site))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), account.cookie)
            XCTAssertFalse(request.httpShouldHandleCookies)
            return (try JSONSerialization.data(withJSONObject: reply(request)), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
    func testCredentialBoundariesAndRequiredFields() throws {
        for site in MusicAccount.sites {
            XCTAssertThrowsError(try MusicAccount(site: site, cookie: "tracking=1"))
            XCTAssertThrowsError(try MusicAccount(site: site, cookie: "uin=1\r\nCookie: secret"))
            XCTAssertFalse(MusicAccount.accepts(host: "y.qq.com.evil.example", site: site))
            _ = try account(site)
        }
        XCTAssertEqual(try account(.tx).userID, "123")
        XCTAssertThrowsError(try MusicAccount(site: .qs, cookie: "sessionid=fixture"))
        XCTAssertEqual(try MusicAccount.cookies("t=abc==; userid=123")["t"], "abc==")
    }
    func testAllFourPlaylistContractsAndNoCredentialsInItems() async throws {
        for site in MusicAccount.sites {
            let client = try api(site) { request in
                switch site {
                case .wy: return ["code": 200, "more": false, "playlist": [["id": 7, "name": "列表", "trackCount": 1]]]
                case .tx:
                    let args = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                    let body = try JSONSerialization.jsonObject(with: Data(args.first { $0.name == "data" }!.value!.utf8)) as! CatalogRow
                    let created = body.text("req_0.method") == "GetPlaylistByUin"
                    return ["req_0": ["code": 0, "data": ["v_playlist": created ? [["tid": 7, "title": "列表", "songcnt": 1]] : [], "hasmore": 0]]]
                case .kg:
                    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! CatalogRow
                    XCTAssertEqual(body.text("token"), "fixture")
                    let created = body.text("type") == "0"
                    return ["error_code": 0, "data": ["list": created ? [["listid": 7, "name": "列表", "count": 1]] : [], "total": created ? 1 : 0]]
                default: return ["result": "ok", "total": 1, "plist": [["id": "7", "title": "列表", "musicnum": "1"]]]
                }
            }
            let lists = try await client.playlists()
            XCTAssertEqual(lists.map(\.item.title), ["列表"])
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(lists[0].item), as: UTF8.self).contains("fixture"))
        }
    }
    func testNetEaseValidatesAccountAndRestoresTrackOrder() async throws {
        let client = try api(.wy) { request in
            switch request.url!.path {
            case "/api/nuser/account/get": return ["code": 200, "profile": ["userId": 123]]
            case "/api/user/playlist": return ["code": 200, "more": false, "playlist": []]
            case "/api/v6/playlist/detail": return ["code": 200, "playlist": ["trackCount": 2, "trackIds": [["id": 8], ["id": 7]]]]
            default: return ["code": 200, "songs": [["id": 7, "name": "后"], ["id": 8, "name": "前"]]]
            }
        }
        let validated = try await client.validated()
        XCTAssertEqual(validated.userID, "123")
        let songs = try await client.songs(MusicRemotePlaylist(item: CatalogItem(site: .wy, kind: .playlist, key: "1", title: "列表")))
        XCTAssertEqual(songs.map(\.key), ["8", "7"])
    }
    func testQQAndKugouSongContractsAndRemoteFailures() async throws {
        for site in [MusicSite.tx, .kg] {
            let client = try api(site) { request in
                if site == .tx {
                    return ["req_0": ["code": 0, "data": ["total_song_num": 1, "songlist": [["id": 123, "mid": "abc", "name": "歌曲", "singer": [["name": "歌手"]], "album": ["mid": "album", "name": "专辑"]]]]]]
                }
                XCTAssertEqual(request.url?.path, "/v4/get_list_all_file")
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-router"), "cloudlist.service.kugou.com")
                return ["error_code": 0, "data": ["count": 1, "info": [["hash": "abc", "name": "歌手 - 歌曲.mp3"]]]]
            }
            let remote = MusicRemotePlaylist(item: CatalogItem(site: site, kind: .playlist, key: "7", title: "List"))
            let items = try await client.songs(remote)
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(items[0].title, "歌曲")
            XCTAssertEqual(items[0].site, site)
            let failed = try api(site) { _ in ["error_code": 401, "req_0": ["code": 401]] }
            do { _ = try await failed.songs(remote); XCTFail("Business failure") } catch { }
        }
    }
    func testFailureAndCancellationPreserveExistingSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MusicLibraryStore(directory: directory)
        let origin = MusicPlaylistOrigin(site: .kw, accountID: "123", playlistID: "7")
        let oldSong = CatalogItem(site: .kw, kind: .song, key: "old", title: "旧歌曲")
        try store.syncPlaylist(origin, name: "旧歌单", songs: [oldSong], expected: nil)
        let old = store.playlists
        let remote = MusicRemotePlaylist(item: CatalogItem(site: .kw, kind: .playlist, key: "7", title: "新歌单"))
        let failing = try api(.kw) { request in
            let page = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "pn" }!.value
            if page == "0" { return ["result": "ok", "total": 2, "musiclist": [["id": "1", "name": "半张歌单"]]] }
            return ["result": "failed"]
        }
        do { try await failing.synchronize(remote, store: store); XCTFail("Partial update") } catch { }
        XCTAssertEqual(store.playlists, old)
        let cancelled = try api(.kw) { _ in throw CancellationError() }
        do { try await cancelled.synchronize(remote, store: store); XCTFail("Cancelled update") } catch { }
        XCTAssertEqual(store.playlists, old)
        XCTAssertEqual(MusicLibraryStore(directory: directory).playlists, old)
    }
    func testSnapshotIdentityUpdatesAndConcurrentLocalEditsAreProtected() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MusicLibraryStore(directory: directory)
        let origin = MusicPlaylistOrigin(site: .kw, accountID: "123", playlistID: "7")
        let song = CatalogItem(site: .kw, kind: .song, key: "1", title: "歌")
        let id = try store.syncPlaylist(origin, name: "歌单", songs: [song], expected: nil)
        try store.addPlaylistToLibrary(id)
        let old = store.playlists[0]
        XCTAssertEqual(try store.syncPlaylist(origin, name: "改名", songs: [], expected: old), id)
        XCTAssertEqual(store.playlists[0].inLibrary, true)
        XCTAssertThrowsError(try store.syncPlaylist(origin, name: "冲突", songs: [song], expected: old))
        try store.syncPlaylist(MusicPlaylistOrigin(site: .kw, accountID: "456", playlistID: "7"), name: "改名", songs: [song], expected: nil)
        XCTAssertEqual(store.playlists.count, 2)
        let legacy = "{\"id\":\"\(UUID().uuidString)\",\"name\":\"本地\",\"songs\":[]}"
        XCTAssertNil(try JSONDecoder().decode(MusicLibraryPlaylist.self, from: Data(legacy.utf8)).remote)
        XCTAssertNil(try JSONDecoder().decode(MusicLibraryPlaylist.self, from: Data(legacy.utf8)).inLibrary)
    }

    func testBrowsingDoesNotCreateLocalCopyAndExplicitSyncCanUpdateIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MusicLibraryStore(directory: directory)
        let client = try api(.kw) { _ in
            ["result": "ok", "total": 1, "musiclist": [["id": "1", "name": "在线歌曲"]]]
        }
        let playlist = MusicRemotePlaylist(item: CatalogItem(site: .kw, kind: .playlist, key: "7", title: "在线歌单"))
        let songs = try await client.songs(playlist)
        XCTAssertEqual(songs.count, 1)
        XCTAssertTrue(store.playlists.isEmpty)
        let id = try await client.synchronize(playlist, store: store)
        try store.addPlaylistToLibrary(id)
        try store.remove(songs[0], from: id)
        let updated = try await client.synchronize(playlist, store: store)
        XCTAssertEqual(updated, id)
        XCTAssertEqual(store.playlists.count, 1)
        XCTAssertEqual(store.playlists[0].songs, songs)
        XCTAssertEqual(store.playlists[0].inLibrary, true)
    }
    func testBusinessErrorsDoNotBecomeEmptySuccessAndCrossPlatformIsRejected() async throws {
        for site in MusicAccount.sites {
            let client = try api(site) { _ in [:] }
            do { _ = try await client.playlists(); XCTFail("Malformed") } catch { }
        }
        let client = try api(.tx) { _ in XCTFail("Cross-platform request"); return [:] }
        do { _ = try await client.songs(MusicRemotePlaylist(item: CatalogItem(site: .kw, kind: .playlist, key: "1", title: "List"))); XCTFail() } catch { }
    }
    func testKugouSignatureAndSongMapping() {
        XCTAssertEqual(MusicAccountPlaylists.kugouSignature(["b": "2", "a": "1"], body: Data("{}".utf8)), "1b2ecb9deb4cc0c02364a3c159c2b79b")
        let song = MusicAccountPlaylists.song(["hash": "ABC", "name": "歌手 - 歌曲.mp3", "timelen": 90000,
                                              "singerinfo": [["name": "歌手"]], "albuminfo": ["name": "专辑"]], site: .kg)
        XCTAssertEqual(song.title, "歌曲"); XCTAssertEqual(song.subtitle, "歌手")
        XCTAssertEqual(song.fields["songmid"], "ABC"); XCTAssertEqual(song.fields["duration"], "90")
    }
}
