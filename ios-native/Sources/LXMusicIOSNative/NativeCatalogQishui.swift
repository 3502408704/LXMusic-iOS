import Foundation

actor QishuiCursors {
    private struct Page: Equatable {
        let next: String
        let ids: [String]
        let total: Int?
        var searchID = ""
        var excludedIDs: [String] = []
    }
    private var pages: [String: [Int: Page]] = [:]
    private var recommendations: [Int: Data] = [:]
    func recommendation(pageSize: Int) throws -> Data {
        guard let data = recommendations[pageSize] else { throw NativeCatalogError.unavailable }
        return data
    }
    func saveRecommendation(_ data: Data, pageSize: Int) { recommendations[pageSize] = data }
    func cursor(_ key: String, page: Int) throws -> String {
        if page == 1 { return "0" }
        guard let previous = pages[key]?[page - 1] else { throw NativeCatalogError.unavailable }
        return previous.next
    }

    func searchID(_ key: String, page: Int) throws -> String {
        if page == 1 { return UUID().uuidString }
        guard let previous = pages[key]?[page - 1], !previous.searchID.isEmpty else { throw NativeCatalogError.unavailable }
        return previous.searchID
    }

    func record(key: String, page: Int, cursor: String, next: String, ids: [String],
                total: Int?, more: Bool?, playlist: Bool, searchID: String = "", excludedIDs: [String] = []) throws -> Int? {
        try Task.checkCancellation()
        let previous = pages[key]?[page - 1]
        guard page == 1 || previous?.next == cursor else { throw NativeCatalogError.unavailable }
        guard page == 1 || searchID.isEmpty || previous?.searchID == searchID else { throw NativeCatalogError.unavailable }
        let expected = total ?? previous?.total
        if let total, let previousTotal = previous?.total, total != previousTotal { throw NativeCatalogError.malformed }
        var excluded = Set(excludedIDs), unique = Set(ids)
        for (index, entry) in pages[key] ?? [:] where index < page {
            excluded.formUnion(entry.excludedIDs)
            unique.formUnion(entry.ids)
        }
        if playlist, let expected, unique.count + excluded.count > expected { throw NativeCatalogError.malformed }
        if more == true {
            let entry = Page(next: next, ids: ids, total: expected, searchID: searchID, excludedIDs: excludedIDs)
            guard !next.isEmpty, next != "0", next != cursor,
                  pages[key]?.contains(where: { $0.key < page && $0.value.next == next }) != true else {
                throw NativeCatalogError.malformed
            }
            if pages.count >= 40, pages[key] == nil, let old = pages.keys.first { pages[old] = nil }
            if let current = pages[key]?[page], current != entry { pages[key] = pages[key]?.filter { $0.key < page } }
            pages[key, default: [:]][page] = entry
        } else {
            pages[key] = pages[key]?.filter { $0.key < page }
            if playlist {
                // count_tracks 包含可见视频；末页可省略 has_more，按全部资源核对后只展示歌曲。
                if let expected {
                    guard unique.count + excluded.count == expected else { throw NativeCatalogError.malformed }
                } else if more == nil { throw NativeCatalogError.malformed }
            }
        }
        return expected.map { $0 - excluded.count }
    }
}

extension NativeCatalog {
    // Endpoint contracts checked against lx-music-accessible@1327687 and live Luna responses.
    static let qishuiBoards = [
        ("7036274230471712007", "热歌榜"), ("7060812597884869927", "新歌榜"),
        ("7061475546400005410", "欧美榜"), ("7415959718721494311", "音乐人歌曲榜")
    ]

    func qishui(_ operation: CatalogOperation, query: CatalogQuery) async throws -> CatalogRowsPage {
        switch operation {
        case let .search(kind, text):
            return try await qishuiSearch(text, kind: kind, query: query)
        case .collections(.board):
            return .slice(Self.qishuiBoards.map { ["id": $0.0, "title": $0.1] }, query: query)
        case .collections(.playlist):
            if !query.category.isEmpty {
                let aliases = ["快乐时光": "快乐", "躺平": "慵懒", "Chill 放松": "放松"]
                let keyword = aliases[query.category] ?? query.category
                return try await qishuiSearch(keyword, kind: .playlist, query: query)
            }
            // shortcut: discover/mix is a recommendation snapshot; add continuation only when the API supplies a cursor.
            let data: CatalogRow
            if query.page == 1 {
                data = try await qishuiPost("/luna/discover/mix", ["count": 50])
                await qishuiCursors.saveRecommendation(try JSONSerialization.data(withJSONObject: data), pageSize: query.pageSize)
            } else {
                let bytes = try await qishuiCursors.recommendation(pageSize: query.pageSize)
                guard let snapshot = try JSONSerialization.jsonObject(with: bytes) as? CatalogRow else { throw NativeCatalogError.malformed }
                data = snapshot
            }
            let rows = try data.list("inner_block").flatMap { block in
                (block["resources"] as? [CatalogRow] ?? []).compactMap { $0.at("entity.playlist") as? CatalogRow }
            }
            guard !rows.isEmpty else { throw NativeCatalogError.unavailable }
            return .slice(rows, query: query)
        case let .tracks(item):
            guard Self.qishuiID(item.key) else { throw NativeCatalogError.malformed }
            switch item.kind {
            case .board:
                let data = try await qishuiGet("/luna/pc/charts/" + item.key,
                    ["aid": "386088", "device_platform": "PC", "version_code": "2.8.8"])
                let rows = try data.list("chart.track_ranks").map { row -> CatalogRow in
                    guard let track = row["track"] as? CatalogRow else { throw NativeCatalogError.malformed }
                    return track
                }
                guard Int(data.text("chart.count_tracks")) == rows.count else { throw NativeCatalogError.malformed }
                return .slice(rows, query: query)
            case .album:
                let data = try await qishuiGet("/luna/pc/albums/" + item.key, ["aid": "386088", "ignore_tracks": "false"])
                let rows = try data.list("tracks")
                guard Int(data.text("album_info.count_tracks")) == rows.count else { throw NativeCatalogError.malformed }
                return .slice(rows, query: query)
            case .playlist, .artist:
                let key = "\(item.id):\(query.pageSize)"
                let cursor = try await qishuiCursors.cursor(key, page: query.page)
                var data: CatalogRow, rows: [CatalogRow]
                var total: Int?
                var excludedIDs: [String] = []
                if item.kind == .artist {
                    data = try await qishuiGet("/luna/pc/artists/" + item.key + "/tracks",
                        ["aid": "386088", "cursor": cursor, "count": String(query.pageSize)])
                    rows = try data.list("tracks")
                } else {
                    var body: CatalogRow = [
                        "playlist_id": item.key, "count": query.pageSize, "cursor": cursor
                    ]
                    if let value = item.fields["playlistType"] {
                        guard let type = Int(value), type >= 0 else { throw NativeCatalogError.malformed }
                        body["playlist_type"] = type
                    }
                    var visited = Set([cursor])
                    repeat {
                        data = try await qishuiPost("/luna/playlist/detail", body)
                        if data.at("playlist.id") != nil, data.text("playlist.id") != item.key { throw NativeCatalogError.malformed }
                        if data.at("playlist.count_tracks") != nil {
                            guard let count = Int(data.text("playlist.count_tracks")), count >= 0,
                                  total == nil || total == count else { throw NativeCatalogError.malformed }
                            total = count
                        }
                        let resources: [CatalogRow]
                        if data.at("media_resources") == nil || data.at("media_resources") is NSNull,
                           data["has_more"] as? Bool != true, total != nil {
                            // 空末页仍交给累计资源数校验，不能仅凭空数组判定整张歌单已读取。
                            resources = []
                        } else { resources = try data.list("media_resources") }
                        let excludedCount = Set(excludedIDs).count
                        rows = try resources.compactMap { row in
                            let type = row.text("type")
                            guard type == "track" || type == "video",
                                  let entity = row.at(type == "track" ? "entity.track_wrapper.track" : "entity.video") as? CatalogRow else {
                                throw NativeCatalogError.malformed
                            }
                            let id = entity.text(type == "track" ? "id" : "video_id")
                            guard Self.qishuiID(id),
                                  ["id", "resource_id"].allSatisfy({ row.at($0) == nil || row.text($0) == id }) else {
                                throw NativeCatalogError.malformed
                            }
                            if type == "video" { excludedIDs.append(id); return nil }
                            return entity
                        }
                        // 全视频页仍占服务端游标；读到歌曲或末页再交给浏览与克隆共用的分页器。
                        if !rows.isEmpty || data["has_more"] as? Bool != true { break }
                        let next = data.text("next_cursor")
                        guard !next.isEmpty, next != "0", visited.insert(next).inserted,
                              Set(excludedIDs).count > excludedCount,
                              total.map({ Set(excludedIDs).count <= $0 }) ?? true else { throw NativeCatalogError.malformed }
                        body["cursor"] = next
                    } while true
                }
                let more = data["has_more"] as? Bool
                guard data["has_more"] == nil || more != nil, more != true || !rows.isEmpty,
                      rows.allSatisfy({ Self.qishuiID($0.text("id")) && !$0.text("name", "title").isEmpty }) else {
                    throw NativeCatalogError.malformed
                }
                let expected = try await qishuiCursors.record(key: key, page: query.page, cursor: cursor,
                    next: data.text("next_cursor"), ids: rows.map { $0.text("id") }, total: total,
                    more: more, playlist: item.kind == .playlist, excludedIDs: excludedIDs)
                return CatalogRowsPage(rows, query: query, total: expected, hasMore: more ?? false)
            default: throw NativeCatalogError.unsupported
            }
        default: throw NativeCatalogError.unsupported
        }
    }

    func qishuiCategories() async throws -> [CatalogCategory] {
        let data = try await qishuiPost("/luna/feed/mode", [:])
        var seen = Set<String>()
        let categories = try data.list("feed_mode_block").flatMap { block in
            try block.list("feed_mode").compactMap { mode -> CatalogCategory? in
                let name = mode.text("text")
                guard mode.text("type") == "scene_mode", !name.isEmpty, seen.insert(name).inserted else { return nil }
                // shortcut: 听歌模式不是歌单分类，使用主题检索，待有可用歌单分类接口再替换。
                return CatalogCategory(id: name, name: name, group: block.text("title"))
            }
        }
        guard !categories.isEmpty else { throw NativeCatalogError.unavailable }
        return categories
    }

    private func qishuiSearch(_ text: String, kind: CatalogKind, query: CatalogQuery) async throws -> CatalogRowsPage {
        if kind != .song { return try await qishuiWebSearch(text, kind: kind, query: query) }
        let type = kind == .song ? "track" : kind.rawValue
        let response = try await qishuiGet("/luna/pc/sug", ["aid": "386088", "q": text,
            "sug_scene": "main", "sug_search_id": UUID().uuidString])
        var seen = Set<String>()
        var rows = try response.list("sugs").compactMap { suggestion -> CatalogRow? in
            guard suggestion.text("content_type") == type,
                  var entity = suggestion.at("entity." + type) as? CatalogRow else { return nil }
            let id = entity.text("id")
            guard Self.qishuiID(id), seen.insert(id).inserted else { return nil }
            if entity.text("name", "title").isEmpty { entity["name"] = suggestion.text("suggestion") }
            return entity
        }
        if kind == .song, !rows.isEmpty {
            // 联想只给 ID，批量补齐歌名、歌手和时长，仍按联想顺序展示。
            let ids = rows.map { $0.text("id") }
            let details = try await qishuiPost("/luna/media", ["scene": "search",
                "media": ids.map { ["type": "track", "id": $0] }])
            var tracks: [String: CatalogRow] = [:]
            for entry in try details.list("media") {
                if let track = entry.at("entity.track_wrapper.track") as? CatalogRow {
                    tracks[track.text("id")] = track
                }
            }
            rows = ids.compactMap { tracks[$0] }
            guard !rows.isEmpty else { throw NativeCatalogError.unavailable }
        }
        return .slice(rows, query: query)
    }

    private func qishuiWebSearch(_ text: String, kind: CatalogKind, query: CatalogQuery) async throws -> CatalogRowsPage {
        let key = "search:\(kind.rawValue):\(text):\(query.pageSize):\(query.category)"
        let cursor = try await qishuiCursors.cursor(key, page: query.page)
        let searchID = try await qishuiCursors.searchID(key, page: query.page)
        let data = try await qishuiGet("/luna/pc/search/" + kind.rawValue, [
            "aid": "386088", "device_platform": "web", "channel": "pc_web",
            "q": text, "cursor": cursor, "count": String(query.pageSize), "search_id": searchID,
            "search_method": "input", "debug_params": "", "from_search_id": "", "search_scene": ""
        ])
        // App 参数会得到 empty_search；这不是搜索无结果，也不能降级成只有数条的联想。
        guard data.text("extra.empty_search") != "1" else { throw NativeCatalogError.unavailable }
        let groups = try data.list("result_groups").filter { $0.text("id") == kind.rawValue + "s" }
        guard groups.count == 1, let group = groups.first, let more = group["has_more"] as? Bool else {
            throw NativeCatalogError.malformed
        }
        var seen = Set<String>()
        let rows = try group.list("data").compactMap { result -> CatalogRow? in
            guard result.text("meta.item_type") == kind.rawValue,
                  let entity = result.at("entity." + kind.rawValue) as? CatalogRow,
                  Self.qishuiID(entity.text("id")), !entity.text("name", "title").isEmpty else {
                throw NativeCatalogError.malformed
            }
            return seen.insert(entity.text("id")).inserted ? entity : nil
        }
        guard !more || !rows.isEmpty else { throw NativeCatalogError.malformed }
        _ = try await qishuiCursors.record(key: key, page: query.page, cursor: cursor,
            next: group.text("next_cursor"), ids: rows.map { $0.text("id") }, total: nil,
            more: more, playlist: false, searchID: searchID)
        // 服务端可忽略 count；整批返回并跟随 next_cursor，不能按本地 pageSize 截断或跳页。
        return CatalogRowsPage(rows, query: query, hasMore: more)
    }

    func qishuiLyric(_ id: String) async throws -> String {
        guard Self.qishuiID(id) else { throw NativeCatalogError.malformed }
        let data = try await qishuiGet("/luna/h5/seo_track", ["device_platform": "web", "track_id": id])
        guard data.text("seo_track.track.id") == id else { throw NativeCatalogError.malformed }
        guard let lyric = data.at("lyric.content") as? String, !lyric.isEmpty else { throw BuiltinLyricsError.noLyrics }
        return lyric
    }

    private static func qishuiID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private func qishuiGet(_ path: String, _ params: [String: String]) async throws -> CatalogRow {
        let row = try await get("https://api.qishui.com" + path, params,
                                headers: ["User-Agent": "LunaPC/3.3.0(359450208)"])
        try Self.checkQishui(row)
        return row
    }

    private func qishuiPost(_ path: String, _ body: CatalogRow) async throws -> CatalogRow {
        let row = try await post("https://api.qishui.com" + path,
                                 body: JSONSerialization.data(withJSONObject: body),
                                 headers: ["User-Agent": "Luna/19.1.0 Android"])
        try Self.checkQishui(row)
        return row
    }

    private static func checkQishui(_ row: CatalogRow) throws {
        guard row["status_info"] is CatalogRow else { throw NativeCatalogError.malformed }
        for field in ["status_info.code", "status_info.status_code", "status_code"] where row.at(field) != nil {
            guard row.text(field) == "0" else { throw NativeCatalogError.unavailable }
        }
    }

    static func qishuiItem(_ row: CatalogRow, _ kind: CatalogKind) -> CatalogItem {
        let id = row.text("id")
        var fields: [String: String] = [:]
        if kind == .song {
            fields["songmid"] = id
            fields["albumId"] = row.text("album.id")
            fields["duration"] = Int64(row.text("duration")).map { String($0 / 1000) }
            // Preserve only metadata; playback remains the selected script's musicUrl request.
        } else if kind == .playlist {
            fields["playlistType"] = Int(row.text("type")).map(String.init)
        }
        return CatalogItem(site: .qs, kind: kind, key: id, title: row.text("name", "title"),
                           subtitle: kind == .playlist ? row.text("owner.nickname") : row.names("artists"), album: row.text("album.name"),
                           artwork: qishuiArtwork((row.at(kind == .song ? "album.url_cover" : kind == .artist ? "url_avatar" : "url_cover") as? CatalogRow) ?? [:]),
                           fields: fields)
    }

    static func qishuiArtwork(_ row: CatalogRow) -> URL? {
        guard let base = (row["urls"] as? [String])?.first else { return nil }
        let uri = row.text("uri"), prefix = row.text("template_prefix")
        guard !uri.isEmpty, !prefix.isEmpty else { return catalogArtwork(base) }
        return catalogArtwork(base + uri + "~" + prefix + "-image:480:480.image")
    }
}
