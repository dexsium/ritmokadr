import AVFoundation
import CoreImage
import CoreML
import Foundation
import VideoToolbox

enum UpscaleModel: String, Codable, CaseIterable {
    case off = "Выключено"
    case automatic = "Авто"
    case apple = "Apple VideoToolbox"
    case piper = "PiperSR ×2"
    case esr2 = "RealESRGAN x2plus"
    case esr4 = "realesr-general-x4v3"

    var fileName: String? {
        switch self {
        case .piper: "PiperSR_2x"
        case .esr2: "RealESRGAN_x2plus"
        case .esr4: "realesr_general_x4v3"
        default: nil
        }
    }

    var auditIdentity: String {
        switch self {
        case .esr2: "RealESRGAN_x2plus@v0.2.1:x2"
        case .esr4: "realesr_general_x4v3@v0.2.5.0:x4"
        case .piper: Self.videoPiperAvailable ? "PiperSR_video@7bc566a6:x2" : "PiperSR@8a57d041:x2"
        case .apple: "VideoToolbox@\(ProcessInfo.processInfo.operatingSystemVersionString):x2"
        default: rawValue
        }
    }

    var note: String {
        switch self {
        case .off: "Обычное масштабирование."
        case .automatic: "Выбирает модель для каждого клипа по разрешению, деталям, сжатию и движению."
        case .apple: "Системный видеоскейлер ×2. Требует совместимого устройства и подготовленных системных весов."
        case .piper: "Быстрая ×2 для видео. Из 720p получается 1440p. Для 4K результат дополнительно масштабируется."
        case .esr2: "×2 для 1080p. Для 720p после модели применяется обычное масштабирование."
        case .esr4: "×4 для 720p и сжатого материала. Результат приводится к размеру экспорта."
        }
    }

    var isBundled: Bool {
        if self == .piper && Self.videoPiperAvailable { return true }
        guard let fileName else { return false }
        return Bundle.main.url(forResource: fileName, withExtension: "mlmodelc") != nil
    }

    static var videoPiperName: String { "PiperSR_2x_video_720p" }
    static var videoPiperAvailable: Bool {
        Bundle.main.url(forResource: videoPiperName, withExtension: "mlmodelc") != nil
    }

    func resolve(shortEdge: Double, quality: UpscaleSourceQuality? = nil, target2K: Bool = false,
                 available: (Self) -> Bool = { $0.isBundled }) -> UpscaleModel? {
        switch self {
        case .off, .apple: return nil
        case .automatic:
            return Self.autoCandidates(shortEdge: shortEdge, quality: quality, target2K: target2K).first(where: available)
        default: return available(self) ? self : nil
        }
    }

    static func autoCandidates(shortEdge: Double, quality: UpscaleSourceQuality?, target2K: Bool = false) -> [Self] {
        if shortEdge <= 800 {
            if target2K, let quality, !quality.needsRestoration { return [.piper, .esr4, .esr2] }
            if !target2K, shortEdge >= 640, let quality, !quality.hasCompressionArtifacts {
                // The 720p benchmark includes motion-softened fur that x4 smoothed further.
                return [.esr2, .esr4]
            }
            return target2K ? [.esr4, .esr2, .piper] : [.esr4, .esr2]
        }
        if quality?.needsRestoration == true { return [.esr2, .piper] }
        if quality == nil { return [.esr2, .piper] }
        return [.piper, .esr2]
    }

    var status: String {
        switch self {
        case .off, .automatic: return ""
        case .apple:
            #if !targetEnvironment(simulator)
            if #available(iOS 26.0, *), VTSuperResolutionScalerConfiguration.isSupported,
               VTSuperResolutionScalerConfiguration.supportedScaleFactors.contains(2) {
                return "Совместимость и состояние загрузки проверяются по клипам"
            }
            #endif
            return "Недоступна · iOS или устройство не поддерживает ×2"
        default: return isBundled ? "Готова · локальные веса" : "Недоступна · веса не входят в сборку"
        }
    }
}

struct UpscaleSourceQuality {
    let artifacts: Double
    let softness: Double
    let noise: Double
    let motion: Double

    var hasCompressionArtifacts: Bool { artifacts >= 0.30 }

    var needsRestoration: Bool { hasCompressionArtifacts || (softness >= 0.64 && motion < 0.48 && noise < 0.54) }

    var description: String {
        if hasCompressionArtifacts { return "заметное сжатие" }
        if motion >= 0.48 { return "много движения" }
        if noise >= 0.54 { return "заметный шум" }
        if softness >= 0.64 { return "мягкие детали" }
        return "умеренные искажения"
    }
}

actor UpscaleSourceAnalysis {
    static let shared = UpscaleSourceAnalysis()

    private struct Key: Hashable {
        let url: URL
        let start: Int64
        let end: Int64
    }

    private var entries: [Key: Task<UpscaleSourceQuality?, Never>] = [:]

    func quality(for url: URL, clip: Clip) async -> UpscaleSourceQuality? {
        let key = Key(url: url, start: timelineTime(clip.sourceStart).value, end: timelineTime(clip.sourceEnd).value)
        if let result = entries[key] { return await result.value }
        if entries.count >= 48 { entries.removeAll(keepingCapacity: true) }
        let task = Task.detached(priority: .utility) { try? await Self.measure(url: url, clip: clip) }
        entries[key] = task
        let result = await task.value
        if result == nil { entries[key] = nil }
        return result
    }

    private struct Metrics {
        let blocking: Double
        let sharpness: Double
        let noise: Double
    }

    private static func measure(url: URL, clip: Clip) async throws -> UpscaleSourceQuality? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let size = try await track.load(.naturalSize)
        let fps = max(1, try await track.load(.nominalFrameRate))
        let bitrate = try await track.load(.estimatedDataRate)
        let span = clip.sourceEnd - clip.sourceStart
        guard span > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = timelineTime(1 / Double(fps))
        generator.requestedTimeToleranceAfter = timelineTime(1 / Double(fps))
        let context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])
        var qualities: [Metrics] = []
        var movements: [Double] = []
        for fraction in [0.18, 0.50, 0.82] {
            let time = clip.sourceStart + span * fraction
            guard let pair = try? await generator.image(at: timelineTime(time)) else { continue }
            let sample = CIImage(cgImage: pair.image)
            let width = min(Int(sample.extent.width), 192)
            let height = min(Int(sample.extent.height), 192)
            guard width >= 16, height >= 16 else { continue }
            let x = Int(sample.extent.width - Double(width)) / 16 * 8
            let y = Int(sample.extent.height - Double(height)) / 16 * 8
            let crop = CGRect(x: x, y: y, width: width, height: height)
            qualities.append(metrics(luma(sample, croppedTo: crop, width: width, height: height, context: context),
                                     width: width, height: height))
            let nextTime = min(clip.sourceEnd - 0.001, pair.actualTime.seconds + max(0.06, 2 / Double(fps)))
            if nextTime > pair.actualTime.seconds,
               let next = try? await generator.image(at: timelineTime(nextTime)),
               next.actualTime > pair.actualTime {
                let nextFrame = CIImage(cgImage: next.image)
                let first = luma(sample, croppedTo: sample.extent, width: 48, height: 28, context: context)
                let second = luma(nextFrame, croppedTo: nextFrame.extent, width: 48, height: 28, context: context)
                let difference = zip(first, second).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) }
                let normalized = difference / Double(first.count) * (0.08 / max(0.035, next.actualTime.seconds - pair.actualTime.seconds))
                movements.append(min(1, normalized / 24))
            }
        }
        guard !qualities.isEmpty else { return nil }
        let bits = Double(bitrate) / max(1, Double(size.width) * Double(size.height) * Double(fps))
        let lowBitrate = bitrate > 0 ? min(1, max(0, (0.105 - bits) / 0.085)) : 0
        let count = Double(qualities.count)
        let block = qualities.map(\.blocking).reduce(0, +) / count
        let noise = qualities.map(\.noise).reduce(0, +) / count
        let sharpness = qualities.map(\.sharpness).reduce(0, +) / count
        return UpscaleSourceQuality(artifacts: min(1, block * 0.80 + lowBitrate * 0.26),
                                    softness: 1 - sharpness, noise: noise,
                                    motion: movements.sorted().dropFirst(movements.count / 2).first ?? 0)
    }

    private static func luma(_ image: CIImage, croppedTo crop: CGRect, width: Int, height: Int, context: CIContext) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let tile = image.cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            .transformed(by: CGAffineTransform(scaleX: Double(width) / crop.width, y: Double(height) / crop.height))
        pixels.withUnsafeMutableBytes { bytes in
            if let address = bytes.baseAddress {
                context.render(tile, toBitmap: address, rowBytes: width, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                               format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
            }
        }
        return pixels
    }

    private static func metrics(_ pixels: [UInt8], width: Int, height: Int) -> Metrics {
        guard width >= 16, height >= 16 else { return Metrics(blocking: 0, sharpness: 0, noise: 0) }
        var seams = 0.0, inner = 0.0, fine = 0.0
        var seamCount = 0.0, innerCount = 0.0, fineCount = 0.0, sharp = 0.0, textured = 0.0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let index = y * width + x
                let p = Double(pixels[index])
                let left = Double(pixels[index - 1]), right = Double(pixels[index + 1])
                let up = Double(pixels[index - width]), down = Double(pixels[index + width])
                let horizontal = abs(p - left), vertical = abs(p - up)
                if x.isMultiple(of: 8) { seams += min(32, horizontal); seamCount += 1 }
                else { inner += min(32, horizontal); innerCount += 1 }
                if y.isMultiple(of: 8) { seams += min(32, vertical); seamCount += 1 }
                else { inner += min(32, vertical); innerCount += 1 }
                let detail = max(abs(right - left), abs(down - up))
                if detail >= 4 { textured += 1; if detail > 16 { sharp += 1 } }
                if detail <= 7 && (12...245).contains(p) {
                    fine += min(18, abs(p - (left + right + up + down) / 4))
                    fineCount += 1
                }
            }
        }
        let average = inner / max(1, innerCount)
        let excess = (seams / max(1, seamCount) - average) / max(2, average)
        return Metrics(blocking: min(1, max(0, excess * 0.65)),
                       sharpness: textured < Double(width * height) * 0.012 ? 1 : min(1, sharp / textured * 1.65),
                       noise: min(1, fine / max(1, fineCount) / 5))
    }
}

#if !targetEnvironment(simulator)
@available(iOS 26.0, *)
final class AppleVideoUpscale {
    static func configuration(width: Int, height: Int) -> VTSuperResolutionScalerConfiguration? {
        guard VTSuperResolutionScalerConfiguration.isSupported,
              VTSuperResolutionScalerConfiguration.supportedScaleFactors.contains(2) else { return nil }
        return VTSuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: 2,
            inputType: .video, usePrecomputedFlow: false, qualityPrioritization: .normal,
            revision: VTSuperResolutionScalerConfiguration.defaultRevision)
    }

    private let processor = VTFrameProcessor()
    private let configuration: VTSuperResolutionScalerConfiguration
    private let context = CIContext()
    private let color = CGColorSpace(name: CGColorSpace.itur_709)
    private var previous: (UUID, Double, VTFrameProcessorFrame, VTFrameProcessorFrame)?

    init(width: Int, height: Int) throws {
        guard let configuration = Self.configuration(width: width, height: height),
              configuration.configurationModelStatus == .ready else {
            throw EditError.message("Системная модель недоступна на этих размерах или ещё не загружена.")
        }
        self.configuration = configuration
        try processor.startSession(configuration: configuration)
    }

    deinit { processor.endSession() }

    func apply(_ image: CIImage, clip: UUID, time: Double, strength: Double,
               cancelled: () -> Bool) throws -> CIImage {
        let extent = image.extent.integral
        let width = Int(extent.width)
        let height = Int(extent.height)
        let input = try buffer(configuration.sourcePixelBufferAttributes, width: width, height: height)
        let output = try buffer(configuration.destinationPixelBufferAttributes, width: width * 2, height: height * 2)
        let translated = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        context.render(translated, to: input, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: color)
        let timestamp = timelineTime(time)
        let preceding = previous.flatMap { $0.0 == clip && time > $0.1 && time - $0.1 < 0.25 ? $0 : nil }
        guard let source = VTFrameProcessorFrame(buffer: input, presentationTimeStamp: timestamp),
              let destination = VTFrameProcessorFrame(buffer: output, presentationTimeStamp: timestamp),
              let parameters = VTSuperResolutionScalerParameters(sourceFrame: source, previousFrame: preceding?.2,
                    previousOutputFrame: preceding?.3, opticalFlow: nil,
                    submissionMode: preceding == nil ? .random : .sequential, destinationFrame: destination) else {
            throw EditError.message("Системный скейлер отклонил формат кадра.")
        }
        let complete = DispatchSemaphore(value: 0)
        let result = ProcessingResult()
        processor.process(parameters: parameters) { _, error in
            result.error = error
            complete.signal()
        }
        while complete.wait(timeout: .now() + 0.15) == .timedOut {
            if cancelled() { processor.endSession(); throw CancellationError() }
        }
        if let error = result.error { throw error }
        previous = (clip, time, source, destination)
        let enhanced = CIImage(cvPixelBuffer: output)
        if strength >= 0.999 { return enhanced }
        let baseline = SuperResolution.reframe(image, in: enhanced.extent)
        return baseline.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: enhanced, kCIInputTimeKey: strength])
            .cropped(to: enhanced.extent)
    }

    private func buffer(_ raw: [String: any Sendable], width: Int, height: Int) throws -> CVPixelBuffer {
        var attributes: [String: Any] = raw.mapValues { $0 as Any }
        let key = kCVPixelBufferPixelFormatTypeKey as String
        let format = (attributes[key] as? NSNumber)?.uint32Value
            ?? (attributes[key] as? [NSNumber])?.first?.uint32Value
            ?? configuration.supportedPixelFormats.first
            ?? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        attributes.removeValue(forKey: key)
        attributes.removeValue(forKey: kCVPixelBufferWidthKey as String)
        attributes.removeValue(forKey: kCVPixelBufferHeightKey as String)
        attributes[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: String]()
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes as CFDictionary, &output) == kCVReturnSuccess,
              let output else { throw EditError.message("Не удалось выделить буфер системного скейлера.") }
        return output
    }

    private final class ProcessingResult: @unchecked Sendable { var error: Error? }
}
#endif

// Each render owns its model and smoothing state. Models use RGB SDR image I/O.
final class SuperResolution {
    static var available: Bool {
        [UpscaleModel.esr2, .esr4, .piper].contains(where: \.isBundled)
    }

    private struct Statistics {
        var time: Double
        var luma: [UInt8]
        var strength: Double
    }
    private var statistics: [UUID: Statistics] = [:]
    private var loaded: [String: MLModel] = [:]
    private var appleProcessing: AnyObject?
    private var appleSize = CGSize.zero
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private let gray = CGColorSpace(name: CGColorSpace.linearGray)!
    private let context: CIContext
    private let backgroundSafe: Bool
    private let matchLuma = CIColorKernel(source: """
        kernel vec4 matchLuma(__sample original, __sample inferred, float strength, float recovery) {
            vec3 weights = vec3(0.2126, 0.7152, 0.0722);
            float oldLuma = dot(original.rgb, weights);
            float newLuma = dot(inferred.rgb, weights);
            float guardHighlights = mix(0.32, 1.0, smoothstep(0.0, 0.14, oldLuma) * (1.0 - smoothstep(0.76, 1.0, oldLuma)));
            float limit = mix(0.07, 0.16, recovery);
            float shift = clamp(newLuma - oldLuma, -limit, limit) * strength * guardHighlights;
            vec3 originalChroma = original.rgb - vec3(oldLuma);
            vec3 inferredChroma = inferred.rgb - vec3(newLuma);
            vec3 chromaDelta = clamp(inferredChroma - originalChroma, -0.035, 0.035);
            return vec4(clamp(original.rgb + vec3(shift) + chromaDelta * strength * 0.22, 0.0, 1.0), original.a);
        }
        """)
    private let mergeDetail = CIColorKernel(source: """
        kernel vec4 mergeDetail(__sample original, __sample base, __sample enhanced) {
            return vec4(clamp(original.rgb + enhanced.rgb - base.rgb, 0.0, 1.0), original.a);
        }
        """)

    init(backgroundSafe: Bool) {
        self.backgroundSafe = backgroundSafe
        context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: backgroundSafe])
    }

    static func fastInputScale(for size: CGSize) -> CGFloat {
        let shortEdge = min(size.width, size.height)
        let longEdge = max(size.width, size.height)
        guard shortEdge > 0 else { return 1 }
        return min(1, 720 / shortEdge, 1280 / longEdge)
    }

    func apply(_ image: CIImage, model selected: UpscaleModel, clip: UUID, time: Double, strength: Double,
               fast: Bool,
               cancelled: () -> Bool) throws -> CIImage {
        let scale = fast && selected != .apple ? Self.fastInputScale(for: image.extent.size) : 1
        guard scale < 1 else {
            return try infer(image, model: selected, clip: clip, time: time, strength: strength, cancelled: cancelled)
        }
        let bounds = image.extent
        let inputBounds = CGRect(x: 0, y: 0, width: max(1, floor(bounds.width * scale)),
                                 height: max(1, floor(bounds.height * scale)))
        let sx = inputBounds.width / bounds.width
        let sy = inputBounds.height / bounds.height
        let input = image.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
            .clampedToExtent().cropped(to: inputBounds)
        let enhanced = try infer(input, model: selected, clip: clip, time: time, strength: strength, cancelled: cancelled)
        let resultBounds = enhanced.extent
        guard let output = mergeDetail?.apply(extent: resultBounds, arguments: [
            Self.reframe(image, in: resultBounds), Self.reframe(input, in: resultBounds), enhanced
        ]) else {
            throw EditError.message("Не удалось совместить ИИ-улучшение с исходным кадром.")
        }
        return output
    }

    /// The raster stays in its own pixel coordinates until the compositor places it on the canvas.
    static func mapping(from source: CGRect, to target: CGRect) -> CGAffineTransform {
        let sx = target.width / source.width
        let sy = target.height / source.height
        return CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
                                 tx: target.minX - source.minX * sx, ty: target.minY - source.minY * sy)
    }

    static func reframe(_ image: CIImage, in bounds: CGRect) -> CIImage {
        image.transformed(by: mapping(from: image.extent, to: bounds))
    }

    private func infer(_ image: CIImage, model selected: UpscaleModel, clip: UUID, time: Double, strength: Double,
               cancelled: () -> Bool) throws -> CIImage {
        let extent = image.extent.integral
        guard extent.width > 0, extent.height > 0 else { throw EditError.message("Пустой вход ИИ-модели.") }
        #if !targetEnvironment(simulator)
        if selected == .apple, #available(iOS 26.0, *) {
            guard !backgroundSafe else {
                throw EditError.message("Для системной модели оставьте приложение открытым.")
            }
            if appleSize != extent.size || appleProcessing == nil {
                appleProcessing = try AppleVideoUpscale(width: Int(extent.width), height: Int(extent.height))
                appleSize = extent.size
            }
            guard let processor = appleProcessing as? AppleVideoUpscale else {
                throw EditError.message("Системную модель не удалось запустить.")
            }
            return try processor.apply(image, clip: clip, time: time, strength: strength, cancelled: cancelled)
        }
        #endif
        guard let modelName = selected.fileName else { throw EditError.message("Выбранная модель недоступна на этом устройстве.") }
        if selected == .piper && UpscaleModel.videoPiperAvailable {
            return try applyVideoPiper(image, clip: clip, time: time, strength: strength, cancelled: cancelled)
        }
        let factor = selected == .esr4 ? 4 : 2
        let magnification = Double(factor)
        let model = try load(modelName)
        let inputName = selected == .piper ? "input_image" : "input"
        let outputName = selected == .piper ? "output_image" : "output"
        let tile = model.modelDescription.inputDescriptionsByName[inputName]?.imageConstraint?.pixelsWide ?? 128
        let halo = tile > 128 ? 32 : 24
        let step = tile - 2 * halo
        let width = Int(extent.width)
        let height = Int(extent.height)
        let scene = adaptiveStrength(image, clip: clip, time: time)
        let recovery = selected == .esr2 || selected == .esr4 ? strength : 0
        let adjusted = strength * (scene.strength + recovery * (1 - scene.strength))
        let baseline = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .clampedToExtent().transformed(by: CGAffineTransform(scaleX: magnification, y: magnification))
        let denoised = image.clampedToExtent().applyingFilter("CINoiseReduction", parameters: [
            "inputNoiseLevel": scene.noise * strength * 0.015, "inputSharpness": 0.0
        ]).transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let frameBuffer = try pixelBuffer(width: width, height: height)
        let frameBounds = CGRect(origin: .zero, size: extent.size)
        context.render(denoised, to: frameBuffer, bounds: frameBounds, colorSpace: rgb)
        let source = CIImage(cvPixelBuffer: frameBuffer, options: [.colorSpace: rgb]).clampedToExtent()
        // Render the padded source once with the same clamp and color conversion used by each tile.
        let paddedWidth = (width - 1) / step * step + tile
        let paddedHeight = (height - 1) / step * step + tile
        let paddedBounds = CGRect(x: 0, y: 0, width: paddedWidth, height: paddedHeight)
        let padded = try pixelBuffer(width: paddedWidth, height: paddedHeight)
        let shifted = source.transformed(by: CGAffineTransform(translationX: CGFloat(halo), y: CGFloat(halo)))
        context.render(shifted, to: padded, bounds: paddedBounds, colorSpace: rgb)
        let tileBuffer = try pixelBuffer(width: tile, height: tile)
        let features = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(pixelBuffer: tileBuffer)])
        guard CVPixelBufferLockBaseAddress(padded, .readOnly) == kCVReturnSuccess else {
            throw EditError.message("Не удалось прочитать подготовленный кадр модели.")
        }
        defer { CVPixelBufferUnlockBaseAddress(padded, .readOnly) }
        var rows: [CIImage] = []
        for y in stride(from: 0, to: height, by: step) {
            var row: CIImage?
            for x in stride(from: 0, to: width, by: step) {
                if cancelled() { throw CancellationError() }
                let area = CGRect(x: x, y: y, width: min(step, width - x), height: min(step, height - y))
                try Self.copyInferenceTile(from: padded, x: x, y: y, to: tileBuffer)
                let tileImage = try autoreleasepool {
                    try predict(model, x: x - halo, y: y - halo, size: tile, factor: factor,
                                features: features, outputName: outputName)
                }
                let keep = area.applying(CGAffineTransform(scaleX: magnification, y: magnification))
                let cropped = tileImage.cropped(to: keep)
                row = row.map { cropped.composited(over: $0) } ?? cropped
            }
            if let row { rows.append(row) }
        }
        guard let first = rows.first, let matchLuma else { throw EditError.message("Нет плиток Core ML.") }
        let joined = rows.dropFirst().reduce(first) { composite, row in row.composited(over: composite) }
        guard let mixed = matchLuma.apply(extent: joined.extent, arguments: [baseline, joined, adjusted, recovery]) else {
            throw EditError.message("Не удалось объединить результат Core ML.")
        }
        return mixed
    }

    private func load(_ name: String) throws -> MLModel {
        if let model = loaded[name] { return model }
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else {
            throw EditError.message("Модель \(name) отсутствует в этой сборке.")
        }
        let config = MLModelConfiguration()
        let isPiper = name == UpscaleModel.piper.fileName || name == UpscaleModel.videoPiperName
        config.computeUnits = backgroundSafe ? .cpuOnly : (isPiper ? .cpuAndNeuralEngine : .all)
        let model = try MLModel(contentsOf: url, configuration: config)
        loaded[name] = model
        return model
    }

    private func applyVideoPiper(_ image: CIImage, clip: UUID, time: Double, strength: Double,
                                 cancelled: () -> Bool) throws -> CIImage {
        let original = image.extent.integral
        let portrait = original.height > original.width
        let rotation = portrait ? CGAffineTransform(rotationAngle: -.pi / 2) : .identity
        let rotated = image.transformed(by: rotation)
        let bounds = rotated.extent.integral
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        let origin = rotated.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        let model = try load(UpscaleModel.videoPiperName)
        let tileWidth = 1280
        let tileHeight = 720
        let inputType = model.modelDescription.inputDescriptionsByName["input"]?.multiArrayConstraint?.dataType ?? .float16
        guard inputType == .float16 || inputType == .float32 else {
            throw EditError.message("Видеомодель PiperSR требует неподдерживаемый тип входа.")
        }
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: tileHeight), NSNumber(value: tileWidth)], dataType: inputType)
        let features = try MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: array)])
        let stride = array.strides.map(\.intValue)
        let floats = array.dataPointer.assumingMemoryBound(to: UInt16.self)
        let fullFloats = array.dataPointer.assumingMemoryBound(to: Float.self)
        let scene = adaptiveStrength(image, clip: clip, time: time)
        let source = origin.clampedToExtent()
        var bitmap = [UInt16](repeating: 0, count: tileWidth * tileHeight * 4)
        var blocks: [CIImage] = []
        func splits(length: Int, block: Int) -> [(core: Range<Int>, start: Int)] {
            let count = length <= block ? 1 : Int(ceil(Double(length) / Double(block - 128)))
            return (0..<count).map { index in
                let start = length * index / count
                let stop = length * (index + 1) / count
                let center = (start + stop) / 2
                let origin = max(0, min(length - block, center - block / 2))
                return (start..<stop, origin)
            }
        }
        for row in splits(length: height, block: tileHeight) {
            for column in splits(length: width, block: tileWidth) {
                if cancelled() { throw CancellationError() }
                let inputBox = CGRect(x: column.start, y: row.start, width: tileWidth, height: tileHeight)
                try autoreleasepool {
                    bitmap.withUnsafeMutableBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        context.render(source, toBitmap: base, rowBytes: tileWidth * 8, bounds: inputBox,
                                       format: .RGBAh, colorSpace: rgb)
                    }
                    for y in 0..<tileHeight {
                        for x in 0..<tileWidth {
                            let rgba = (y * tileWidth + x) * 4
                            let offset = y * stride[2] + x * stride[3]
                            if inputType == .float16 {
                                floats[offset] = bitmap[rgba]
                                floats[offset + stride[1]] = bitmap[rgba + 1]
                                floats[offset + stride[1] * 2] = bitmap[rgba + 2]
                            } else {
                                fullFloats[offset] = Float(Float16(bitPattern: bitmap[rgba]))
                                fullFloats[offset + stride[1]] = Float(Float16(bitPattern: bitmap[rgba + 1]))
                                fullFloats[offset + stride[1] * 2] = Float(Float16(bitPattern: bitmap[rgba + 2]))
                            }
                        }
                    }
                    let result = try model.prediction(from: features)
                    guard let output = result.featureValue(for: "clip_0")?.multiArrayValue,
                          output.shape.map(\.intValue) == [1, 3, tileHeight * 2, tileWidth * 2] else {
                        throw EditError.message("Видеомодель PiperSR вернула неожиданный размер кадра.")
                    }
                    let core = CGRect(x: column.core.lowerBound * 2, y: row.core.lowerBound * 2,
                                      width: column.core.count * 2, height: row.core.count * 2)
                    blocks.append(try videoTile(output, crop: core, offsetX: column.start * 2, offsetY: row.start * 2))
                }
            }
        }
        let output = try mergeVideoTiles(blocks, over: origin, strength: strength * max(scene.strength, 0.58))
        return output.transformed(by: rotation.inverted())
    }

    private func videoTile(_ tensor: MLMultiArray, crop: CGRect, offsetX: Int, offsetY: Int) throws -> CIImage {
        guard tensor.dataType == .float16 || tensor.dataType == .float32 else {
            throw EditError.message("Видеомодель PiperSR вернула неподдерживаемый тип данных.")
        }
        let strides = tensor.strides.map(\.intValue)
        let width = Int(crop.width)
        let height = Int(crop.height)
        let xStart = Int(crop.minX) - offsetX
        let yStart = Int(crop.minY) - offsetY
        let half = tensor.dataPointer.assumingMemoryBound(to: UInt16.self)
        let float = tensor.dataPointer.assumingMemoryBound(to: Float.self)
        let isHalf = tensor.dataType == .float16
        let opaque = Float16(1).bitPattern
        var data = Data(count: width * height * 8)
        data.withUnsafeMutableBytes { raw in
            let rgba = raw.bindMemory(to: UInt16.self)
            for y in 0..<height {
                for x in 0..<width {
                    let source = (y + yStart) * strides[2] + (x + xStart) * strides[3]
                    let destination = (y * width + x) * 4
                    for channel in 0..<3 {
                        let index = source + channel * strides[1]
                        rgba[destination + channel] = isHalf ? half[index] : Float16(float[index]).bitPattern
                    }
                    rgba[destination + 3] = opaque
                }
            }
        }
        return CIImage(bitmapData: data, bytesPerRow: width * 8, size: crop.size, format: .RGBAh, colorSpace: rgb)
            .transformed(by: CGAffineTransform(translationX: crop.minX, y: crop.minY))
    }

    private func mergeVideoTiles(_ tiles: [CIImage], over image: CIImage, strength: Double) throws -> CIImage {
        guard let first = tiles.first, let matchLuma else {
            throw EditError.message("Не удалось собрать результат видеомодели.")
        }
        let joined = tiles.dropFirst().reduce(first) { composite, tile in tile.composited(over: composite) }
        let enlarged = image.transformed(by: CGAffineTransform(scaleX: 2, y: 2))
        guard let result = matchLuma.apply(extent: joined.extent, arguments: [enlarged, joined, strength, 0.0]) else {
            throw EditError.message("Не удалось применить улучшение яркости.")
        }
        return result
    }

    private func pixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var input: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()] as CFDictionary, &input)
        guard status == kCVReturnSuccess, let input else { throw EditError.message("Не удалось выделить буфер модели.") }
        return input
    }

    // The source is already locked for reading. Core Image coordinates begin at the bottom,
    // while Core Video stores the top row first.
    static func copyInferenceTile(from source: CVPixelBuffer, x: Int, y: Int, to tile: CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(tile, []) == kCVReturnSuccess else {
            throw EditError.message("Не удалось записать плитку модели.")
        }
        defer { CVPixelBufferUnlockBaseAddress(tile, []) }
        guard let sourceBytes = CVPixelBufferGetBaseAddress(source), let tileBytes = CVPixelBufferGetBaseAddress(tile) else {
            throw EditError.message("Не удалось получить доступ к пикселям модели.")
        }
        let sourceStride = CVPixelBufferGetBytesPerRow(source)
        let tileStride = CVPixelBufferGetBytesPerRow(tile)
        let width = CVPixelBufferGetWidth(tile)
        let height = CVPixelBufferGetHeight(tile)
        let top = CVPixelBufferGetHeight(source) - y - height
        for row in 0..<height {
            let input = sourceBytes.advanced(by: (top + row) * sourceStride + x * 4)
            tileBytes.advanced(by: row * tileStride).copyMemory(from: input, byteCount: width * 4)
        }
    }

    private func predict(_ model: MLModel, x: Int, y: Int, size: Int, factor: Int,
                         features: MLDictionaryFeatureProvider, outputName: String) throws -> CIImage {
        let response = try model.prediction(from: features)
        guard let output = response.featureValue(for: outputName)?.imageBufferValue,
              CVPixelBufferGetWidth(output) == size * factor, CVPixelBufferGetHeight(output) == size * factor else {
            throw EditError.message("Модель вернула кадр неверного размера.")
        }
        return CIImage(cvPixelBuffer: output, options: [.colorSpace: rgb])
            .transformed(by: CGAffineTransform(translationX: Double(x * factor), y: Double(y * factor)))
    }

    #if DEBUG
    func verifyInferenceTiles() throws {
        let frame = CGRect(x: 0, y: 0, width: 21, height: 15)
        let pattern = CIImage(color: CIColor(red: 0.1, green: 0.9, blue: 0.2))
            .cropped(to: CGRect(x: 0, y: 9, width: 12, height: 6))
            .composited(over: CIImage(color: CIColor(red: 0.9, green: 0.1, blue: 0.2)).cropped(to: frame))
        let buffer = try pixelBuffer(width: 21, height: 15)
        context.render(pattern, to: buffer, bounds: frame, colorSpace: rgb)
        let source = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: rgb]).clampedToExtent()
        let padded = try pixelBuffer(width: 32, height: 28)
        let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
        context.render(source.transformed(by: CGAffineTransform(translationX: 2, y: 2)),
                       to: padded, bounds: CGRect(x: 0, y: 0, width: 32, height: 28), colorSpace: rgb)
        let reference = try pixelBuffer(width: 8, height: 8)
        let result = try pixelBuffer(width: 8, height: 8)
        func pixels(_ buffer: CVPixelBuffer) throws -> Data {
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
                throw EditError.message("Cannot read the model tile fixture")
            }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let bytes = CVPixelBufferGetBaseAddress(buffer) else {
                throw EditError.message("No model tile fixture pixels")
            }
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            var data = Data()
            for row in 0..<8 { data.append(bytes.assumingMemoryBound(to: UInt8.self).advanced(by: row * stride), count: 32) }
            return data
        }
        guard CVPixelBufferLockBaseAddress(padded, .readOnly) == kCVReturnSuccess else {
            throw EditError.message("Cannot read the padded frame fixture")
        }
        defer { CVPixelBufferUnlockBaseAddress(padded, .readOnly) }
        for (x, y) in [(0, 0), (8, 8), (20, 12)] {
            let shift = CGAffineTransform(translationX: CGFloat(2 - x), y: CGFloat(2 - y))
            let previous = source.transformed(by: shift).cropped(to: bounds)
            context.render(previous, to: reference, bounds: bounds, colorSpace: rgb)
            try Self.copyInferenceTile(from: padded, x: x, y: y, to: result)
            guard try pixels(reference) == pixels(result) else {
                throw EditError.message("Optimized RealESRGAN tile differs at \(x), \(y)")
            }
        }
    }
    #endif

    private func adaptiveStrength(_ image: CIImage, clip: UUID, time: Double) -> (strength: Double, noise: Double) {
        let width = 32
        let height = 18
        var luma = [UInt8](repeating: 0, count: width * height)
        let bounds = image.extent
        let tile = image.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .transformed(by: CGAffineTransform(scaleX: Double(width) / bounds.width, y: Double(height) / bounds.height))
        luma.withUnsafeMutableBytes { bytes in
            if let address = bytes.baseAddress {
                context.render(tile, toBitmap: address, rowBytes: width,
                               bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .L8, colorSpace: gray)
            }
        }
        let previous = statistics[clip].flatMap { time > $0.time && time - $0.time < 0.25 ? $0 : nil }
        var movement = 0.0
        var curvature = 0.0
        var edges = 0.0
        var flatNoise = 0.0
        for row in 0..<height {
            for column in 1..<(width - 1) {
                let index = row * width + column
                let sample = Double(luma[index])
                let left = Double(luma[index - 1])
                let right = Double(luma[index + 1])
                let deviation = abs(sample * 2 - left - right)
                curvature += min(32, deviation)
                edges += abs(left - right)
                if abs(left - right) < 12 { flatNoise += min(12, deviation) }
                if let previous { movement += abs(sample - Double(previous.luma[index])) }
            }
        }
        let count = Double(height * (width - 2))
        let roughness = min(1, curvature / (count * 16))
        let softness = 1 - min(1, edges / (count * 36))
        let difference = movement / count
        let sceneChanged = difference > 42
        let temporal = sceneChanged ? 0 : min(1, difference / 30)
        let target = min(0.8, (0.32 + roughness * 0.25 + softness * 0.22) * (1 - 0.4 * temporal))
        let smoothed = sceneChanged ? target : (previous.map { $0.strength * 0.87 + target * 0.13 } ?? target)
        if statistics.count > 16 { statistics.removeAll(keepingCapacity: true) }
        statistics[clip] = Statistics(time: time, luma: luma, strength: smoothed)
        return (smoothed, min(1, flatNoise / (count * 7)))
    }
}
