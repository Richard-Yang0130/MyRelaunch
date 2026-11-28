import AppKit
import XCTest
@testable import MyRelaunch

final class DesktopWallpaperServiceTests: XCTestCase {
    func testRequestKeyContainsContentAndDisplayContextButNotGeneration() {
        let base = makeRequest(generation: 10, space: "space-a")
        XCTAssertEqual(base.requestKey, makeRequest(generation: 11, space: "space-a").requestKey)

        XCTAssertNotEqual(base.requestKey, makeRequest(displayID: 2, space: "space-a").requestKey)
        XCTAssertNotEqual(
            base.requestKey,
            makeRequest(
                url: URL(fileURLWithPath: "/tmp/MyRelaunchTests-other.jpg"),
                space: "space-a"
            ).requestKey
        )
        XCTAssertNotEqual(
            base.requestKey,
            makeRequest(
                modified: Date(timeIntervalSince1970: 2_000),
                space: "space-a"
            ).requestKey
        )
        XCTAssertNotEqual(
            base.requestKey,
            makeRequest(options: DesktopWallpaperDisplayOptions(
                scaling: .proportionallyUpOrDown,
                allowsClipping: false
            ), space: "space-a").requestKey
        )
        XCTAssertNotEqual(
            base.requestKey,
            makeRequest(appearance: .light, space: "space-a").requestKey
        )
        XCTAssertNotEqual(base.requestKey, makeRequest(scale: 1, space: "space-a").requestKey)
        XCTAssertNotEqual(
            base.requestKey,
            makeRequest(
                target: DesktopWallpaperPixelSize(width: 1280, height: 800),
                space: "space-a"
            ).requestKey
        )
        XCTAssertNotEqual(base.requestKey, makeRequest(variant: "dark", space: "space-a").requestKey)
        XCTAssertNotEqual(base.requestKey, makeRequest(space: "space-b").requestKey)
    }

    func testProportionalClippingUsesAspectFillAndCenterCrop() throws {
        let source = makeImage(width: 400, height: 200) { x, _ in
            x < 200 ? 0 : 1
        }
        let target = DesktopWallpaperPixelSize(width: 200, height: 200)
        let fill = try DesktopWallpaperImageProcessor.process(
            source,
            targetPixelSize: target,
            displayOptions: DesktopWallpaperDisplayOptions(
                scaling: .proportionallyUpOrDown,
                allowsClipping: true
            ),
            blurRadius: 0,
            brightness: 0
        )
        let fit = try DesktopWallpaperImageProcessor.process(
            source,
            targetPixelSize: target,
            displayOptions: DesktopWallpaperDisplayOptions(
                scaling: .proportionallyUpOrDown,
                allowsClipping: false
            ),
            blurRadius: 0,
            brightness: 0
        )

        XCTAssertEqual(fill.cgImage.width, 200)
        XCTAssertEqual(fill.cgImage.height, 200)
        // Fill crops equal black/white areas. Fit adds 50% black letterboxing.
        XCTAssertEqual(fill.luminance.average, 0.5, accuracy: 0.04)
        XCTAssertEqual(fit.luminance.average, 0.25, accuracy: 0.04)

        let fillRect = DesktopWallpaperImageProcessor.imageRect(
            sourceSize: CGSize(width: 400, height: 200),
            targetSize: CGSize(width: 200, height: 200),
            options: DesktopWallpaperDisplayOptions(
                scaling: .proportionallyUpOrDown,
                allowsClipping: true
            )
        )
        XCTAssertEqual(fillRect, CGRect(x: -100, y: 0, width: 400, height: 200))
    }

    func testLuminanceSummaryUsesProcessedBitmapAndBrightness() throws {
        let gray = makeImage(width: 32, height: 32) { _, _ in 0.5 }
        let target = DesktopWallpaperPixelSize(width: 32, height: 32)
        let options = DesktopWallpaperDisplayOptions(
            scaling: .proportionallyUpOrDown,
            allowsClipping: true
        )
        let baseline = try DesktopWallpaperImageProcessor.process(
            gray,
            targetPixelSize: target,
            displayOptions: options,
            blurRadius: 0,
            brightness: 0
        )
        let dimmed = try DesktopWallpaperImageProcessor.process(
            gray,
            targetPixelSize: target,
            displayOptions: options,
            blurRadius: 0,
            brightness: -0.12
        )

        XCTAssertEqual(baseline.luminance.samples.count, 64)
        XCTAssertEqual(baseline.luminance.average, 0.5, accuracy: 0.03)
        XCTAssertLessThan(dimmed.luminance.average, baseline.luminance.average - 0.03)
        XCTAssertEqual(dimmed.luminance.minimum, dimmed.luminance.average, accuracy: 0.02)
        XCTAssertEqual(dimmed.luminance.maximum, dimmed.luminance.average, accuracy: 0.02)
    }

    func testDefaultCacheBudgetIs32MiBWithoutReadingWallpaper() {
        let service = DesktopWallpaperService()
        XCTAssertEqual(DesktopWallpaperService.defaultCacheByteLimit, 32 * 1024 * 1024)
        XCTAssertEqual(service.cacheByteLimit, 32 * 1024 * 1024)
    }

    private func makeRequest(
        displayID: CGDirectDisplayID = 1,
        url: URL = URL(fileURLWithPath: "/tmp/MyRelaunchTests-wallpaper.jpg"),
        modified: Date? = Date(timeIntervalSince1970: 1_000),
        options: DesktopWallpaperDisplayOptions = .standard,
        appearance: DesktopWallpaperAppearance = .dark,
        scale: Double = 2,
        generation: UInt64 = 1,
        target: DesktopWallpaperPixelSize = DesktopWallpaperPixelSize(width: 2560, height: 1600),
        variant: String? = nil,
        space: String? = nil
    ) -> DesktopWallpaperRequest {
        DesktopWallpaperRequest(
            displayID: displayID,
            sourceURL: url,
            fileModificationDate: modified,
            displayOptions: options,
            appearance: appearance,
            scale: scale,
            sessionGeneration: generation,
            targetPixelSize: target,
            sourceVariantIdentifier: variant,
            verifiedSpaceIdentifier: space
        )
    }

    /// Generates RGB pixels in memory; tests never query NSWorkspace or touch a
    /// real wallpaper file.
    private func makeImage(
        width: Int,
        height: Int,
        gray: (_ x: Int, _ y: Int) -> CGFloat
    ) -> CGImage {
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let value = UInt8(max(0, min(1, gray(x, y))) * 255)
                let offset = y * bytesPerRow + x * 4
                bytes[offset] = value
                bytes[offset + 1] = value
                bytes[offset + 2] = value
                bytes[offset + 3] = 255
            }
        }
        let data = Data(bytes)
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue
                | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
    }
}
