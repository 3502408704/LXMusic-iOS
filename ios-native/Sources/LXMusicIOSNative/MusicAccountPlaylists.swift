import Foundation

struct MusicRemotePlaylist: Identifiable, Sendable {
    let item: CatalogItem
    var count: Int?
    var id: String { item.id }
}

struct MusicAccountPlaylists: Sendable {
    let account: MusicAccount
    private let catalog: NativeCatalog

    init(account: MusicAccount, transport: @escaping NativeCatalog.Transport = MusicAccountHTTP.transport) {
        self.account = account
        catalog = NativeCatalog { request in
            guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
                  url.port == nil || url.port == 443,
                  MusicAccount.accepts(host: url.host ?? "", site: account.site) else { throw MusicAccountError.invalidCredential }
            var request = request
            request.httpShouldHandleCookies = false
            request.setValue(account.cookie, forHTTPHeaderField: "Cookie")
            request.setValue(MusicAccount.loginURL(account.site).absoluteString, forHTTPHeaderField: "Referer")
            return try await transport(request)
        }
    }

    func validated() async throws -> MusicAccount {
        var result = account
        if account.site == .wy {
            let data = try await netease("nuser/account/get")
            let id = data.text("profile.userId", "account.id")
            guard (Int64(id) ?? 0) > 0 else { throw MusicAccountError.expired }
            result.userID = id
        }
        // A cookie's presence alone does not prove that the server still accepts it.
        _ = try await MusicAccountPlaylists(account: result, catalog: catalog).playlists()
        return result
    }

    private init(account: MusicAccount, catalog: NativeCatalog) { self.account = account; self.catalog = catalog }

    func playlists() async throws -> [MusicRemotePlaylist] {
        guard (Int64(account.userID) ?? 0) > 0 else { throw MusicAccountError.expired }
        switch account.site {
        case .wy:
            return try await collect { page in
                let data = try await netease("user/playlist", ["uid": account.userID, "limit": "100", "offset": String((page - 1) * 100), "includeVideo": "true"])
                let rows = try data.list("playlist")
                let lists = try rows.map { try remote($0, id: $0.text("id"), name: $0.text("name"), count: $0.text("trackCount")) }
                guard let more = data["more"] as? Bool else { throw MusicAccountError.incomplete }
                return (lists, more)
            }
        case .tx:
            let data = try await qq("music.musicasset.PlaylistBaseRead", "GetPlaylistByUin", ["uin": account.userID])
            var lists = try Self.qqList(data).map { try qqPlaylist($0) }
            let values = try MusicAccount.cookies(account.cookie)
            guard let euin = values["euin"] else { throw MusicAccountError.invalidCredential }
            lists += try await collect { page in
                let data = try await qq("music.musicasset.PlaylistFavRead", "CgiGetPlaylistFavInfo",
                                        ["uin": euin, "offset": (page - 1) * 100, "size": 100])
                let rows = try Self.qqList(data)
                let more = data.text("hasmore")
                guard ["0", "1"].contains(more) else { throw MusicAccountError.incomplete }
                return (try rows.map { try qqPlaylist($0) }, more == "1")
            }
            var seen = Set<String>()
            return lists.filter { seen.insert($0.id).inserted }
        case .kg:
            var lists: [MusicRemotePlaylist] = []
            for type in 0...1 {
                lists += try await collect { page in
                    let data = try await kugou("/v7/get_all_list", ["total_ver": 979, "type": type, "page": page, "pagesize": 100])
                    let rows = try Self.array(data, paths: ["data.list", "data.info", "data.playlists", "data"])
                    let items = try rows.map { row in
                        try remote(row, id: row.text("listid", "list_id", "specialid", "id", "special_id"),
                                   name: row.text("name", "list_name", "specialname", "title"), count: row.text("count", "filecount", "songcount"))
                    }
                    return (items, try Self.more(data, path: "data.total", consumed: (page - 1) * 100, received: rows.count, size: 100))
                }
            }
            var seen = Set<String>()
            return lists.filter { seen.insert($0.id).inserted }
        case .kw:
            return try await collect { page in
                let data = try await kuwo(["op": "getuserlist", "uid": account.userID, "pn": String(page - 1), "rn": "100"])
                let rows = try data.list("plist")
                let visible = rows.filter {
                    !["MOBI_DEFAULT", "ORDER", "TAG", "RADIO", "ARTIST"].contains($0.text("type"))
                        && (!$0.text("title").isEmpty || $0.text("type") == "PC_DEFAULT")
                }
                let items = try visible.map { row in
                    try remote(row, id: row.text("id"), name: row.text("title").isEmpty && row.text("type") == "PC_DEFAULT" ? "默认列表" : row.text("title"), count: row.text("musicnum"))
                }
                return (items, try Self.more(data, path: "total", consumed: (page - 1) * 100, received: rows.count, size: 100))
            }
        default: throw NativeCatalogError.unsupported
        }
    }

    func songs(_ playlist: MusicRemotePlaylist) async throws -> [CatalogItem] {
        guard playlist.item.site == account.site, (Int64(playlist.item.key) ?? 0) > 0 else { throw NativeCatalogError.malformed }
        if account.site == .wy { return try await neteaseSongs(playlist.item.key) }
        var result: [CatalogItem] = [], seen = Set<String>()
        for page in 1...1000 {
            try Task.checkCancellation()
            let rows: [CatalogRow], more: Bool
            switch account.site {
            case .tx:
                let data = try await qq("music.srfDissInfo.DissInfo", "CgiGetDiss", [
                    "disstid": Int64(playlist.item.key)!, "onlysonglist": 0, "song_begin": result.count,
                    "song_num": 100, "tag": 1, "userinfo": 1
                ])
                rows = try data.list("songlist")
                more = try Self.more(data, path: "total_song_num", consumed: result.count, received: rows.count, size: 100)
            case .kg:
                let data = try await kugou("/v4/get_list_all_file", ["listid": Int64(playlist.item.key)!, "page": page,
                    "pagesize": 100, "area_code": 1, "show_relate_goods": 0, "allplatform": 1, "show_cover": 1, "type": 0])
                rows = try data.list("data.info")
                more = try Self.more(data, path: "data.count", consumed: result.count, received: rows.count, size: 100)
            case .kw:
                let data = try await kuwo(["op": "getlistinfo", "pid": playlist.item.key, "pn": String(page - 1), "rn": "100",
                    "identity": "kuwo", "pcmp4": "1", "vipver": "MUSIC_9.0.5.0_W1", "newver": "1"])
                rows = try data.list("musiclist")
                more = try Self.more(data, path: "total", consumed: result.count, received: rows.count, size: 100)
            default: throw NativeCatalogError.unsupported
            }
            for row in rows {
                let item = Self.song(row, site: account.site)
                guard !item.key.isEmpty, !item.title.isEmpty, seen.insert(item.id).inserted else { throw MusicAccountError.incomplete }
                result.append(item)
            }
            if !more { return result }
            guard !rows.isEmpty else { throw MusicAccountError.incomplete }
        }
        throw MusicAccountError.incomplete
    }

    @MainActor @discardableResult
    func synchronize(_ playlist: MusicRemotePlaylist, store: MusicLibraryStore) async throws -> UUID {
        let origin = MusicPlaylistOrigin(site: account.site, accountID: account.userID, playlistID: playlist.item.key)
        let previous = store.playlists.first { $0.remote == origin }
        let items = try await songs(playlist)
        try Task.checkCancellation()
        return try store.syncPlaylist(origin, name: playlist.item.title, songs: items, expected: previous)
    }

    private func neteaseSongs(_ id: String) async throws -> [CatalogItem] {
        let data = try await netease("v6/playlist/detail", ["id": id, "n": "100000", "s": "8"])
        let ids = try data.list("playlist.trackIds").map { $0.text("id") }
        guard Int(data.text("playlist.trackCount")) == ids.count, ids.allSatisfy({ (Int64($0) ?? 0) > 0 }),
              Set(ids).count == ids.count else { throw MusicAccountError.incomplete }
        var result: [CatalogItem] = []
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = Array(ids.dropFirst(start).prefix(200))
            let details = try await netease("v3/song/detail", ["c": "[" + batch.map { "{\"id\":\($0)}" }.joined(separator: ",") + "]"])
            var items: [String: CatalogItem] = [:]
            for row in try details.list("songs") { let item = NativeCatalog.neteaseItem(row, .song); items[item.key] = item }
            for id in batch {
                guard let item = items[id], !item.title.isEmpty else { throw MusicAccountError.incomplete }
                result.append(item)
            }
        }
        return result
    }

    private func netease(_ path: String, _ params: [String: String] = [:]) async throws -> CatalogRow {
        let data = try await catalog.get("https://music.163.com/api/" + path, params,
            headers: ["User-Agent": "Mozilla/5.0", "Origin": "https://music.163.com"])
        guard data.text("code") == "200" else { throw MusicAccountError.expired }
        return data
    }

    private func qq(_ module: String, _ method: String, _ params: CatalogRow) async throws -> CatalogRow {
        let body: CatalogRow = ["comm": ["cv": 1602, "ct": 24, "uin": Int64(account.userID) ?? 0],
                               "req_0": ["module": module, "method": method, "param": params]]
        let data = try await catalog.get("https://u.y.qq.com/cgi-bin/musicu.fcg", ["format": "json", "platform": "wk_v15.json",
            "data": String(decoding: JSONSerialization.data(withJSONObject: body), as: UTF8.self)])
        guard data.text("req_0.code") == "0", let result = data.at("req_0.data") as? CatalogRow else { throw MusicAccountError.expired }
        return result
    }

    private func kuwo(_ params: [String: String]) async throws -> CatalogRow {
        let data = try await catalog.get("https://nplserver.kuwo.cn/pl.svc",
            params.merging(["encode": "utf8", "keyset": "pl2012"]) { old, _ in old })
        guard data.text("result") == "ok" else { throw MusicAccountError.expired }
        return data
    }

    private func kugou(_ path: String, _ params: CatalogRow) async throws -> CatalogRow {
        let cookies = try MusicAccount.cookies(account.cookie)
        let token = cookies["t"] ?? cookies["token"] ?? "", time = String(Int(Date().timeIntervalSince1970))
        let body = try JSONSerialization.data(withJSONObject: params.merging(["userid": Int64(account.userID) ?? 0, "token": token]) { _, new in new }, options: [.sortedKeys, .withoutEscapingSlashes])
        var args = ["appid": "1005", "clientver": "20489", "clienttime": time, "dfid": cookies["dfid"] ?? "-",
                    "mid": account.deviceID, "uuid": "-", "token": token, "userid": account.userID]
        args["signature"] = Self.kugouSignature(args, body: body)
        var url = URLComponents(string: "https://gateway.kugou.com" + path)!
        url.queryItems = args.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let data = try await catalog.post(url.url!.absoluteString, body: body, headers: [
            "User-Agent": "Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi", "dfid": args["dfid"]!,
            "clienttime": time, "mid": account.deviceID, "kg-rc": "1", "kg-thash": "5d816a0", "kg-rec": "1",
            "kg-rf": "B9EDA08A64250DEFFBCADDEE00F8F25F", "x-router": "cloudlist.service.kugou.com"
        ])
        guard data.text("error_code") == "0" else { throw MusicAccountError.expired }
        return data
    }

    static func kugouSignature(_ params: [String: String], body: Data) -> String {
        let salt = "OIlwieks28dk2k092lksi2UIkp"
        return miguMD5(salt + params.keys.sorted().map { "\($0)=\(params[$0]!)" }.joined() + String(decoding: body, as: UTF8.self) + salt)
    }

    private func remote(_ row: CatalogRow, id: String, name: String, count: String) throws -> MusicRemotePlaylist {
        guard (Int64(id) ?? 0) > 0, !name.isEmpty else { throw MusicAccountError.incomplete }
        return MusicRemotePlaylist(item: CatalogItem(site: account.site, kind: .playlist, key: id, title: name), count: Int(count))
    }
    private func qqPlaylist(_ row: CatalogRow) throws -> MusicRemotePlaylist {
        try remote(row, id: row.text("tid", "dissid", "id", "dirid"), name: row.text("title", "dissname", "name", "dirName"),
                   count: row.text("songcnt", "songnum", "songNum", "song_num", "songcount"))
    }
    private static func qqList(_ data: CatalogRow) throws -> [CatalogRow] {
        try array(data, paths: ["v_playlist", "v_list", "vecDiss", "disslist", "list"])
    }
    private static func array(_ data: CatalogRow, paths: [String]) throws -> [CatalogRow] {
        for path in paths { if let rows = data.at(path) as? [CatalogRow] { return rows } }
        throw MusicAccountError.incomplete
    }
    static func more(_ data: CatalogRow, path: String, consumed: Int, received: Int, size: Int) throws -> Bool {
        if let total = Int(data.text(path)) {
            guard total >= 0, consumed + received <= total, received > 0 || consumed == total else { throw MusicAccountError.incomplete }
            return consumed + received < total
        }
        return received >= size
    }
    private func collect(_ fetch: (Int) async throws -> ([MusicRemotePlaylist], Bool)) async throws -> [MusicRemotePlaylist] {
        var all: [MusicRemotePlaylist] = [], seen = Set<String>()
        for page in 1...1000 {
            try Task.checkCancellation()
            let (items, more) = try await fetch(page)
            let added = items.filter { seen.insert($0.id).inserted }
            all += added
            if !more { return all }
            guard !added.isEmpty else { throw MusicAccountError.incomplete }
        }
        throw MusicAccountError.incomplete
    }

    static func song(_ row: CatalogRow, site: MusicSite) -> CatalogItem {
        switch site {
        case .tx: return NativeCatalog.qqItem(row, .song)
        case .kw: return NativeCatalog.kuwoItem(row, .song)
        case .kg:
            var row = row
            let filename = row.text("name")
            row["filename"] = filename.hasSuffix(".mp3") ? String(filename.dropLast(4)) : filename
            row["singername"] = row.names("singerinfo")
            row["AudioID"] = row.text("audio_id", "album_audio_id", "hash")
            row["album_name"] = row.text("albuminfo.name")
            row["imgurl"] = row.text("cover")
            row["duration"] = (Int(row.text("timelen")) ?? 0) / 1000
            return NativeCatalog.kugouItem(row, .song)
        default: return NativeCatalog.neteaseItem(row, .song)
        }
    }
}
