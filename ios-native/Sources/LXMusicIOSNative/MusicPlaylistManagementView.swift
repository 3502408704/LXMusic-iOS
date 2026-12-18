#if canImport(UIKit)
import SwiftUI

@available(iOS 15, *)
@MainActor
struct MusicPlaylistManagementView: View {
    @EnvironmentObject private var session: MusicSession
    @ObservedObject var store: MusicLibraryStore
    @Environment(\.sizeCategory) private var size
    @State private var tab = "local"
    @AccessibilityFocusState private var focused: String?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if size.isAccessibilityCategory { tabPicker.pickerStyle(.menu) }
                else { tabPicker.pickerStyle(.segmented) }
            }.padding(.horizontal).padding(.vertical, 8)
            ZStack {
                List {
                    if store.playlists.isEmpty {
                        Text("还没有本地歌单").foregroundStyle(.secondary)
                            .accessibilityFocused($focused, equals: "empty")
                    }
                    ForEach(Array(store.playlists.enumerated()), id: \.element.id) { index, playlist in
                        MusicLocalPlaylistRow(store: store, downloads: session.albums.downloads, playlist: playlist,
                                              rowFocus: $focused) {
                            focused = store.playlists.contains { $0.id == playlist.id } ? playlist.id.uuidString
                                : MusicNavigation.afterRemoval(at: index, in: store.playlists)?.id.uuidString ?? "empty"
                        }
                    }
                    MusicCreatePlaylistButton(store: store, item: nil) { name in
                        SystemAccessibilityAnnouncer().announce("已创建歌单：\(name)")
                    }
                }.musicForm()
                    .opacity(tab == "local" ? 1 : 0)
                    .allowsHitTesting(tab == "local")
                    .accessibilityHidden(tab != "local")
                List { MusicOnlinePlaylistSections(store: store) }.musicForm()
                    .opacity(tab == "online" ? 1 : 0)
                    .allowsHitTesting(tab == "online")
                    .accessibilityHidden(tab != "online")
            }
        }
        .navigationTitle("歌单")
        .miniPlayerInset()
    }

    private var tabPicker: some View {
        Picker("歌单类别", selection: $tab) {
            Text("本地").tag("local")
            Text("在线").tag("online")
        }
    }
}

@MainActor
struct MusicLocalPlaylistRow: View {
    @EnvironmentObject private var session: MusicSession
    @ObservedObject var store: MusicLibraryStore
    @ObservedObject var downloads: MusicDownloadManager
    let playlist: MusicLibraryPlaylist
    var rowFocus: AccessibilityFocusState<String?>.Binding
    var didRemove: () -> Void
    @State private var deleting = false
    @State private var removing = false
    @State private var error: String?
    private var busy: Bool { downloads.isBusy(itemIDs: Set(playlist.songs.map(\.id))) }
    private var added: Int { playlist.songs.filter { store.contains($0) }.count }
    private var addTitle: String { playlist.inLibrary == true ? "继续添加到资料库" : "添加到资料库" }

    var body: some View {
        NavigationLink(destination: MusicLocalPlaylistDetailView(
            store: store, playlistID: playlist.id, playlistName: playlist.name, play: session.play(_:in:))) {
            label
        }
        .accessibilityLabel(playlist.name)
        .accessibilityValue(summary)
        .accessibilityFocused(rowFocus, equals: playlist.id.uuidString)
        .musicAction(addTitle, when: !busy) { add() }
        .musicAction("从资料库移除", when: playlist.inLibrary == true && !busy) { removing = true }
        .accessibilityAction(named: "删除歌单") { deleting = true }
        .contextMenu {
            Button(addTitle) { add() }.disabled(busy)
            if playlist.inLibrary == true {
                Button("从资料库移除", role: .destructive) { removing = true }.disabled(busy)
            }
            Button("删除歌单", role: .destructive) { deleting = true }
        }
        .confirmationDialog("删除歌单《\(playlist.name)》？", isPresented: $deleting, titleVisibility: .visible) {
            Button("删除歌单", role: .destructive) {
                do {
                    try store.deletePlaylist(playlist.id)
                    didRemove()
                    SystemAccessibilityAnnouncer().announce("已删除歌单：\(playlist.name)")
                } catch { self.error = error.localizedDescription }
            }
            Button("取消", role: .cancel) { restoreFocus() }
        } message: { Text("不会删除音频文件。") }
        .confirmationDialog("从资料库移除《\(playlist.name)》？", isPresented: $removing, titleVisibility: .visible) {
            Button("从资料库移除", role: .destructive) {
                do {
                    guard !busy else { throw MusicScriptError("歌曲正在添加，请完成或取消下载后再移除。") }
                    try store.removePlaylistFromLibrary(playlist.id)
                    didRemove()
                    SystemAccessibilityAnnouncer().announce("已从资料库移除歌单：\(playlist.name)")
                } catch { self.error = error.localizedDescription }
            }
            Button("取消", role: .cancel) { restoreFocus() }
        } message: {
            Text("保留歌单，移除其中歌曲的本机音频、封面和歌词。其他歌单或专辑中共用的音频也会移除；本地导入歌曲需重新导入。")
        }
        .musicPlaylistError($error)
    }

    private var summary: String {
        playlist.inLibrary == true ? "\(playlist.songs.count) 首，已添加 \(added) 首\(busy ? "，正在添加" : "")" : "\(playlist.songs.count) 首"
    }

    private var label: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note.list").font(.title3).foregroundStyle(Color.musicAccent)
                .frame(width: 48, height: 48).background(Color.musicAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(summary).font(.subheadline).foregroundStyle(Color.musicDetail)
            }
        }.frame(minHeight: 44)
    }

    private func add() {
        guard !busy else { return }
        do { try session.addPlaylistToLibrary(playlist.id) }
        catch { self.error = error.localizedDescription }
    }
    private func restoreFocus() { rowFocus.wrappedValue = playlist.id.uuidString }
}

/// 歌单管理与资料库共用曲目页，播放和歌曲操作使用同一数据源。
@available(iOS 15, *)
@MainActor
struct MusicLocalPlaylistDetailView: View {
    @ObservedObject var store: MusicLibraryStore
    @EnvironmentObject private var session: MusicSession
    let playlistID: UUID
    let playlistName: String
    let play: (CatalogItem, [CatalogItem]) -> Void
    @Environment(\.sizeCategory) private var size
    @Environment(\.scenePhase) private var scenePhase
    @State private var removing: CatalogItem?
    @State private var confirmDialog = false
    @State private var error: String?
    @AccessibilityFocusState private var focusedSong: String?
    @State private var returnFocus: String?
    @State private var availableFiles: Set<String>?
    @State private var checkedAudioFiles: [String: URL]?
    @State private var scanRevision = 0
    private struct FileScanRequest: Hashable {
        let audioFiles: [String: URL]
        let revision: Int
    }

    private var songs: [CatalogItem] {
        store.playlists.first { $0.id == playlistID }?.songs ?? []
    }

    var body: some View {
        let files = store.fileLocations
        let audioFiles = files.mapValues(\.audio)
        let availability = checkedAudioFiles == audioFiles ? availableFiles : nil
        let playable = songs.filter { !isMissing($0, availability: availability) }
        List {
            Button { session.playInOrder(playable) } label: {
                Label("顺序播放", systemImage: "play.fill").font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .disabled(playable.isEmpty)
            .accessibilityLabel("顺序播放歌单《\(playlistName)》")
            .accessibilityHint("从第一首开始，按歌单顺序播放")
            if songs.isEmpty { Text("暂无歌曲").foregroundStyle(Color.musicDetail).accessibilityFocused($focusedSong, equals: "playlist-empty") }
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, item in songRow(item, index: index, files: files[item.id], availability: availability, playable: playable) }
        }
        .task(id: FileScanRequest(audioFiles: audioFiles, revision: scanRevision)) {
            let scan = Task.detached(priority: .utility) { MusicLibraryFileLocations.availableAudio(in: files) }
            let available = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            guard !Task.isCancelled else { return }
            availableFiles = available
            checkedAudioFiles = audioFiles
        }
        .onChange(of: scenePhase) { if $0 == .active { scanRevision += 1 } }
        .navigationTitle(playlistName)
        .confirmationDialog("从歌单移除《\(removing?.title ?? "")》？",
                            isPresented: $confirmDialog, titleVisibility: .visible) {
            Button("移除歌曲", role: .destructive) { performRemoval() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只从歌单移除，不删除音频文件。")
        }
        .onChange(of: confirmDialog) { presented in
            if !presented { focusedSong = returnFocus }
        }
        .musicPlaylistError($error)
        .miniPlayerInset()
    }

    private func isMissing(_ item: CatalogItem, availability: Set<String>?) -> Bool {
        item.key.hasPrefix("local:") && availability.map { !$0.contains(item.id) } == true
    }

    private func songRow(_ item: CatalogItem, index: Int, files: MusicLibraryFileLocations?, availability: Set<String>?, playable: [CatalogItem]) -> some View {
        let missing = isMissing(item, availability: availability)
        let detail = [item.subtitle, item.key.hasPrefix("local:") ? "本地文件" : item.site.title, missing ? "文件不可用" : ""]
            .filter { !$0.isEmpty }.joined(separator: "，")
        let label = HStack(spacing: 12) {
            if !size.isAccessibilityCategory { MusicArtwork(item: item, cachedFile: files?.artwork, size: 48) }
            VStack(alignment: .leading, spacing: 4) {
                MusicSongTitle(item: item)
                Text(detail).font(.subheadline).foregroundStyle(Color.musicDetail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        return Group {
            if missing { label.accessibilityElement(children: .combine) }
            else {
                Button { play(item, playable) } label: { label }
                    .buttonStyle(MusicPress()).accessibilityHint("播放歌曲")
                    .accessibilityLabel(item.title).accessibilityValue(detail)
            }
        }
        .musicSongActions(item, library: store, rowFocus: $focusedSong,
                          removeFromPlaylist: { requestRemoval(item) }, didRemove: {
            focusedSong = MusicNavigation.afterRemoval(at: index, in: songs)?.id ?? "playlist-empty"
        })
        .accessibilityAction(named: "从歌单移除") { requestRemoval(item) }
    }

    private func requestRemoval(_ item: CatalogItem) {
        returnFocus = item.id
        removing = item
        confirmDialog = true
    }

    private func performRemoval() {
        do {
            if let item = removing {
                let index = songs.firstIndex(where: { $0.id == item.id }) ?? 0
                try store.remove(item, from: playlistID)
                let remaining = songs
                returnFocus = MusicNavigation.afterRemoval(at: index, in: remaining)?.id ?? "playlist-empty"
                focusedSong = returnFocus
                SystemAccessibilityAnnouncer().announce("已从歌单移除：\(item.title)")
            }
        } catch { self.error = error.localizedDescription }
    }
}

/// 本模块歌单页共用的错误弹窗（文案经弹窗展示，VoiceOver 另行播报正文）。
@available(iOS 15, *)
extension View {
    func musicPlaylistError(_ message: Binding<String?>) -> some View {
        alert("操作失败", isPresented: Binding(get: { message.wrappedValue != nil }, set: {
            if !$0 { message.wrappedValue = nil }
        })) { Button("好", role: .cancel) {} } message: { Text(message.wrappedValue ?? "") }
        .onChange(of: message.wrappedValue) { failure in
            guard let failure else { return }
            SystemAccessibilityAnnouncer().announce("操作失败：\(failure)")
        }
    }
}
#endif
