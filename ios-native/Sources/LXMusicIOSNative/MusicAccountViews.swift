#if canImport(UIKit)
import SwiftUI
import WebKit

struct MusicAccountsView: View {
    @ObservedObject var store: MusicLibraryStore
    var body: some View {
        List { MusicOnlinePlaylistSections(store: store) }
            .musicForm().navigationTitle("在线歌单").miniPlayerInset()
    }
}

struct MusicOnlinePlaylistSections: View {
    @EnvironmentObject private var session: MusicSession
    @ObservedObject var store: MusicLibraryStore

    var body: some View {
        MusicPlaylistImportSections(catalog: session.catalog, store: store)
        Section("平台") {
            ForEach(MusicAccount.sites, id: \.self) { site in
                NavigationLink(destination: MusicAccountView(site: site, store: store)) {
                    Label(site.title, systemImage: "person.crop.circle").frame(minHeight: 44)
                }
            }
        }
    }
}

@MainActor private struct MusicAccountView: View {
    let site: MusicSite
    @ObservedObject var store: MusicLibraryStore
    @State private var account: MusicAccount?
    @State private var playlists: [MusicRemotePlaylist] = []
    @State private var message: String?
    @State private var work: Task<Void, Never>?
    @State private var login = false
    @State private var loginCompleted = false
    @State private var logout = false
    @State private var replacement: MusicRemotePlaylist?
    @State private var deletion: MusicLibraryPlaylist?
    @State private var loadedAccount = false
    @AccessibilityFocusState private var focused: String?

    var body: some View {
        List {
            Section {
                if account != nil {
                    Button("刷新歌单") { refresh() }.disabled(work != nil)
                        .accessibilityFocused($focused, equals: "refresh")
                    Button("重新登录") { login = true }.disabled(work != nil)
                        .accessibilityFocused($focused, equals: "relogin")
                    Button("退出登录", role: .destructive) { logout = true }.disabled(work != nil)
                } else {
                    Button("登录") { login = true }.accessibilityFocused($focused, equals: "login")
                }
                if work != nil {
                    ProgressView("正在同步")
                    Button("取消") { work?.cancel() }
                }
                if let message { Text(message).foregroundStyle(Color.musicDetail) }
            }
            Section("我的歌单") {
                if let account {
                    ForEach(playlists) { playlist in
                        playlistRow(playlist, account: account)
                    }
                }
            }
        }
        .musicForm()
        .navigationTitle(site.title)
        .miniPlayerInset()
        .onAppear {
            guard !loadedAccount else { return }
            loadedAccount = true
            do { account = try MusicAccountKeychain.read(site); refresh() }
            catch { announce(error.localizedDescription) }
        }
        .onDisappear { work?.cancel() }
        .sheet(isPresented: $login, onDismiss: {
            focused = loginCompleted ? "refresh" : (account == nil ? "login" : "relogin")
            if loginCompleted { announce("已登录"); loginCompleted = false; refresh() }
        }) {
            MusicAccountLoginView(site: site) { value in
                account = value; playlists = []; loginCompleted = true
            }
        }
        .confirmationDialog("退出\(site.title)？", isPresented: $logout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                do {
                    try MusicAccountKeychain.delete(site)
                    account = nil; playlists = []; announce("已退出登录"); focused = "login"
                } catch { announce(error.localizedDescription) }
            }
        }
        .confirmationDialog("更新本地歌单《\(replacement?.item.title ?? "")》？", isPresented: Binding(
            get: { replacement != nil }, set: { if !$0 { replacement = nil } }), titleVisibility: .visible) {
            if let playlist = replacement {
                Button("替换本地副本", role: .destructive) { replacement = nil; synchronize(playlist) }
                Button("取消", role: .cancel) { replacement = nil; focused = playlist.id }
            }
        } message: { Text("将用在线曲目替换本地歌单中的曲目，不会删除已下载的音频文件。") }
        .confirmationDialog("删除本地歌单《\(deletion?.name ?? "")》？", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }), titleVisibility: .visible) {
            if let playlist = deletion {
                Button("删除本地歌单", role: .destructive) {
                    do {
                        try store.deletePlaylist(playlist.id)
                        deletion = nil
                        focused = playlists.first { $0.item.key == playlist.remote?.playlistID }?.id
                        announce("已删除本地歌单：\(playlist.name)")
                    } catch { announce(error.localizedDescription) }
                }
                Button("取消", role: .cancel) {
                    deletion = nil
                    focused = playlists.first { $0.item.key == playlist.remote?.playlistID }?.id
                }
            }
        } message: { Text("不会删除平台上的歌单或音频文件。") }
    }

    private func playlistRow(_ playlist: MusicRemotePlaylist, account: MusicAccount) -> some View {
        let copy = localCopy(playlist)
        return NavigationLink(destination: MusicAccountPlaylistDetailView(account: account, playlist: playlist)) {
            HStack(spacing: 12) {
                Image(systemName: "music.note.list").foregroundStyle(Color.musicAccent)
                    .frame(width: 48, height: 48).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(playlist.item.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    if let count = playlist.count {
                        Text("\(count) 首").font(.subheadline).foregroundStyle(Color.musicDetail)
                    }
                }
            }.frame(minHeight: 44)
        }
        .accessibilityLabel(playlist.item.title)
        .accessibilityValue(playlist.count.map { "\($0) 首歌曲" } ?? "")
        .accessibilityFocused($focused, equals: playlist.id)
        .disabled(work != nil)
        .musicAction("克隆到本地", when: copy == nil && work == nil) { synchronize(playlist) }
        .musicAction("更新本地歌单", when: copy != nil && work == nil) { replacement = playlist }
        .musicAction("删除本地歌单", when: copy != nil && work == nil) { deletion = copy }
        .contextMenu {
            if copy == nil { Button("克隆到本地") { synchronize(playlist) }.disabled(work != nil) }
            else {
                Button("更新本地歌单") { replacement = playlist }.disabled(work != nil)
                Button("删除本地歌单", role: .destructive) { deletion = copy }.disabled(work != nil)
            }
        }
    }

    private func localCopy(_ playlist: MusicRemotePlaylist) -> MusicLibraryPlaylist? {
        guard let account else { return nil }
        let origin = MusicPlaylistOrigin(site: site, accountID: account.userID, playlistID: playlist.item.key)
        return store.playlists.first { $0.remote == origin }
    }
    private func refresh() {
        guard let account, work == nil else { return }
        work = Task {
            defer { work = nil }
            do {
                let result = try await MusicAccountPlaylists(account: account).playlists()
                try Task.checkCancellation()
                playlists = result; announce(result.isEmpty ? "暂无歌单" : "已载入 \(result.count) 个歌单")
            } catch is CancellationError { announce("已取消") }
            catch { announce(error.localizedDescription) }
        }
    }
    private func synchronize(_ playlist: MusicRemotePlaylist) {
        guard let account, work == nil else { return }
        let updating = localCopy(playlist) != nil
        work = Task {
            defer { work = nil }
            do {
                try await MusicAccountPlaylists(account: account).synchronize(playlist, store: store)
                announce("已\(updating ? "更新本地歌单" : "克隆到本地")《\(playlist.item.title)》")
            } catch is CancellationError { announce("已取消") }
            catch { announce(error.localizedDescription) }
        }
    }
    private func announce(_ value: String) {
        message = value; SystemAccessibilityAnnouncer().announce(value)
    }
}

@MainActor private struct MusicAccountPlaylistDetailView: View {
    @EnvironmentObject private var session: MusicSession
    let account: MusicAccount
    let playlist: MusicRemotePlaylist

    var body: some View {
        List {
            MusicLoadView(key: "\(account.userID):\(playlist.id)", load: {
                try await MusicAccountPlaylists(account: account).songs(playlist)
            }) { songs in
                Button { session.playInOrder(songs) } label: {
                    Label("顺序播放", systemImage: "play.fill").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .disabled(songs.isEmpty)
                .accessibilityLabel("顺序播放歌单《\(playlist.item.title)》")
                if songs.isEmpty { Text("暂无歌曲").foregroundStyle(Color.musicDetail) }
                ForEach(songs) { item in MusicResultRow(item: item, siblings: songs) }
            }
        }
        .musicForm().navigationTitle(playlist.item.title).miniPlayerInset()
    }
}

@MainActor private final class MusicLoginBrowser: NSObject, ObservableObject, WKUIDelegate, WKNavigationDelegate {
    let web: WKWebView
    init(site: MusicSite) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.uiDelegate = self; web.navigationDelegate = self
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        web.load(URLRequest(url: MusicAccount.loginURL(site)))
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, navigationAction.request.url?.scheme == "https" {
            webView.load(navigationAction.request)
        }
        return nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        ["https", "about"].contains(navigationAction.request.url?.scheme ?? "") ? .allow : .cancel
    }
    func credential(_ site: MusicSite) async throws -> MusicAccount {
        let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
        let host = MusicAccount.loginURL(site).host!
        let text = cookies.filter { cookie in
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            return (host == domain || host.hasSuffix("." + domain)) && (cookie.expiresDate.map { $0 > Date() } ?? true)
        }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        return try MusicAccount(site: site, cookie: text)
    }
    func clear() {
        web.stopLoading()
        web.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }
}

private struct MusicLoginWebView: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor private struct MusicAccountLoginView: View {
    let site: MusicSite
    let completed: (MusicAccount) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser: MusicLoginBrowser
    @State private var task: Task<Void, Never>?
    @State private var failure: String?
    init(site: MusicSite, completed: @escaping (MusicAccount) -> Void) {
        self.site = site; self.completed = completed
        _browser = StateObject(wrappedValue: MusicLoginBrowser(site: site))
    }
    var body: some View {
        NavigationView {
            VStack {
                if let failure { Text(failure).foregroundStyle(Color.musicDetail) }
                if task != nil { ProgressView("正在登录") }
                MusicLoginWebView(web: browser.web)
            }
            .navigationTitle("登录\(site.title)").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { task?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成登录") { finish() }.disabled(task != nil)
                }
            }
        }
        .navigationViewStyle(.stack)
        .onDisappear { task?.cancel(); browser.clear() }
    }
    private func finish() {
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            do {
                let credential = try await browser.credential(site)
                let account = try await MusicAccountPlaylists(account: credential).validated()
                try Task.checkCancellation()
                try MusicAccountKeychain.save(account)
                completed(account); dismiss()
            } catch is CancellationError { }
            catch { failure = error.localizedDescription; SystemAccessibilityAnnouncer().announce(error.localizedDescription) }
        }
    }
}
#endif
