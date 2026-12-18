#if canImport(UIKit)
import SwiftUI

struct MusicDownloadManagementView: View {
    @ObservedObject var downloads: MusicDownloadManager
    @AccessibilityFocusState private var focus: String?

    var body: some View {
        List {
            if downloads.jobs.isEmpty { Text("暂无下载任务").foregroundStyle(Color.musicDetail).accessibilityFocused($focus, equals: "empty") }
            ForEach(downloads.jobs) { job in
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.item.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Text([job.item.subtitle, "目标音质：\(MusicQuality.displayName(job.quality))", job.state.title]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(Color.musicDetail)
                    }.accessibilityElement(children: .combine)
                        .accessibilityFocused($focus, equals: job.id.uuidString)
                    if job.state == .downloading {
                        ProgressView(value: job.fraction)
                            .accessibilityLabel("\(job.item.title)下载进度")
                        if job.received > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: job.received, countStyle: .file))
                                .font(.caption).foregroundStyle(Color.musicDetail)
                        }
                    }
                    if let error = job.error { Text(error).font(.subheadline).foregroundStyle(Color.musicDetail) }
                    AdaptiveActionStack {
                        switch job.state {
                        case .queued, .downloading:
                            Button("暂停") { downloads.pause(job.id) }
                                .accessibilityLabel("暂停下载\(job.item.title)")
                            cancel(job)
                        case .paused:
                            Button("继续") { downloads.retry(job.id) }
                                .accessibilityLabel("继续下载\(job.item.title)")
                            cancel(job)
                        case .failed, .cancelled:
                            Button("重试") { downloads.retry(job.id) }
                                .accessibilityLabel("重试下载\(job.item.title)")
                        case .completed: EmptyView()
                        }
                    }.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .contain)
                .onChange(of: job.state) { state in
                    if state == .failed || state == .completed {
                        SystemAccessibilityAnnouncer().announce("\(job.item.title)，\(state.title)")
                    }
                }
            }
        }
        .musicForm()
        .navigationTitle("下载管理")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("清除记录") {
                    downloads.clearFinished()
                    focus = downloads.jobs.first?.id.uuidString ?? "empty"
                }
                    .disabled(!downloads.jobs.contains { !$0.state.unfinished })
                    .accessibilityLabel("清除记录，已结束的下载")
            }
        }
    }

    private func cancel(_ job: MusicDownloadJob) -> some View {
        Button("取消") { downloads.cancel(job.id) }
            .accessibilityLabel("取消下载\(job.item.title)")
    }
}
#endif
