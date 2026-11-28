import AppKit
import CoreGraphics
import SwiftUI

// MARK: Visible work

enum AuroraPageVisibility {
    /// One page at rest; the exact floor/ceil pair while tracking or settling.
    /// Rubber-band positions simply clamp to the existing boundary page.
    static func visiblePages(position: CGFloat, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        guard position.isFinite else { return [0] }
        let lower = Int(floor(position))
        let upper = Int(ceil(position))
        return Array(Set([lower, upper].filter { (0..<count).contains($0) })).sorted()
    }
}

// MARK: Wallpaper contrast

enum AuroraContrast {
    /// Dark wallpaper needs less dimming than a bright one. The normal range is
    /// 18%–38%; Increase Contrast adds a stronger, still bounded scrim.
    static func scrimOpacity(luminance: Double?, increaseContrast: Bool) -> Double {
        let value = min(1, max(0, luminance ?? 0.5))
        let base = 0.18 + 0.20 * value
        return min(0.52, base + (increaseContrast ? 0.10 : 0))
    }

    /// Samples into one sRGB pixel, then computes linear-light relative luminance.
    /// The source is the already-decoded, reduced wallpaper bitmap, not a file URL.
    static func luminance(of image: CGImage) -> Double? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drew = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drew else { return nil }

        func linear(_ byte: UInt8) -> Double {
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(pixel[0]) + 0.7152 * linear(pixel[1]) + 0.0722 * linear(pixel[2])
    }
}

struct AuroraWallpaperScrim: View {
    /// Published by DesktopWallpaperCoordinator from the processed bitmap.
    /// No second sampling or blur task runs in the view layer.
    let luminance: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Color.black
            .opacity(reduceTransparency ? 0 : AuroraContrast.scrimOpacity(
                luminance: luminance, increaseContrast: contrast == .increased))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: luminance)
    }
}

// MARK: Glass

enum AuroraGlassLevel {
    case control
    case panel
}

struct AuroraGlass<S: Shape>: ViewModifier {
    let shape: S
    var level: AuroraGlassLevel = .control

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            decorate(content.background(solidBackground, in: shape))
        } else if #available(macOS 26.0, *) {
            decorate(content.glassEffect(.regular, in: shape))
        } else {
            let material: Material = level == .panel ? .regular : .thin
            decorate(content.background(material, in: shape))
        }
    }

    private var solidBackground: Color {
        Color(nsColor: level == .panel ? .windowBackgroundColor : .controlBackgroundColor)
    }

    @ViewBuilder
    private func decorate(_ content: some View) -> some View {
        content
            .overlay {
                shape.stroke(
                    Color.primary.opacity(contrast == .increased ? 0.82 : (level == .panel ? 0.38 : 0.30)),
                    lineWidth: contrast == .increased ? 1.5 : 0.75
                )
            }
            .overlay(alignment: .top) {
                if !reduceTransparency {
                    Rectangle()
                        .fill(Color.white.opacity(level == .panel ? 0.22 : 0.16))
                        .frame(height: 0.5)
                        .padding(.horizontal, level == .panel ? 24 : 14)
                }
            }
            .shadow(color: .black.opacity(reduceTransparency ? 0 : (level == .panel ? 0.22 : 0.10)),
                    radius: level == .panel ? 24 : 10, y: level == .panel ? 18 : 5)
    }
}

extension View {
    /// Liquid Glass on macOS 26+, with opaque accessibility and material fallbacks.
    func glass<S: Shape>(_ shape: S, level: AuroraGlassLevel = .control) -> some View {
        modifier(AuroraGlass(shape: shape, level: level))
    }
}
