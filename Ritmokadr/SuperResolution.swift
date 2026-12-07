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

    var note: String {
        switch self {
        case .off: "Обычное масштабирование."
        case .automatic: "Пока использует короткую сторону кадра: ×4 для 720p, ×2 для 1080p."
        case .apple: "Системный видеоскейлер ×2. Требует совместимого устройства и подготовленных системных весов."
        case .piper: "Лёгкая ×2. Видео 720p сначала увеличивается до 1440p."
        case .esr2: "×2 для 1080p. Для 720p после модели применяется обычное масштабирование."
        case .esr4: "×4 для 720p и сжатого материала. Результат приводится к размеру экспорта."
        }
    }

    var isBundled: Bool {
        guard let fileName else { return false }
        return Bundle.main.url(forResource: fileName, withExtension: "mlmodelc") != nil
    }

    func resolve(shortEdge: Double) -> UpscaleModel? {
        switch self {
        case .off, .apple: return nil
        case .automatic:
            let candidates: [Self] = shortEdge <= 800 ? [.esr4, .esr2] : [.esr2, .piper, .esr4]
            return candidates.first(where: \.isBundled)
        default: return isBundled ? self : nil
        }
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
        let enhanced = CIImage(cvPixelBuffer: output).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
        if strength >= 0.999 { return enhanced }
        return image.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: enhanced, kCIInputTimeKey: strength])
            .cropped(to: extent)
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
        kernel vec4 matchLuma(__sample original, __sample inferred, float strength) {
            vec3 weights = vec3(0.2126, 0.7152, 0.0722);
            float oldLuma = dot(original.rgb, weights);
            float newLuma = dot(inferred.rgb, weights);
            float guardHighlights = smoothstep(0.0, 0.14, oldLuma) * (1.0 - smoothstep(0.76, 1.0, oldLuma));
            float shift = clamp(newLuma - oldLuma, -0.07, 0.07) * strength * guardHighlights;
            vec3 result = oldLuma > 0.001 ? original.rgb * ((oldLuma + shift) / oldLuma) : original.rgb;
            return vec4(clamp(result, 0.0, 1.0), original.a);
        }
        """)

    init(backgroundSafe: Bool) {
        self.backgroundSafe = backgroundSafe
        context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: backgroundSafe])
    }

    func apply(_ image: CIImage, model selected: UpscaleModel, clip: UUID, time: Double, strength: Double,
               cancelled: () -> Bool) throws -> CIImage {
        let extent = image.extent.integral
        guard extent.width > 0, extent.height > 0 else { return image }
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
        guard let modelName = selected.fileName else { return image }
        let factor = selected == .esr4 ? 4 : 2
        let magnification = Double(factor)
        let model = try load(modelName)
        let inputName = selected == .piper ? "input_image" : "input"
        let outputName = selected == .piper ? "output_image" : "output"
        let tile = model.modelDescription.inputDescriptionsByName[inputName]?.imageConstraint?.pixelsWide ?? 128
        let halo = tile > 128 ? 32 : 24
        let step = tile - 2 * halo
        let scene = adaptiveStrength(image, clip: clip, time: time)
        let adjusted = scene.strength * strength
        let baseline = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .clampedToExtent().transformed(by: CGAffineTransform(scaleX: magnification, y: magnification))
        let source = image.clampedToExtent().applyingFilter("CINoiseReduction", parameters: [
            "inputNoiseLevel": scene.noise * strength * 0.015, "inputSharpness": 0.0
        ]).transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        var joined: CIImage?
        for y in stride(from: 0, to: Int(extent.height), by: step) {
            for x in stride(from: 0, to: Int(extent.width), by: step) {
                if cancelled() { throw CancellationError() }
                let area = CGRect(x: x, y: y, width: min(step, Int(extent.width) - x), height: min(step, Int(extent.height) - y))
                let tileImage = try autoreleasepool {
                    try predict(model, source: source, x: x - halo, y: y - halo, size: tile, factor: factor,
                                inputName: inputName, outputName: outputName)
                }
                let keep = area.applying(CGAffineTransform(scaleX: magnification, y: magnification))
                let cropped = tileImage.cropped(to: keep)
                joined = joined.map { cropped.composited(over: $0) } ?? cropped
            }
        }
        guard let joined, let matchLuma,
              let mixed = matchLuma.apply(extent: joined.extent, arguments: [baseline, joined, adjusted]) else {
            throw EditError.message("Не удалось объединить результат Core ML.")
        }
        return mixed.transformed(by: CGAffineTransform(scaleX: 1 / magnification, y: 1 / magnification))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
    }

    private func load(_ name: String) throws -> MLModel {
        if let model = loaded[name] { return model }
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else {
            throw EditError.message("Модель \(name) отсутствует в этой сборке.")
        }
        let config = MLModelConfiguration()
        config.computeUnits = backgroundSafe ? .cpuOnly : (name == UpscaleModel.piper.fileName ? .cpuAndNeuralEngine : .all)
        let model = try MLModel(contentsOf: url, configuration: config)
        loaded[name] = model
        return model
    }

    private func predict(_ model: MLModel, source: CIImage, x: Int, y: Int, size: Int, factor: Int,
                         inputName: String, outputName: String) throws -> CIImage {
        let region = CGRect(x: 0, y: 0, width: size, height: size)
        var input: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()] as CFDictionary, &input)
        guard status == kCVReturnSuccess, let input else { throw EditError.message("Не удалось выделить буфер модели.") }
        let tile = source.transformed(by: CGAffineTransform(translationX: -Double(x), y: -Double(y))).cropped(to: region)
        context.render(tile, to: input, bounds: region, colorSpace: rgb)
        let features = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(pixelBuffer: input)])
        let response = try model.prediction(from: features)
        guard let output = response.featureValue(for: outputName)?.imageBufferValue,
              CVPixelBufferGetWidth(output) == size * factor, CVPixelBufferGetHeight(output) == size * factor else {
            throw EditError.message("Модель вернула кадр неверного размера.")
        }
        return CIImage(cvPixelBuffer: output, options: [.colorSpace: rgb])
            .transformed(by: CGAffineTransform(translationX: Double(x * factor), y: Double(y * factor)))
    }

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
        let temporal = min(1, movement / (count * 30))
        let target = min(0.8, (0.32 + roughness * 0.25 + softness * 0.22) * (1 - 0.4 * temporal))
        let smoothed = previous.map { $0.strength * 0.87 + target * 0.13 } ?? target
        if statistics.count > 16 { statistics.removeAll(keepingCapacity: true) }
        statistics[clip] = Statistics(time: time, luma: luma, strength: smoothed)
        return (smoothed, min(1, flatNoise / (count * 7)))
    }
}
