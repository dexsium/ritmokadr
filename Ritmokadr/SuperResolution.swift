import CoreImage
import CoreML
import Foundation

// Each render owns its model and smoothing state. Models use RGB SDR image I/O.
final class SuperResolution {
    static let models = ["RealESRGAN_x2plus", "realesr_general_x4v3"]
    static var available: Bool {
        models.allSatisfy { Bundle.main.url(forResource: $0, withExtension: "mlmodelc") != nil }
    }

    private struct Statistics {
        var time: Double
        var luma: [UInt8]
        var strength: Double
    }
    private var statistics: [UUID: Statistics] = [:]
    private var loaded: [String: MLModel] = [:]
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

    func apply(_ image: CIImage, clip: UUID, time: Double, strength: Double,
               cancelled: () -> Bool) throws -> CIImage {
        let extent = image.extent.integral
        guard extent.width > 0, extent.height > 0 else { return image }
        let shortEdge = min(extent.width, extent.height)
        let modelName = shortEdge <= 800 ? Self.models[1] : Self.models[0]
        let factor = shortEdge <= 800 ? 4 : 2
        let magnification = Double(factor)
        let model = try load(modelName)
        let tile = model.modelDescription.inputDescriptionsByName["input"]?.imageConstraint?.pixelsWide ?? 128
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
                    try predict(model, source: source, x: x - halo, y: y - halo, size: tile, factor: factor)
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
        config.computeUnits = backgroundSafe ? .cpuOnly : .all
        let model = try MLModel(contentsOf: url, configuration: config)
        loaded[name] = model
        return model
    }

    private func predict(_ model: MLModel, source: CIImage, x: Int, y: Int, size: Int, factor: Int) throws -> CIImage {
        let region = CGRect(x: 0, y: 0, width: size, height: size)
        var input: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()] as CFDictionary, &input)
        guard status == kCVReturnSuccess, let input else { throw EditError.message("Не удалось выделить буфер модели.") }
        let tile = source.transformed(by: CGAffineTransform(translationX: -Double(x), y: -Double(y))).cropped(to: region)
        context.render(tile, to: input, bounds: region, colorSpace: rgb)
        let features = try MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(pixelBuffer: input)])
        let response = try model.prediction(from: features)
        guard let output = response.featureValue(for: "output")?.imageBufferValue,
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
