import AppKit
import PastePlusCore
import SwiftUI

private struct PanelBackdropViewportSizeKey: EnvironmentKey {
    static let defaultValue: CGSize = .zero
}

extension EnvironmentValues {
    /// Full panel viewport size in points, used by `ViewportBackdropSurface` to lock slices
    /// into the panel's root coordinate space without re-running layout during horizontal scroll.
    var panelBackdropViewportSize: CGSize {
        get { self[PanelBackdropViewportSizeKey.self] }
        set { self[PanelBackdropViewportSizeKey.self] = newValue }
    }
}

/// Renders the exact viewport-locked slice of the shared custom backdrop image inside any
/// rounded card or floating toolbar, topped with a theme-matched scrim for readability.
///
/// Uses macOS 14 `.visualEffect` so horizontal scrolling stays strictly inside the render
/// pipeline without triggering SwiftUI body recomputation, and counter-rotates / counter-scales
/// around the element's center so tilted or hovered clothesline cards stay pixel-locked.
struct ViewportBackdropSurface<ClipShape: Shape>: View {
    let shape: ClipShape
    let coordinateSpaceName: String
    let scrimColor: Color
    let isDark: Bool
    var secondaryTint: Color? = nil
    var counterRotation: Angle = .zero
    var counterScale: CGFloat = 1

    @ObservedObject private var store = PanelBackdropImageStore.shared
    @Environment(\.panelBackdropViewportSize) private var viewportSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if let image = store.cachedImage,
           store.settings.isActive,
           !reduceTransparency,
           viewportSize.width > 0,
           viewportSize.height > 0
        {
            let panelSize = viewportSize
            let spaceName = coordinateSpaceName
            let safeScale = max(0.01, counterScale)
            let scrimOpacity = PanelBackdropPolicy.scrimOpacity(
                intensity: store.settings.imageIntensity,
                isDark: isDark,
                reduceTransparency: reduceTransparency
            )
            ZStack {
                Color.clear
                    .overlay {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: panelSize.width, height: panelSize.height)
                            .visualEffect { content, proxy in
                                let frame = proxy.frame(in: .named(spaceName))
                                return content.offset(
                                    x: panelSize.width * 0.5 - frame.midX,
                                    y: panelSize.height * 0.5 - frame.midY
                                )
                            }
                            .rotationEffect(-counterRotation)
                            .scaleEffect(1 / safeScale)
                    }
                ViewportBackdropColor.solid(scrimColor).opacity(scrimOpacity)
                if let secondaryTint {
                    secondaryTint
                }
            }
            .clipShape(shape)
            .allowsHitTesting(false)
        } else {
            shape
                .fill(ViewportBackdropColor.solid(scrimColor))
                .allowsHitTesting(false)
        }
    }
}

enum ViewportBackdropColor {
    /// Strips any existing alpha from translucent theme tokens (such as `.glass`) so scrim
    /// opacity stays predictable across all themes.
    static func solid(_ color: Color) -> Color {
        if let srgb = NSColor(color).usingColorSpace(.sRGB) {
            return Color(nsColor: srgb.withAlphaComponent(1))
        }
        return color
    }
}
