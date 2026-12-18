#if canImport(UIKit)
import SwiftUI
import ImageIO

/// All remote artwork uses the same URL repair and missing-song lookup, including cached-file fallbacks.
struct MusicRemoteArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let artwork: URL?
    var item: CatalogItem? = nil
    @State private var resolvedURL: URL?
    @State private var loadedRequest: Request?

    private struct Request: Hashable {
        let artwork: URL?
        let item: CatalogItem?
    }

    var body: some View {
        let request = Request(artwork: artwork, item: item)
        ZStack {
            Color.clear
            if loadedRequest == request, let resolvedURL {
                AsyncImage(url: resolvedURL, transaction: Transaction(animation: reduced ? nil : .easeOut(duration: 0.18))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill().transition(.opacity)
                    } else {
                        Color.clear.task(id: phase.error != nil) {
                            guard phase.error != nil, let item else { return }
                            let fallback = await MusicArtworkResolver.shared.url(for: item, ignoringExisting: true)
                            guard !Task.isCancelled, let fallback, fallback != resolvedURL else { return }
                            self.resolvedURL = fallback
                        }
                    }
                }
            }
        }
        .task(id: request) {
            let url: URL?
            if let item { url = await MusicArtworkResolver.shared.url(for: item) }
            else { url = artwork.flatMap { catalogArtwork($0.absoluteString) } }
            guard !Task.isCancelled else { return }
            resolvedURL = url
            loadedRequest = request
        }
    }
}

/// Local artwork is read and downsampled off the main actor; the caller owns layout and semantics.
struct MusicCachedArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let localURL: URL
    let fallbackURL: URL?
    var fallbackItem: CatalogItem? = nil
    var maxPixelSize = 1024
    @State private var image: UIImage?
    @State private var loadedRequest: Request?

    private struct Request: Hashable {
        let url: URL
        let maxPixelSize: Int
    }

    var body: some View {
        let request = Request(url: localURL, maxPixelSize: max(1, min(maxPixelSize, 1024)))
        ZStack {
            Color.clear
            if loadedRequest == request {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    MusicRemoteArtwork(artwork: fallbackURL, item: fallbackItem)
                }
            }
        }
        .task(id: request) {
            let result = await MusicLocalArtworkCache.shared.load(request.url, maxPixelSize: request.maxPixelSize)
            guard !Task.isCancelled else { return }
            withAnimation(reduced ? nil : .easeOut(duration: 0.18)) {
                image = result?.image
                loadedRequest = request
            }
        }
    }
}

// The image is immutable after creation and is only displayed on the main actor.
final class MusicDecodedArtwork: @unchecked Sendable {
    let image: UIImage
    let cost: Int

    init(_ image: UIImage, cost: Int) {
        self.image = image
        self.cost = cost
    }

    static func decode(_ url: URL, maxPixelSize: Int) -> MusicDecodedArtwork? {
        decode(CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), maxPixelSize: maxPixelSize)
    }

    static func decode(_ data: Data, maxPixelSize: Int) -> MusicDecodedArtwork? {
        decode(CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), maxPixelSize: maxPixelSize)
    }

    private static func decode(_ source: CGImageSource?, maxPixelSize: Int) -> MusicDecodedArtwork? {
        guard let source,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, min(maxPixelSize, 1024)),
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return MusicDecodedArtwork(UIImage(cgImage: thumbnail), cost: thumbnail.bytesPerRow * thumbnail.height)
    }
}

actor MusicLocalArtworkCache {
    static let shared = MusicLocalArtworkCache()
    private let images = NSCache<NSString, MusicDecodedArtwork>()

    private init() {
        images.countLimit = 64
        images.totalCostLimit = 32 * 1024 * 1024
    }

    func load(_ url: URL, maxPixelSize: Int) async -> MusicDecodedArtwork? {
        let key = await Task.detached(priority: .utility) {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil as String? }
            return "\(url.absoluteString)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values.fileSize ?? 0)|\(maxPixelSize)"
        }.value
        guard let key else { return nil }
        if let cached = images.object(forKey: key as NSString) { return cached }
        let decoded = await Task.detached(priority: .utility) {
            MusicDecodedArtwork.decode(url, maxPixelSize: maxPixelSize)
        }.value
        if let decoded { images.setObject(decoded, forKey: key as NSString, cost: decoded.cost) }
        return decoded
    }
}

extension MusicDecodedArtwork {
    nonisolated func palette() async -> CoverPalette? {
        guard let cgImage = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 16, height: 16,
                bitsPerComponent: 8, bytesPerRow: 64, space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return CoverPalette(rgba: Array(buffer))
        }
    }
}

/// A single image supplies both the large cover and its two background tones.
struct MusicFeaturedArtwork<Content: View>: View {
    @EnvironmentObject private var session: MusicSession
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @AppStorage("music.showArtwork") private var showArtwork = true
    let artwork: URL?
    let cachedFile: URL?
    var song: CatalogItem? = nil
    @ViewBuilder let content: (UIImage?) -> Content
    @State private var loaded: Request?
    @State private var image: UIImage?
    @State private var palette: CoverPalette?

    private struct Request: Equatable {
        let id: String?
        let url: URL?
        let file: URL?
        let enabled: Bool
    }

    var body: some View {
        let request = Request(id: song?.id, url: artwork, file: cachedFile, enabled: showArtwork)
        content(loaded == request ? image : nil)
            .background {
                if CoverPalette.enabled(artwork: showArtwork, opaque: opaque, increasedContrast: contrast == .increased) {
                    let dark = scheme == .dark
                    let base = Color(uiColor: .systemBackground)
                    let active = loaded == request ? palette : nil
                    let top = active.map { Color(musicRGB: CoverPalette.surface($0.top, dark: dark)) } ?? base
                    let bottom = active.map { Color(musicRGB: CoverPalette.surface($0.bottom, dark: dark)) } ?? base
                    LinearGradient(colors: [top, bottom, base], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .animation(reduced ? nil : .easeInOut(duration: 0.48), value: active)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .task(id: request) {
                guard showArtwork else { loaded = nil; image = nil; palette = nil; return }
                let result: MusicDecodedArtwork?
                if let song {
                    result = await session.featuredArtwork(for: song, localURL: cachedFile)
                } else {
                    result = await MusicSession.loadArtwork(nil, localURL: cachedFile, remoteURL: artwork)
                }
                guard !Task.isCancelled else { return }
                let tones = await result?.palette()
                guard !Task.isCancelled else { return }
                image = result?.image
                palette = tones
                loaded = request
            }
    }
}

struct MusicHeroCover: View {
    let image: UIImage?
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemFill)
            if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
            else { Image(systemName: "music.note").font(.largeTitle).foregroundStyle(Color.musicDetail) }
        }
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: image != nil)
        .frame(width: width, height: width)
        .musicCover(radius: min(20, width / 6))
        .shadow(color: .black.opacity(0.16), radius: 14, y: 8)
    }
}
#endif
