#if canImport(UIKit)
import SwiftUI

extension Color {
    init(musicRGB value: SIMD3<Double>) {
        self.init(.sRGB, red: value.x, green: value.y, blue: value.z)
    }

    static let musicAccent = adaptive(CoverPalette.accent)
    static let musicDetail = adaptive(CoverPalette.ink)

    private static func adaptive(_ rgb: @escaping @Sendable (Bool) -> SIMD3<Double>) -> Color {
        Color(uiColor: UIColor { traits in
            let value = rgb(traits.userInterfaceStyle == .dark)
            return UIColor(red: value.x, green: value.y, blue: value.z, alpha: 1)
        })
    }
}

struct MusicPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1)
            .opacity(enabled ? (configuration.isPressed ? 0.76 : 1) : 0.45)
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct MusicMiniPlayerSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    private let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    func body(content: Content) -> some View {
        Group {
            if reduceTransparency || contrast == .increased {
                content.background(Color(uiColor: .secondarySystemBackground), in: shape)
                    .overlay(shape.stroke(Color.musicDetail, lineWidth: 1).allowsHitTesting(false))
            } else if #available(iOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                content.background(.regularMaterial, in: shape)
                    .overlay(shape.stroke(.primary.opacity(0.09), lineWidth: 1).allowsHitTesting(false))
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            }
        }.padding(.horizontal, 12).padding(.vertical, 6)
    }
}

extension View {
    func musicTile() -> some View {
        self.padding(.horizontal, 14).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
    }

    func musicSectionTitle() -> some View {
        self.font(.title3.bold()).foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
    }

    func musicCover(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self.clipShape(shape).overlay(shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    func musicForm() -> some View {
        self.environment(\.defaultMinListRowHeight, 52).listStyle(.insetGrouped)
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct MusicParameter: View {
    let name: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.subheadline).foregroundStyle(Color.musicDetail)
            Text(verbatim: value).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

struct MusicSongTitle: View {
    @EnvironmentObject private var session: MusicSession
    let item: CatalogItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if session.playing?.id == item.id {
                Image(systemName: "waveform").foregroundStyle(Color.musicAccent).accessibilityHidden(true)
            }
            Text(item.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
