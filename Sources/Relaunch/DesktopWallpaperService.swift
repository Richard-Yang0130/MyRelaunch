import AppKit
import CoreImage
import ImageIO

// MARK: - Request context

enum DesktopWallpaperAppearance: String, Hashable, Sendable {
    case light
    case dark

    init(_ appearance: NSAppearance) {
        if let match = appearance.bestMatch(from: [.aqua, .darkAqua]) {
            self = match == .darkAqua ? .dark : .light
        } else {
            self = appearance.name.rawValue.lowercased().contains("dark") ? .dark : .light
        }
    }
}

/// Raw values match NSImageScaling, which is how NSWorkspace reports desktop scaling.
enum DesktopWallpaperScaling: Int, Hashable, Sendable {
    case proportionallyDown = 0
    case axesIndependently = 1
    case none = 2
    case proportionallyUpOrDown = 3
}

struct DesktopWallpaperFillColor: Hashable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    static let black = DesktopWallpaperFillColor(red: 0, green: 0, blue: 0, alpha: 1)

    init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init?(_ color: NSColor) {
        guard let rgb = color.usingColorSpace(.deviceRGB) else { return nil }
        red = Double(rgb.redComponent)
        green = Double(rgb.greenComponent)
        blue = Double(rgb.blueComponent)
        alpha = Double(rgb.alphaComponent)
    }

    var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}

struct DesktopWallpaperDisplayOptions: Hashable, Sendable {
    let scaling: DesktopWallpaperScaling
    let allowsClipping: Bool
    let fillColor: DesktopWallpaperFillColor

    static let standard = DesktopWallpaperDisplayOptions(
        scaling: .proportionallyUpOrDown,
        allowsClipping: true,
        fillColor: .black
    )

    init(
        scaling: DesktopWallpaperScaling,
        allowsClipping: Bool,
        fillColor: DesktopWallpaperFillColor = .black
    ) {
        self.scaling = scaling
        self.allowsClipping = allowsClipping
        self.fillColor = fillColor
    }
}

struct DesktopWallpaperPixelSize: Hashable, Sendable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
    }

    var cgSize: CGSize { CGSize(width: CGFloat(width), height: CGFloat(height)) }

    func limited(to maximumLongEdge: Int) -> DesktopWallpaperPixelSize {
        let limit = max(1, maximumLongEdge)
        let longEdge = max(width, height)
        guard longEdge > limit else { return self }
        let factor = Double(limit) / Double(longEdge)
        return DesktopWallpaperPixelSize(
            width: Int((Double(width) * factor).rounded()),
            height: Int((Double(height) * factor).rounded())
        )
    }
}

/// The immutable content key deliberately excludes sessionGeneration. Generation
/// controls publication, not image identity, so equal work can still be coalesced.
struct DesktopWallpaperRequestKey: Hashable, Sendable {
    let displayID: CGDirectDisplayID
    let sourceURL: URL
    let fileModificationDate: Date?
    let displayOptions: DesktopWallpaperDisplayOptions
    let appearance: DesktopWallpaperAppearance
    let scale: Double
    let targetPixelSize: DesktopWallpaperPixelSize
    let sourceVariantIdentifier: String?
    let verifiedSpaceIdentifier: String?

    init(request: DesktopWallpaperRequest) {
        displayID = request.displayID
        sourceURL = request.sourceURL
        fileModificationDate = request.fileModificationDate
        displayOptions = request.displayOptions
        appearance = request.appearance
        scale = request.scale
        targetPixelSize = request.targetPixelSize
        sourceVariantIdentifier = request.sourceVariantIdentifier
        verifiedSpaceIdentifier = request.verifiedSpaceIdentifier
    }
}

struct DesktopWallpaperRequest: Hashable, Sendable {
    let displayID: CGDirectDisplayID
    let sourceURL: URL
    let fileModificationDate: Date?
    let displayOptions: DesktopWallpaperDisplayOptions
    let appearance: DesktopWallpaperAppearance
    let scale: Double
    let sessionGeneration: UInt64
    let targetPixelSize: DesktopWallpaperPixelSize
    let sourceVariantIdentifier: String?
    /// Supplied by the caller or a verified dynamic adapter; never inferred here.
    let verifiedSpaceIdentifier: String?

    init(
        displayID: CGDirectDisplayID,
        sourceURL: URL,
        fileModificationDate: Date?,
        displayOptions: DesktopWallpaperDisplayOptions,
        appearance: DesktopWallpaperAppearance,
        scale: Double,
        sessionGeneration: UInt64,
        targetPixelSize: DesktopWallpaperPixelSize,
        sourceVariantIdentifier: String? = nil,
        verifiedSpaceIdentifier: String? = nil
    ) {
        self.displayID = displayID
        self.sourceURL = sourceURL
        self.fileModificationDate = fileModificationDate
        self.displayOptions = displayOptions
        self.appearance = appearance
        self.scale = scale
        self.sessionGeneration = sessionGeneration
        self.targetPixelSize = targetPixelSize
        self.sourceVariantIdentifier = sourceVariantIdentifier
        self.verifiedSpaceIdentifier = verifiedSpaceIdentifier
    }

    var requestKey: DesktopWallpaperRequestKey {
        DesktopWallpaperRequestKey(request: self)
    }

    /// Captures only the public NSWorkspace mapping. The caller chooses the screen
    /// and any verified Space identifier; this method does not enumerate Spaces.
    @MainActor
    static func system(
        for screen: NSScreen,
        appearance: NSAppearance,
        sessionGeneration: UInt64,
        verifiedSpaceIdentifier: String? = nil,
        workspace: NSWorkspace = .shared
    ) -> DesktopWallpaperRequest? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let sourceURL = workspace.desktopImageURL(for: screen)
        else { return nil }

        let rawOptions = workspace.desktopImageOptions(for: screen) ?? [:]
        let scaling = (rawOptions[.imageScaling] as? NSNumber)
            .flatMap { DesktopWallpaperScaling(rawValue: $0.intValue) } ?? .proportionallyUpOrDown
        let allowsClipping = (rawOptions[.allowClipping] as? NSNumber)?.boolValue ?? true
        let fillColor = (rawOptions[.fillColor] as? NSColor)
            .flatMap { DesktopWallpaperFillColor($0) } ?? .black
        let scale = screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 1

        return DesktopWallpaperRequest(
            displayID: number.uint32Value,
            sourceURL: sourceURL,
            fileModificationDate: modificationDate(at: sourceURL),
            displayOptions: DesktopWallpaperDisplayOptions(
                scaling: scaling,
                allowsClipping: allowsClipping,
                fillColor: fillColor
            ),
            appearance: DesktopWallpaperAppearance(appearance),
            scale: Double(scale),
            sessionGeneration: sessionGeneration,
            targetPixelSize: DesktopWallpaperPixelSize(
                width: Int((screen.frame.width * scale).rounded()),
                height: Int((screen.frame.height * scale).rounded())
            ),
            verifiedSpaceIdentifier: verifiedSpaceIdentifier
        )
    }

    static func modificationDate(at url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    func applying(_ resolution: DesktopWallpaperDynamicResolution) -> DesktopWallpaperRequest {
        DesktopWallpaperRequest(
            displayID: displayID,
            sourceURL: resolution.representativeImageURL,
            fileModificationDate: resolution.fileModificationDate
                ?? DesktopWallpaperRequest.modificationDate(at: resolution.representativeImageURL),
            displayOptions: displayOptions,
            appearance: appearance,
            scale: scale,
            sessionGeneration: sessionGeneration,
            targetPixelSize: targetPixelSize,
            sourceVariantIdentifier: resolution.variantIdentifier,
            verifiedSpaceIdentifier: resolution.verifiedSpaceIdentifier
        )
    }
}

// MARK: - Results

struct DesktopWallpaperLuminanceSummary: Hashable, Sendable {
    /// Rec. 709 luma samples in 0...1, taken from an 8×8 grid by default.
    let samples: [Float]
    let average: Double
    let minimum: Double
    let maximum: Double

    init(samples: [Float]) {
        self.samples = samples
        guard !samples.isEmpty else {
            average = 0
            minimum = 0
            maximum = 0
            return
        }
        average = samples.reduce(0.0) { $0 + Double($1) } / Double(samples.count)
        minimum = Double(samples.min() ?? 0)
        maximum = Double(samples.max() ?? 0)
    }
}

struct DesktopWallpaperProcessedImage: @unchecked Sendable {
    let cgImage: CGImage
    let luminance: DesktopWallpaperLuminanceSummary
}

/// Immutable value handed to MainActor consumers. NSImage and CGImage share the
/// same processed bitmap; neither is re-rendered by the view layer.
struct DesktopWallpaperResult: @unchecked Sendable {
    let requestKey: DesktopWallpaperRequestKey
    let image: NSImage
    let cgImage: CGImage
    let luminance: DesktopWallpaperLuminanceSummary

    var estimatedByteCount: Int {
        let (bytes, overflow) = cgImage.bytesPerRow.multipliedReportingOverflow(by: cgImage.height)
        return overflow ? Int.max : max(1, bytes)
    }
}

// MARK: - Optional dynamic/Aerial adapter

/// An enabled adapter must return a representative still image and explicit,
/// verified display/Space mapping. No private Store or Aerial parsing lives here.
struct DesktopWallpaperDynamicResolution {
    let displayID: CGDirectDisplayID
    let verifiedSpaceIdentifier: String
    let representativeImageURL: URL
    let fileModificationDate: Date?
    let variantIdentifier: String

    init(
        displayID: CGDirectDisplayID,
        verifiedSpaceIdentifier: String,
        representativeImageURL: URL,
        fileModificationDate: Date? = nil,
        variantIdentifier: String
    ) {
        self.displayID = displayID
        self.verifiedSpaceIdentifier = verifiedSpaceIdentifier
        self.representativeImageURL = representativeImageURL
        self.fileModificationDate = fileModificationDate
        self.variantIdentifier = variantIdentifier
    }
}

/// Nil (the coordinator default) means dynamic/Aerial resolution is disabled.
/// Nil, throws, invalid mapping, or image failure all fall back to NSWorkspace.
struct DesktopWallpaperDynamicAdapter {
    let resolve: (
        _ screen: NSScreen,
        _ appearance: NSAppearance,
        _ publicRequest: DesktopWallpaperRequest
    ) throws -> DesktopWallpaperDynamicResolution?

    init(
        resolve: @escaping (
            _ screen: NSScreen,
            _ appearance: NSAppearance,
            _ publicRequest: DesktopWallpaperRequest
        ) throws -> DesktopWallpaperDynamicResolution?
    ) {
        self.resolve = resolve
    }
}

// MARK: - Image pipeline

enum DesktopWallpaperProcessingError: Error, Sendable {
    case imageSourceUnavailable(URL)
    case thumbnailUnavailable(URL)
    case bitmapRenderingFailed
    case coreImageRenderingFailed
    case luminanceRenderingFailed
}

enum DesktopWallpaperImageProcessor {
    static let maximumLongEdge = 1024
    private static let context = CIContext()

    /// Intended for a background queue. ImageIO applies orientation while making
    /// the bounded thumbnail, avoiding a full-size decode on the main thread.
    static func thumbnail(
        at url: URL,
        maximumLongEdge: Int = DesktopWallpaperImageProcessor.maximumLongEdge
    ) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw DesktopWallpaperProcessingError.imageSourceUnavailable(url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maximumLongEdge),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw DesktopWallpaperProcessingError.thumbnailUnavailable(url)
        }
        return thumbnail
    }

    /// Pure deterministic geometry, exposed separately for display-option tests.
    static func imageRect(
        sourceSize: CGSize,
        targetSize: CGSize,
        options: DesktopWallpaperDisplayOptions
    ) -> CGRect {
        let target = CGRect(origin: .zero, size: targetSize)
        guard sourceSize.width > 0, sourceSize.height > 0,
              targetSize.width > 0, targetSize.height > 0
        else { return target }

        if options.scaling == .axesIndependently { return target }

        let widthFactor = targetSize.width / sourceSize.width
        let heightFactor = targetSize.height / sourceSize.height
        let factor: CGFloat
        switch options.scaling {
        case .proportionallyDown:
            factor = min(1, min(widthFactor, heightFactor))
        case .proportionallyUpOrDown:
            // Clipping changes proportional fit into aspect-fill + center crop.
            factor = options.allowsClipping
                ? max(widthFactor, heightFactor)
                : min(widthFactor, heightFactor)
        case .none:
            factor = 1
        case .axesIndependently:
            factor = 1 // Handled above.
        }

        let size = CGSize(width: sourceSize.width * factor, height: sourceSize.height * factor)
        return CGRect(
            x: (targetSize.width - size.width) / 2,
            y: (targetSize.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }

    /// Performs aspect layout, exactly one Core Image blur/brightness render,
    /// then derives the low-resolution luminance summary from that final bitmap.
    static func process(
        _ source: CGImage,
        targetPixelSize: DesktopWallpaperPixelSize,
        displayOptions: DesktopWallpaperDisplayOptions,
        maximumLongEdge: Int = DesktopWallpaperImageProcessor.maximumLongEdge,
        blurRadius: Double = 18,
        brightness: Double = -0.04
    ) throws -> DesktopWallpaperProcessedImage {
        let outputSize = targetPixelSize.limited(to: maximumLongEdge)
        let laidOut = try layout(source, outputSize: outputSize, options: displayOptions)

        let input = CIImage(cgImage: laidOut)
        let adjusted = input.clampedToExtent()
            .applyingGaussianBlur(sigma: max(0, blurRadius))
            .cropped(to: input.extent)
            .applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: brightness,
            ])
        guard let output = context.createCGImage(adjusted, from: input.extent) else {
            throw DesktopWallpaperProcessingError.coreImageRenderingFailed
        }
        return DesktopWallpaperProcessedImage(
            cgImage: output,
            luminance: try luminanceSummary(of: output)
        )
    }

    private static func layout(
        _ source: CGImage,
        outputSize: DesktopWallpaperPixelSize,
        options: DesktopWallpaperDisplayOptions
    ) throws -> CGImage {
        guard let context = CGContext(
            data: nil,
            width: outputSize.width,
            height: outputSize.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw DesktopWallpaperProcessingError.bitmapRenderingFailed }

        let bounds = CGRect(origin: .zero, size: outputSize.cgSize)
        context.setFillColor(options.fillColor.cgColor)
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(source, in: imageRect(
            sourceSize: CGSize(width: CGFloat(source.width), height: CGFloat(source.height)),
            targetSize: outputSize.cgSize,
            options: options
        ))
        guard let image = context.makeImage() else {
            throw DesktopWallpaperProcessingError.bitmapRenderingFailed
        }
        return image
    }

    static func luminanceSummary(
        of image: CGImage,
        sampleEdge: Int = 8
    ) throws -> DesktopWallpaperLuminanceSummary {
        let edge = max(1, min(32, sampleEdge))
        var pixels = [UInt8](repeating: 0, count: edge * edge * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let baseAddress = buffer.baseAddress,
                  let context = CGContext(
                    data: baseAddress,
                    width: edge,
                    height: edge,
                    bitsPerComponent: 8,
                    bytesPerRow: edge * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
                  )
            else { return false }
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            let sampleRect = CGRect(x: 0, y: 0, width: CGFloat(edge), height: CGFloat(edge))
            context.fill(sampleRect)
            context.interpolationQuality = .medium
            context.draw(image, in: sampleRect)
            return true
        }
        guard rendered else { throw DesktopWallpaperProcessingError.luminanceRenderingFailed }

        var samples: [Float] = []
        samples.reserveCapacity(edge * edge)
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let red = Float(pixels[offset]) / 255
            let green = Float(pixels[offset + 1]) / 255
            let blue = Float(pixels[offset + 2]) / 255
            samples.append(0.2126 * red + 0.7152 * green + 0.0722 * blue)
        }
        return DesktopWallpaperLuminanceSummary(samples: samples)
    }
}

// MARK: - Coalescing, cancellation, and byte-bounded cache

final class DesktopWallpaperCancellation {
    private let lock = NSLock()
    private var cancelled = false
    private let onCancel: () -> Void

    init(onCancel: @escaping () -> Void = {}) {
        self.onCancel = onCancel
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        lock.unlock()
        onCancel()
    }
}

final class DesktopWallpaperService {
    static let defaultCacheByteLimit = 32 * 1024 * 1024

    typealias Output = Result<DesktopWallpaperResult, DesktopWallpaperProcessingError>
    typealias Completion = (Output) -> Void

    private final class CacheKey: NSObject {
        let value: DesktopWallpaperRequestKey

        init(_ value: DesktopWallpaperRequestKey) {
            self.value = value
        }

        override var hash: Int { value.hashValue }

        override func isEqual(_ object: Any?) -> Bool {
            (object as? CacheKey)?.value == value
        }
    }

    private final class CachedImage {
        let result: DesktopWallpaperResult

        init(_ result: DesktopWallpaperResult) {
            self.result = result
        }
    }

    private struct Observer {
        let cancellation: DesktopWallpaperCancellation
        let completion: Completion
    }

    private final class InFlightRequest {
        let id = UUID()
        var observers: [UUID: Observer] = [:]
        var workItem: DispatchWorkItem?
    }

    let cacheByteLimit: Int

    private let lock = NSLock()
    private let cache = NSCache<CacheKey, CachedImage>()
    private var inFlight: [DesktopWallpaperRequestKey: InFlightRequest] = [:]
    private let queue = DispatchQueue(
        label: "MyRelaunch.DesktopWallpaperService",
        qos: .userInitiated,
        attributes: .concurrent
    )

    init(cacheByteLimit: Int = DesktopWallpaperService.defaultCacheByteLimit) {
        self.cacheByteLimit = max(0, cacheByteLimit)
        cache.totalCostLimit = self.cacheByteLimit
    }

    func cachedResult(for key: DesktopWallpaperRequestKey) -> DesktopWallpaperResult? {
        cache.object(forKey: CacheKey(key))?.result
    }

    /// Same-key requests share one decode/render. Each subscriber owns an
    /// independent cancellation token; cancelling the last subscriber stops work.
    /// Successful and failed completions are delivered asynchronously on main.
    func load(
        _ request: DesktopWallpaperRequest,
        completion: @escaping Completion
    ) -> DesktopWallpaperCancellation {
        let key = request.requestKey
        let observerID = UUID()

        lock.lock()
        if let cached = cache.object(forKey: CacheKey(key))?.result {
            lock.unlock()
            let token = DesktopWallpaperCancellation()
            deliver(Observer(cancellation: token, completion: completion), with: .success(cached))
            return token
        }

        let entry: InFlightRequest
        if let existing = inFlight[key] {
            entry = existing
        } else {
            entry = InFlightRequest()
            inFlight[key] = entry
        }

        let token = DesktopWallpaperCancellation { [weak self] in
            self?.cancel(observerID: observerID, entryID: entry.id, key: key)
        }
        entry.observers[observerID] = Observer(cancellation: token, completion: completion)

        if entry.workItem == nil {
            let entryID = entry.id
            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                autoreleasepool {
                    self.process(request, key: key, entryID: entryID)
                }
            }
            entry.workItem = workItem
            lock.unlock()
            queue.async(execute: workItem)
            return token
        }

        lock.unlock()
        return token
    }

    private func process(
        _ request: DesktopWallpaperRequest,
        key: DesktopWallpaperRequestKey,
        entryID: UUID
    ) {
        guard isActive(key: key, entryID: entryID) else { return }
        do {
            let thumbnail = try DesktopWallpaperImageProcessor.thumbnail(at: request.sourceURL)
            guard isActive(key: key, entryID: entryID) else { return }
            let processed = try DesktopWallpaperImageProcessor.process(
                thumbnail,
                targetPixelSize: request.targetPixelSize,
                displayOptions: request.displayOptions
            )
            guard isActive(key: key, entryID: entryID) else { return }
            let image = NSImage(
                cgImage: processed.cgImage,
                size: NSSize(
                    width: CGFloat(processed.cgImage.width),
                    height: CGFloat(processed.cgImage.height)
                )
            )
            let result = DesktopWallpaperResult(
                requestKey: key,
                image: image,
                cgImage: processed.cgImage,
                luminance: processed.luminance
            )
            finish(.success(result), key: key, entryID: entryID)
        } catch let error as DesktopWallpaperProcessingError {
            finish(.failure(error), key: key, entryID: entryID)
        } catch {
            finish(.failure(.thumbnailUnavailable(request.sourceURL)), key: key, entryID: entryID)
        }
    }

    private func isActive(key: DesktopWallpaperRequestKey, entryID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = inFlight[key], entry.id == entryID else { return false }
        return !entry.observers.isEmpty && entry.workItem?.isCancelled != true
    }

    private func finish(
        _ output: Output,
        key: DesktopWallpaperRequestKey,
        entryID: UUID
    ) {
        lock.lock()
        guard let entry = inFlight[key], entry.id == entryID else {
            lock.unlock()
            return
        }
        if case .success(let result) = output {
            cache.setObject(
                CachedImage(result),
                forKey: CacheKey(key),
                cost: result.estimatedByteCount
            )
        }
        let observers = Array(entry.observers.values)
        entry.observers.removeAll()
        entry.workItem = nil
        inFlight.removeValue(forKey: key)
        lock.unlock()

        for observer in observers {
            deliver(observer, with: output)
        }
    }

    private func cancel(
        observerID: UUID,
        entryID: UUID,
        key: DesktopWallpaperRequestKey
    ) {
        lock.lock()
        guard let entry = inFlight[key], entry.id == entryID else {
            lock.unlock()
            return
        }
        entry.observers.removeValue(forKey: observerID)
        if entry.observers.isEmpty {
            entry.workItem?.cancel()
            inFlight.removeValue(forKey: key)
        }
        lock.unlock()
    }

    private func deliver(_ observer: Observer, with output: Output) {
        DispatchQueue.main.async {
            guard !observer.cancellation.isCancelled else { return }
            observer.completion(output)
        }
    }
}

// MARK: - MainActor session coordination

@MainActor
final class DesktopWallpaperCoordinator {
    private let service: DesktopWallpaperService
    private let dynamicAdapter: DesktopWallpaperDynamicAdapter?
    private let onChange: (DesktopWallpaperResult?) -> Void
    private let onGenerationChange: ((DesktopWallpaperResult?, UInt64) -> Void)?

    private var cancellation: DesktopWallpaperCancellation?
    private var currentRequest: DesktopWallpaperRequest?
    private var publicFallbackRequest: DesktopWallpaperRequest?
    private var latestGeneration: UInt64 = 0

    private(set) var result: DesktopWallpaperResult?

    /// dynamicAdapter defaults to nil, keeping private dynamic/Aerial handling off.
    init(
        service: DesktopWallpaperService = DesktopWallpaperService(),
        dynamicAdapter: DesktopWallpaperDynamicAdapter? = nil,
        onChange: @escaping (DesktopWallpaperResult?) -> Void
    ) {
        self.service = service
        self.dynamicAdapter = dynamicAdapter
        self.onChange = onChange
        self.onGenerationChange = nil
    }

    /// Generation-aware adapter used by LaunchpadState at the composition root.
    /// The original callback initializer remains source-compatible for callers.
    init(
        service: DesktopWallpaperService = DesktopWallpaperService(),
        dynamicAdapter: DesktopWallpaperDynamicAdapter? = nil,
        onGenerationChange: @escaping (DesktopWallpaperResult?, UInt64) -> Void
    ) {
        self.service = service
        self.dynamicAdapter = dynamicAdapter
        self.onChange = { _ in }
        self.onGenerationChange = onGenerationChange
    }

    /// The caller supplies the active screen and opening-session generation.
    /// A lower generation is stale and cannot replace the current request.
    @discardableResult
    func refresh(
        for screen: NSScreen,
        appearance: NSAppearance,
        sessionGeneration: UInt64,
        verifiedSpaceIdentifier: String? = nil
    ) -> DesktopWallpaperRequest? {
        guard sessionGeneration >= latestGeneration else { return nil }
        latestGeneration = sessionGeneration
        publicFallbackRequest = nil

        guard let publicRequest = DesktopWallpaperRequest.system(
            for: screen,
            appearance: appearance,
            sessionGeneration: sessionGeneration,
            verifiedSpaceIdentifier: verifiedSpaceIdentifier
        ) else {
            cancel()
            result = nil
            publish(nil)
            return nil
        }

        let request = resolveDynamic(publicRequest, screen: screen, appearance: appearance)
        if request.requestKey != publicRequest.requestKey {
            publicFallbackRequest = publicRequest
        }
        start(request)
        return request
    }

    /// Suppresses all outstanding callbacks. Cancellation is only an optimization;
    /// currentRequest/generation checks independently reject late completions.
    func cancel() {
        cancellation?.cancel()
        cancellation = nil
        currentRequest = nil
        publicFallbackRequest = nil
    }

    private func start(_ request: DesktopWallpaperRequest) {
        let previousCancellation = cancellation
        let isSameWork = currentRequest?.requestKey == request.requestKey
        cancellation = nil
        currentRequest = request

        if let cached = service.cachedResult(for: request.requestKey) {
            previousCancellation?.cancel()
            result = cached
            publicFallbackRequest = nil
            publish(cached)
            return
        }

        if !isSameWork { previousCancellation?.cancel() }
        let newCancellation = service.load(request) { [weak self] output in
            // DesktopWallpaperService guarantees main-queue delivery.
            MainActor.assumeIsolated {
                self?.commit(output, for: request)
            }
        }
        // Keep shared work alive by adding the new observer before removing the old.
        if isSameWork { previousCancellation?.cancel() }
        cancellation = newCancellation
    }

    private func commit(
        _ output: DesktopWallpaperService.Output,
        for request: DesktopWallpaperRequest
    ) {
        guard latestGeneration == request.sessionGeneration,
              let current = currentRequest,
              current.sessionGeneration == request.sessionGeneration,
              current.requestKey == request.requestKey
        else { return }

        switch output {
        case .success(let value):
            guard value.requestKey == request.requestKey else { return }
            cancellation = nil
            publicFallbackRequest = nil
            result = value
            publish(value)
        case .failure:
            if let fallback = publicFallbackRequest {
                publicFallbackRequest = nil
                start(fallback)
            } else {
                cancellation = nil
                result = nil
                publish(nil)
            }
        }
    }

    private func publish(_ value: DesktopWallpaperResult?) {
        onChange(value)
        onGenerationChange?(value, latestGeneration)
    }

    private func resolveDynamic(
        _ publicRequest: DesktopWallpaperRequest,
        screen: NSScreen,
        appearance: NSAppearance
    ) -> DesktopWallpaperRequest {
        guard let dynamicAdapter else { return publicRequest }
        do {
            guard let resolution = try dynamicAdapter.resolve(screen, appearance, publicRequest),
                  resolution.displayID == publicRequest.displayID,
                  !resolution.verifiedSpaceIdentifier.isEmpty,
                  !resolution.variantIdentifier.isEmpty,
                  resolution.representativeImageURL.isFileURL
            else { return publicRequest }
            if let expectedSpace = publicRequest.verifiedSpaceIdentifier,
               expectedSpace != resolution.verifiedSpaceIdentifier {
                return publicRequest
            }
            return publicRequest.applying(resolution)
        } catch {
            return publicRequest
        }
    }
}
