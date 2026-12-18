import Foundation
import XCTest
@testable import LXMusicIOSNative

final class CatalogPagingLiveTests: XCTestCase, @unchecked Sendable {
    func testKuwoPages() async throws { try await probe(.kw) }
    func testKugouPages() async throws { try await probe(.kg) }
    func testQQPages() async throws { try await probe(.tx) }
    func testNetEasePages() async throws { try await probe(.wy) }
    func testMiguPages() async throws { try await probe(.mg) }

    func testPlaylistKeywordSearchAndTracks() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LX_CATALOG_PAGING_LIVE"] == "1", "Opt-in live pagination probe")
        let catalog = NativeCatalog()
        for site in [MusicSite.kw, .kg, .tx, .wy, .mg] {
            do {
                let first = try await catalog.searchPage("周杰伦", site: site, kind: .playlist, query: .init(pageSize: 5))
                let playlist = try XCTUnwrap(first.items.first, site.title)
                XCTAssertTrue(first.hasMore, site.title)
                try await verifyNext(first, label: "\(site.rawValue) playlist search") {
                    try await catalog.searchPage("周杰伦", site: site, kind: .playlist, query: .init(page: 2, pageSize: 5))
                }
                let tracks = try await catalog.tracksPage(playlist, query: .init(pageSize: 5))
                XCTAssertFalse(tracks.items.isEmpty, site.title)
                XCTAssertTrue(tracks.items.allSatisfy { $0.site == site && $0.kind == .song })
            } catch { XCTFail("\(site.title) 歌单搜索或详情：\(error)") }
        }
    }

    private func verifyNext(_ first: CatalogPage, label: String, load: () async throws -> CatalogPage) async throws {
        print("PAGING \(label): first=\(first.items.count) total=\(String(describing: first.total)) more=\(first.hasMore)")
        guard first.hasMore else { return }
        let next = try await load()
        let old = Set(first.items.map(\.id))
        let fresh = next.items.filter { !old.contains($0.id) }
        print("PAGING \(label): second=\(next.items.count) fresh=\(fresh.count)")
        XCTAssertFalse(fresh.isEmpty, "\(label) page 2 must advance")
    }

    private func probe(_ site: MusicSite) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LX_CATALOG_PAGING_LIVE"] == "1", "Opt-in live pagination probe")
        let catalog = NativeCatalog()
        do {
            let first = try await catalog.searchPage("周杰伦", site: site, kind: .song)
            print("RANKING \(site.rawValue): \(first.items.prefix(3).map { $0.title }.joined(separator: ", "))")
            try await verifyNext(first, label: "\(site.rawValue) search") {
                try await catalog.searchPage("周杰伦", site: site, kind: .song, query: .init(page: 2))
            }
        } catch { XCTFail("\(site.rawValue) search pages: \(error)") }
        for kind in [CatalogKind.board, .playlist] {
            do {
                let categories = try await catalog.categories(site, kind: kind)
                print("CATEGORIES \(site.rawValue) \(kind.rawValue): \(categories.count)")
                let first = try await catalog.collectionsPage(site, kind: kind)
                XCTAssertFalse(first.items.isEmpty)
                try await verifyNext(first, label: "\(site.rawValue) \(kind.rawValue)") {
                    try await catalog.collectionsPage(site, kind: kind, query: .init(page: 2))
                }
                if let category = categories.first {
                    let filtered = try await catalog.collectionsPage(site, kind: kind, query: .init(category: category.id))
                    XCTAssertTrue(filtered.items.allSatisfy { $0.site == site && $0.kind == kind })
                    print("FILTER \(site.rawValue) \(kind.rawValue) \(category.name): \(filtered.items.count)")
                }
                if let collection = first.items.first {
                    let songs = try await catalog.tracksPage(collection)
                    try await verifyNext(songs, label: "\(site.rawValue) \(kind.rawValue) tracks") {
                        try await catalog.tracksPage(collection, query: .init(page: 2))
                    }
                }
            } catch { XCTFail("\(site.rawValue) \(kind.rawValue) browse: \(error)") }
        }
    }
}
