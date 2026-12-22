import AVFoundation
import CoreImage
import Photos
import UIKit
import Vision

enum OutputProfile: String, Codable, CaseIterable {
    case compact = "480p H.264 · SDR"
    case hd = "720p H.264 · SDR"
    case hdMain10 = "720p HEVC Main10 · SDR"
    case hdHDR = "720p HEVC Main10 · HDR источника"
    case compatible = "1080p H.264 · SDR"
    case fullMain10 = "1080p HEVC Main10 · SDR"
    case fullHDR = "1080p HEVC Main10 · HDR источника"
    case qhd = "2K H.264 · SDR"
    case main10SDR = "4K HEVC Main10 · SDR"
    case main10HDR = "4K HEVC Main10 · HDR источника"
    case ultraH264 = "4K H.264 · SDR"
    case compactHDRConversion = "480p HEVC Main10 · SDR → HDR"
    case hdHDRConversion = "720p HEVC Main10 · SDR → HDR"
    case fullHDRConversion = "1080p HEVC Main10 · SDR → HDR"
    case qhdHDRConversion = "2K HEVC Main10 · SDR → HDR"
    case ultraHDRConversion = "4K HEVC Main10 · SDR → HDR"

    var main10: Bool { rawValue.contains("HEVC") }
    var convertsSDRToHDR: Bool { rawValue.hasSuffix("SDR → HDR") }
    var hdr: Bool { convertsSDRToHDR || rawValue.hasSuffix("HDR источника") }
    var ultra: Bool { outputResolution == "4K" }
    var allowsAI: Bool { (ultra || self == .qhd) && !hdr }

    var shortLabel: String {
        hdr ? "\(outputResolution) HDR" : outputResolution
    }

    var scale: Double {
        switch self {
        case .compact, .compactHDRConversion: 4.0 / 9
        case .hd, .hdMain10, .hdHDR, .hdHDRConversion: 2.0 / 3
        case .compatible, .fullMain10, .fullHDR, .fullHDRConversion: 1
        case .qhd, .qhdHDRConversion: 4.0 / 3
        case .main10SDR, .main10HDR, .ultraH264, .ultraHDRConversion: 2
        }
    }

    private var bitrateAt30FPS: Double {
        switch self {
        case .compact, .compactHDRConversion: 3
        case .hd, .hdMain10, .hdHDR, .hdHDRConversion: 6
        case .compatible, .fullMain10, .fullHDR, .fullHDRConversion: 10
        case .qhd, .qhdHDRConversion: 20
        case .main10SDR, .main10HDR, .ultraH264, .ultraHDRConversion: 40
        }
    }

    func suggestedBitrate(for project: EditProject) -> Double {
        let fps = 1 / RenderPlan.frameDuration(project).seconds
        return min(100, bitrateAt30FPS * max(1, fps / 30))
    }

    var outputResolution: String {
        String(rawValue.prefix { $0 != " " })
    }

    func dimensions(canvas: CGSize) -> CGSize {
        if ultra {
            return canvas.height > canvas.width ? CGSize(width: 2160, height: 3840) : CGSize(width: 3840, height: 2160)
        }
        return Self.evenDimensions(canvas, scale: scale)
    }

    static func evenDimensions(_ canvas: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: max(2, (canvas.width * scale / 2).rounded() * 2),
               height: max(2, (canvas.height * scale / 2).rounded() * 2))
    }
}

enum VideoColor {
    case sdr, hlg, pq

    var primaries: String { self == .sdr ? AVVideoColorPrimaries_ITU_R_709_2 : AVVideoColorPrimaries_ITU_R_2020 }
    var matrix: String { self == .sdr ? AVVideoYCbCrMatrix_ITU_R_709_2 : AVVideoYCbCrMatrix_ITU_R_2020 }
    var transfer: String {
        switch self {
        case .sdr: AVVideoTransferFunction_ITU_R_709_2
        case .hlg: AVVideoTransferFunction_ITU_R_2100_HLG
        case .pq: AVVideoTransferFunction_SMPTE_ST_2084_PQ
        }
    }

    var space: CGColorSpace {
        switch self {
        case .sdr: CGColorSpace(name: CGColorSpace.itur_709)!
        case .hlg: CGColorSpace(name: CGColorSpace.itur_2100_HLG)!
        case .pq: CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
        }
    }

    static func detect(_ track: AVAssetTrack) async throws -> Self {
        for description in try await track.load(.formatDescriptions) {
            let value = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            if value == AVVideoTransferFunction_ITU_R_2100_HLG { return .hlg }
            if value == AVVideoTransferFunction_SMPTE_ST_2084_PQ { return .pq }
        }
        return .sdr
    }
}

enum EditError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}

struct FlowTrack {
    let track: CMPersistentTrackID?
    let range: ClosedRange<Double>
    let sourceFrameDuration: Double
    let sourceOrigin: Double
    var samples: FlowSampleSource? = nil

    func phase(at sourceTime: Double) -> (index: Int, position: Double) {
        let frame = (sourceTime - sourceOrigin) / sourceFrameDuration
        let integer = floor(frame + 0.0001)
        return (Int(integer), min(1, max(0, frame - integer)))
    }
}

struct FlowSampleSource {
    let asset: AVAsset
    let track: AVAssetTrack
    let range: CMTimeRange
    let pixelFormat: OSType
}

private final class FlowSampleReader {
    private struct Frame {
        let time: Double
        let image: CIImage
    }

    private let source: FlowSampleSource
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var left: Frame?
    private var right: Frame?
    private var lastTime: Double?

    init(_ source: FlowSampleSource) { self.source = source }

    deinit { reader?.cancelReading() }

    private func start(at time: Double) throws {
        reader?.cancelReading()
        let reader = try AVAssetReader(asset: source.asset)
        let output = AVAssetReaderTrackOutput(track: source.track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: source.pixelFormat])
        output.alwaysCopiesSampleData = false
        let start = max(source.range.start, timelineTime(time - 0.15))
        reader.timeRange = CMTimeRange(start: start, end: source.range.end)
        guard reader.canAdd(output) else { throw EditError.message("Не удалось открыть кадры для оптического потока.") }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? EditError.message("Не удалось декодировать исходные кадры для оптического потока.")
        }
        self.reader = reader
        self.output = output
        left = nil
        right = try read()
    }

    private func read() throws -> Frame? {
        while let sample = output?.copyNextSampleBuffer() {
            let time = sample.presentationTimeStamp.seconds
            if time >= source.range.end.seconds { return nil }
            if time.isFinite, let buffer = sample.imageBuffer {
                return Frame(time: time, image: CIImage(cvPixelBuffer: buffer))
            }
        }
        if reader?.status == .failed {
            throw reader?.error ?? EditError.message("Декодирование исходных кадров прервалось.")
        }
        return nil
    }

    func bracket(at time: Double) throws -> (first: CIImage, next: CIImage?, index: Int, fraction: Double) {
        if lastTime.map({ time < $0 || time - $0 >= 1 }) ?? true {
            try start(at: time)
        }
        lastTime = time
        while let frame = right, frame.time <= time + 0.0000005 {
            left = frame
            right = try read()
        }
        guard let first = left ?? right else {
            throw EditError.message("Исходный кадр для оптического потока отсутствует.")
        }
        let index = Int((first.time * 1_000_000).rounded())
        guard let next = right, next.time > first.time else { return (first.image, nil, index, 0) }
        let fraction = min(1, max(0, (time - first.time) / (next.time - first.time)))
        return (first.image, next.image, index, fraction)
    }
}

struct FrameLayer {
    let track: CMPersistentTrackID?
    let still: CIImage?
    let clip: Clip
    let transform: CGAffineTransform
    let primary: Bool
    var aiStrength: Double = 0
    var aiModel: UpscaleModel?
    var aiFastProcessing = false
    var position = 0.0
    var dissolve = 0.0
    var transitionIn: CutTransition = .dissolve
    var direction: CutDirection = .left
    var naturalSize: CGSize = .zero
    var flow: FlowTrack?
    var sourceColor: VideoColor = .sdr
}

final class ComparisonSplit: @unchecked Sendable {
    private let lock = NSLock()
    private var fraction = 0.5

    var position: Double {
        get { lock.withLock { fraction } }
        set { lock.withLock { fraction = min(1, max(0, newValue)) } }
    }

    func processedRegion(in canvas: CGRect) -> CGRect {
        let boundary = canvas.minX + canvas.width * position
        return CGRect(x: boundary, y: canvas.minY, width: canvas.maxX - boundary, height: canvas.height)
    }
}

final class FrameInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let requiredSourceTrackIDs: [NSValue]?
    let requiredSourceSampleDataTrackIDs: [NSNumber] = []
    let layers: [FrameLayer]
    let captions: [EditProject.TitleCue]
    let effects: [TimelineVideoEffect]
    let comparison: Bool
    let comparisonSplit: ComparisonSplit?
    let profile: OutputProfile
    let color: VideoColor
    let projectSize: CGSize
    let backgroundSafe: Bool
    let forceSoftware: Bool
    let cancellation: ExportCancellation?
    let audit: UpscaleAudit?
    let sharpness: Double

    init(range: CMTimeRange, layers: [FrameLayer], captions: [EditProject.TitleCue], effects: [TimelineVideoEffect], comparison: Bool,
         profile: OutputProfile, color: VideoColor, projectSize: CGSize, backgroundSafe: Bool,
         forceSoftware: Bool, cancellation: ExportCancellation?, comparisonSplit: ComparisonSplit? = nil,
         audit: UpscaleAudit? = nil, sharpness: Double = 0) {
        self.timeRange = range
        self.layers = layers
        self.captions = captions
        self.effects = effects
        self.comparison = comparison
        self.comparisonSplit = comparisonSplit
        self.profile = profile
        self.color = color
        self.projectSize = projectSize
        self.backgroundSafe = backgroundSafe
        self.forceSoftware = forceSoftware
        self.cancellation = cancellation
        self.audit = audit
        self.sharpness = sharpness
        requiredSourceTrackIDs = layers.flatMap { layer in
            [layer.track, layer.flow?.track].compactMap { $0.map { NSNumber(value: $0) } }
        }
    }
}

class FrameCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let opticalFlow = FrameFlowInterpolator()
    private var flowReaders: [UUID: FlowSampleReader] = [:]
    private lazy var context = makeContext(software: false)
    private lazy var softwareContext = makeContext(software: true)
    private let queue = DispatchQueue(label: "Ritmokadr.frames")
    var pixelFormat: OSType { kCVPixelFormatType_32BGRA }
    var supportsHDRSourceFrames: Bool { false }
    var supportsWideColorSourceFrames: Bool { supportsHDRSourceFrames }
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [pixelFormat]]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [pixelFormat]]
    }
    private lazy var acceleratedResolution = SuperResolution(backgroundSafe: false)
    private lazy var softwareResolution = SuperResolution(backgroundSafe: true)
    private let chromaKernel = CIColorKernel(source: """
        kernel vec4 chroma(__sample pixel, float blue, float strength) {
            vec3 rgb = unpremultiply(pixel).rgb;
            float key = mix(rgb.g, rgb.b, blue);
            float other = max(rgb.r, mix(rgb.b, rgb.g, blue));
            float remove = smoothstep(0.035, 0.30 - 0.20 * strength, key - other);
            return pixel * (1.0 - remove);
        }
        """)
    private let sdrToHDRKernel = CIColorKernel(source: """
        kernel vec4 expandHighlights(__sample pixel) {
            vec3 rgb = unpremultiply(pixel).rgb;
            float luminance = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
            float gain = 1.0 + smoothstep(0.45, 1.0, luminance);
            return premultiply(vec4(rgb * gain, pixel.a));
        }
        """)
    private let cancellationLock = NSLock()
    private var generation = 0

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    private func makeContext(software: Bool) -> CIContext {
        CIContext(options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue),
            .useSoftwareRenderer: software
        ])
    }

    func cancelAllPendingVideoCompositionRequests() {
        cancellationLock.lock()
        generation += 1
        cancellationLock.unlock()
    }

    private func currentGeneration() -> Int {
        cancellationLock.lock()
        defer { cancellationLock.unlock() }
        return generation
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let started = currentGeneration()
        queue.async {
            autoreleasepool {
                guard started == self.currentGeneration() else { request.finishCancelledRequest(); return }
                guard let instruction = request.videoCompositionInstruction as? FrameInstruction,
                      let output = request.renderContext.newPixelBuffer() else {
                    request.finish(with: EditError.message("Не удалось создать кадр."))
                    return
                }
                if instruction.cancellation?.isCancelled == true { request.finishCancelledRequest(); return }
                let outputBounds = CGRect(origin: .zero, size: request.renderContext.size)
                let needsCPU = instruction.forceSoftware || (instruction.backgroundSafe && ExportComputeMode.shared.isBackground)
                let fit = min(outputBounds.width / instruction.projectSize.width, outputBounds.height / instruction.projectSize.height)
                let width = instruction.projectSize.width * fit
                let height = instruction.projectSize.height * fit
                let canvas = CGRect(x: (outputBounds.width - width) / 2, y: (outputBounds.height - height) / 2,
                                    width: width, height: height)
                let compositionTime = request.compositionTime.seconds
                let activeFlowClips = Set(instruction.layers.compactMap { $0.flow?.samples == nil ? nil : $0.clip.id })
                self.flowReaders = self.flowReaders.filter { activeFlowClips.contains($0.key) }
                var frame = CIImage(color: .black).cropped(to: outputBounds)
                var frameSources: [String] = []
                for layer in instruction.layers {
                    let source = layer.still ?? layer.track.flatMap { request.sourceFrame(byTrackID: $0) }.map { CIImage(cvPixelBuffer: $0) }
                    guard var image = source else {
                        if layer.aiModel != nil {
                            instruction.audit?.note("missing source buffer for \(layer.clip.id) pts=\(compositionTime)")
                            request.finish(with: EditError.message("Не получен исходный кадр для выбранной ИИ-модели."))
                            return
                        }
                        continue
                    }
                    let clip = layer.clip
                    let elapsed = compositionTime - layer.position
                    let sourceTime = clip.sourceTime(at: elapsed)
                    let motion = clip.motion(at: sourceTime)
                    if let flow = layer.flow, flow.range.contains(compositionTime) {
                        let first: CIImage
                        let next: CIImage?
                        let phase: (index: Int, position: Double)
                        if let samples = flow.samples {
                            let reader = self.flowReaders[clip.id] ?? FlowSampleReader(samples)
                            self.flowReaders[clip.id] = reader
                            do {
                                let pair = try reader.bracket(at: sourceTime)
                                first = pair.first
                                next = pair.next
                                phase = (pair.index, pair.fraction)
                            } catch {
                                request.finish(with: error)
                                return
                            }
                        } else {
                            first = image
                            next = flow.track.flatMap { request.sourceFrame(byTrackID: $0) }.map { CIImage(cvPixelBuffer: $0) }
                            phase = flow.phase(at: sourceTime)
                        }
                        image = self.opticalFlow.interpolate(first, with: next, clip: clip.id,
                            index: phase.index, fraction: phase.position, hdrSource: layer.sourceColor != .sdr,
                            software: needsCPU)
                        #if DEBUG
                        if let audit = instruction.audit, audit.traceOpticalFlow {
                            let before = self.opticalFlow.redCenter(in: first)
                            let after = self.opticalFlow.redCenter(in: next)
                            let result = self.opticalFlow.redCenter(in: image)
                            audit.note("flow pts=\(compositionTime) phase=\(phase.position) first=\(before) next=\(after) interpolated=\(result)")
                        }
                        #endif
                    }
                    if layer.still == nil {
                        image = image.transformed(by: RenderPlan.coreImageOrientation(layer.transform, size: image.extent.size))
                    }
                    image = image.transformed(by: CGAffineTransform(rotationAngle: clip.rotation * .pi / 180))
                    let bounds = image.extent
                    guard bounds.width > 0, bounds.height > 0 else { continue }
                    let horizontal = canvas.width / bounds.width
                    let vertical = canvas.height / bounds.height
                    let stabilization = clip.stabilizationStrength ?? 0
                    let tracking = clip.trackingStrength ?? 0
                    let stable = clip.correction(clip.stabilization, at: sourceTime)
                    let tracked = clip.correction(clip.tracking, at: sourceTime)
                    let scale = (instruction.profile.ultra ? min(horizontal, vertical) : max(horizontal, vertical))
                        * motion.zoom * (1 + 0.17 * stabilization + 0.24 * tracking)
                    var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                        tx: canvas.midX - bounds.midX * scale + motion.x * canvas.width
                            + (stable.x * stabilization + tracked.x * tracking) * bounds.width * scale,
                        ty: canvas.midY - bounds.midY * scale + motion.y * canvas.height
                            + (stable.y * stabilization + tracked.y * tracking) * bounds.height * scale)
                    if let angle = motion.rotation ?? clip.freeRotation, angle != 0 {
                        let center = CGPoint(x: bounds.midX, y: bounds.midY).applying(transform)
                        transform = transform
                            .concatenating(CGAffineTransform(translationX: -center.x, y: -center.y))
                            .concatenating(CGAffineTransform(rotationAngle: angle * .pi / 180))
                            .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
                    }
                    let original = image.transformed(by: transform)
                    var rasterTransform = transform
                    if layer.aiStrength > 0, let model = layer.aiModel {
                        do {
                            let began = ProcessInfo.processInfo.systemUptime
                            let processor = needsCPU ? self.softwareResolution : self.acceleratedResolution
                            image = try processor.apply(image, model: model, clip: clip.id, time: request.compositionTime.seconds,
                                                                   strength: layer.aiStrength, fast: layer.aiFastProcessing) {
                                started != self.currentGeneration() || instruction.cancellation?.isCancelled == true
                            }
                            let raster = image.extent
                            guard raster.width.isFinite, raster.height.isFinite, raster.width > 0, raster.height > 0 else {
                                throw EditError.message("Модель вернула пустой выходной кадр.")
                            }
                            rasterTransform = SuperResolution.mapping(from: raster, to: bounds).concatenating(transform)
                            instruction.audit?.inferred(clip: clip, model: model, dimensions: raster.size,
                                                        elapsedSeconds: ProcessInfo.processInfo.systemUptime - began)
                            if instruction.audit != nil { frameSources.append("AI:" + model.auditIdentity) }
                            #if DEBUG
                            if let marker = instruction.audit?.markerTime, timelineTime(marker) == timelineTime(compositionTime) {
                                let rect = CGRect(x: raster.midX - raster.width * 0.13, y: raster.midY - raster.height * 0.13,
                                                  width: raster.width * 0.26, height: raster.height * 0.26)
                                image = CIImage(color: CIColor(red: 0.06, green: 1, blue: 0.06)).cropped(to: rect).composited(over: image)
                                frameSources.append("DEBUG-marker")
                            }
                            #endif
                        } catch is CancellationError {
                            request.finishCancelledRequest()
                            return
                        } catch {
                            instruction.audit?.note("AI error clip=\(clip.id) model=\(model.auditIdentity): \(error.localizedDescription)")
                            request.finish(with: EditError.message("«\(clip.name)» · \(model.rawValue). \(error.localizedDescription)"))
                            return
                        }
                    }
                    if instruction.audit != nil && (layer.aiModel == nil || layer.aiStrength <= 0) { frameSources.append("resample") }
                    if clip.isolatePerson == true {
                        do { image = try self.isolatePerson(image, backgroundSafe: needsCPU) }
                        catch {
                            request.finish(with: error)
                            return
                        }
                    }
                    image = image.transformed(by: rasterTransform)
                    if instruction.comparison && layer.aiModel != nil && layer.aiStrength > 0 {
                        let processed = instruction.comparisonSplit?.processedRegion(in: canvas)
                            ?? CGRect(x: canvas.midX, y: canvas.minY, width: canvas.width / 2, height: canvas.height)
                        if processed.width == 0 {
                            image = original
                        } else if processed.width < canvas.width {
                            image = image.cropped(to: processed).composited(over: original)
                        }
                    }
                    let strength = clip.enhancement
                    if strength > 0 {
                        image = image.clampedToExtent()
                            .applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.035 * strength, "inputSharpness": 0.25])
                            .applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": 0.35 * strength])
                            .cropped(to: image.extent)
                    }
                    let exposure = clip.exposure ?? 0
                    if exposure != 0 {
                        image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposure])
                    }
                    let contrast = clip.contrast ?? 1
                    let saturation = clip.saturation ?? 1
                    if contrast != 1 || saturation != 1 {
                        image = image.applyingFilter("CIColorControls", parameters: [
                            kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation
                        ])
                    }
                    let temperature = clip.whiteTemperature ?? 0
                    let tint = clip.tint ?? 0
                    if temperature != 0 || tint != 0 {
                        image = image.applyingFilter("CITemperatureAndTint", parameters: [
                            "inputNeutral": CIVector(x: 6500, y: 0),
                            "inputTargetNeutral": CIVector(x: 6500 + temperature, y: tint)
                        ])
                    }
                    let shadows = clip.shadows ?? 0
                    let highlights = clip.highlights ?? 1
                    if shadows != 0 || highlights != 1 {
                        image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                            "inputShadowAmount": shadows, "inputHighlightAmount": highlights
                        ])
                    }
                    image = self.applyLook(clip, image: image, canvas: canvas)
                    if let preset = clip.colorPreset {
                        image = MaterialRenderer.color(preset, strength: clip.colorIntensity ?? 0.65, image: image)
                    }
                    if let effect = clip.videoEffect, sourceTime >= effect.sourceStart, sourceTime < effect.sourceEnd {
                        image = MaterialRenderer.effect(effect.material, strength: effect.strength(at: sourceTime),
                                                        image: image, time: sourceTime)
                    }
                    if let key = clip.chromaColor, let kernel = self.chromaKernel,
                       let keyed = kernel.apply(extent: image.extent,
                           arguments: [image, key == .blue ? 1.0 : 0.0, clip.chromaStrength ?? 0.5]) {
                        image = keyed
                    }
                    if instruction.profile.convertsSDRToHDR && layer.sourceColor == .sdr {
                        guard let expanded = self.sdrToHDRKernel?.apply(extent: image.extent, arguments: [image]) else {
                            request.finish(with: EditError.message("Не удалось преобразовать кадр SDR в HDR."))
                            return
                        }
                        image = expanded
                    }
                    if let mask = clip.mask { image = self.applyMask(mask, image: image, canvas: canvas) }
                    var alpha = motion.opacity
                    if clip.fade > 0 {
                        alpha *= max(0, min(1, min(elapsed, clip.length - elapsed) / clip.fade))
                    }
                    let transitioning = layer.dissolve > 0 && elapsed < layer.dissolve
                    image = image.applyingFilter("CIColorMatrix", parameters: [
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)
                    ])
                    let visible = image.cropped(to: canvas)
                    if transitioning {
                        frame = MaterialRenderer.transition(layer.transitionIn, direction: layer.direction,
                                                            progress: elapsed / layer.dissolve, outgoing: frame,
                                                            incoming: visible, canvas: canvas)
                        continue
                    }
                    switch clip.blend ?? .normal {
                    case .normal: frame = visible.composited(over: frame)
                    case .screen: frame = visible.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: frame])
                    case .multiply: frame = visible.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: frame])
                    case .overlay: frame = visible.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: frame])
                    case .softLight: frame = visible.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: frame])
                    case .darken: frame = visible.applyingFilter("CIDarkenBlendMode", parameters: [kCIInputBackgroundImageKey: frame])
                    case .lighten: frame = visible.applyingFilter("CILightenBlendMode", parameters: [kCIInputBackgroundImageKey: frame])
                    }
                }
                for effect in instruction.effects where compositionTime >= effect.start && compositionTime < effect.end {
                    frame = MaterialRenderer.effect(effect.material, strength: effect.strength(at: compositionTime),
                                                    image: frame.cropped(to: canvas), time: compositionTime)
                }
                if instruction.sharpness > 0 {
                    // Keep the affected detail size proportional to the displayed frame.
                    let scale = Double(min(canvas.width, canvas.height)) / 1080
                    let radius = max(0.75, (2 + 2 * instruction.sharpness) * scale)
                    frame = frame.cropped(to: outputBounds).clampedToExtent()
                        .applyingFilter("CIUnsharpMask", parameters: [
                            kCIInputRadiusKey: radius,
                            kCIInputIntensityKey: instruction.sharpness
                        ]).cropped(to: outputBounds)
                }
                for cue in instruction.captions where compositionTime >= cue.range.lowerBound && compositionTime < cue.range.upperBound {
                    let caption = cue.caption
                    let bitmap = TitleArtwork.image(caption, canvas: canvas.size, word: cue.word(at: compositionTime))
                    if let cgImage = bitmap.cgImage {
                        let rect = TitleArtwork.frame(caption, artwork: bitmap.size, canvas: canvas.size)
                        let age = compositionTime - cue.range.lowerBound
                        let length = cue.range.upperBound - cue.range.lowerBound
                        let motion = caption.appearance(elapsed: age, duration: length)
                        let painted = TitleArtwork.animated(bitmap, motion: motion)
                        let title = CIImage(cgImage: painted.cgImage ?? cgImage).transformed(by: CGAffineTransform(
                            translationX: canvas.minX + rect.minX, y: canvas.maxY - rect.maxY))
                        let center = title.extent
                        let scale = motion.scale * (caption.canvasScale ?? 1)
                        let angle = -((caption.canvasRotation ?? 0) + motion.degrees) * .pi / 180
                        let transform = CGAffineTransform(translationX: -center.midX, y: -center.midY)
                            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                            .concatenating(CGAffineTransform(rotationAngle: angle))
                            .concatenating(CGAffineTransform(translationX: center.midX + motion.x * canvas.width,
                                                             y: center.midY + motion.offset * canvas.height))
                        let revealed = motion.reveal >= 1 ? title : title.cropped(to: CGRect(
                            x: center.minX, y: center.minY, width: center.width * motion.reveal, height: center.height))
                        let moved = revealed.transformed(by: transform).cropped(to: canvas)
                        let alpha = motion.opacity * (caption.titleOpacity ?? 1)
                        frame = moved.applyingFilter("CIColorMatrix", parameters: [
                            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)
                        ]).composited(over: frame)
                    }
                }
                CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, instruction.color.primaries as CFString, .shouldPropagate)
                CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, instruction.color.transfer as CFString, .shouldPropagate)
                CVBufferSetAttachment(output, kCVImageBufferYCbCrMatrixKey, instruction.color.matrix as CFString, .shouldPropagate)
                let context = needsCPU ? self.softwareContext : self.context
                context.render(frame.cropped(to: outputBounds), to: output, bounds: outputBounds, colorSpace: instruction.color.space)
                if started == self.currentGeneration() && instruction.cancellation?.isCancelled != true {
                    instruction.audit?.composed(at: compositionTime, sources: frameSources)
                    request.finish(withComposedVideoFrame: output)
                }
                else { request.finishCancelledRequest() }
            }
        }
    }

    private func isolatePerson(_ image: CIImage, backgroundSafe: Bool) throws -> CIImage {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        request.usesCPUOnly = backgroundSafe
        let bounds = image.extent
        let origin = image.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        try VNImageRequestHandler(ciImage: origin, options: [:]).perform([request])
        guard let buffer = request.results?.first?.pixelBuffer else { return image }
        let matte = CIImage(cvPixelBuffer: buffer)
        let mask = matte.transformed(by: CGAffineTransform(a: bounds.width / matte.extent.width, b: 0, c: 0,
                                                           d: bounds.height / matte.extent.height,
                                                           tx: bounds.minX, ty: bounds.minY))
        return image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: bounds), kCIInputMaskImageKey: mask
        ]).cropped(to: bounds)
    }

    private func applyLook(_ clip: Clip, image: CIImage, canvas: CGRect) -> CIImage {
        let strength = clip.lookStrength ?? 0.65
        let output: CIImage
        switch clip.look ?? .original {
        case .original: return image
        case .mono:
            output = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        case .warm, .cool:
            let temperature = clip.look == .warm ? 4700.0 : 8600.0
            output = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: temperature, y: 0)
            ])
        case .vignette:
            output = image.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: 1.6, kCIInputRadiusKey: 1.5])
        case .soft:
            output = image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [
                kCIInputRadiusKey: max(2, canvas.width * 0.011)
            ]).cropped(to: image.extent)
        case .pixel:
            output = image.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: max(4, canvas.width * 0.018)])
        }
        return image.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: output, kCIInputTimeKey: strength
        ]).cropped(to: image.extent)
    }

    private func applyMask(_ mask: ClipMask, image: CIImage, canvas: CGRect) -> CIImage {
        let center = CGPoint(x: canvas.midX + mask.x * canvas.width, y: canvas.midY + mask.y * canvas.height)
        let width = max(1, canvas.width * mask.width)
        let height = max(1, canvas.height * mask.height)
        let bounds = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        let white = CIImage(color: .white)
        let black = CIImage(color: .black)
        let shape: CIImage
        switch mask.shape {
        case .ellipse:
            shape = white.applyingFilter("CIRadialGradient", parameters: [
                kCIInputCenterKey: CIVector(x: 0, y: 0), "inputRadius0": 0.98, "inputRadius1": 1.0,
                "inputColor0": CIColor.white, "inputColor1": CIColor.black
            ]).transformed(by: CGAffineTransform(a: width / 2, b: 0, c: 0, d: height / 2, tx: center.x, ty: center.y))
        case .rectangle:
            shape = white.cropped(to: bounds).composited(over: black)
        case .split:
            let radius = hypot(canvas.width, canvas.height) * 2
            shape = white.cropped(to: CGRect(x: center.x - radius, y: center.y, width: radius * 2,
                                             height: radius)).composited(over: black)
        }
        let radians = (mask.angle ?? 0) * .pi / 180
        let rotation = CGAffineTransform(translationX: -center.x, y: -center.y)
            .concatenating(CGAffineTransform(rotationAngle: radians))
            .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        var matte = shape.transformed(by: rotation).cropped(to: canvas).clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: mask.feather * min(canvas.width, canvas.height)])
            .cropped(to: canvas)
        if mask.inverted { matte = matte.applyingFilter("CIColorInvert") }
        if let amount = mask.blurAmount {
            let radius = max(0, amount) * min(canvas.width, canvas.height) * 0.045
            let blurred = image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            return blurred.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: matte
            ]).cropped(to: canvas)
        }
        return image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: canvas), kCIInputMaskImageKey: matte
        ]).cropped(to: canvas)
    }

}

enum TitleArtwork {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    static func image(_ caption: Caption, canvas: CGSize, word: CaptionWord? = nil) -> UIImage {
        let template = ExpandedTitleCatalog.template(for: caption)
        let fields = template?.fields ?? []
        let fieldValues = template.map { material in fields.map { caption.titleField($0, in: material) } } ?? []
        let content: [String] = [caption.text, String(caption.size), String(caption.outline), String(caption.serif)] + fieldValues
        let styleNames: [String] = [caption.typeface?.rawValue ?? "", caption.weight?.rawValue ?? "",
                                    caption.palette?.rawValue ?? "", caption.titleEffect?.rawValue ?? "",
                                    caption.alignment?.rawValue ?? ""]
        let layout: [String] = [String(caption.backdrop == true), String(Double(canvas.width)), String(Double(canvas.height))]
        let variant = [caption.fontFamily?.rawValue ?? "", String(word?.location ?? -1), String(word?.length ?? 0),
                       caption.titleMaterialID ?? "", caption.titleTemplateID ?? "", caption.titleBubbleID ?? "",
                       caption.titleSecondaryText ?? ""]
        let key = String(reflecting: content + styleNames + layout + variant) as NSString
        if let bitmap = cache.object(forKey: key) { return bitmap }
        let style = NSMutableParagraphStyle()
        switch caption.alignment ?? .center {
        case .left: style.alignment = .left
        case .center: style.alignment = .center
        case .right: style.alignment = .right
        }
        let size = caption.size * canvas.width / 1080
        let weight: UIFont.Weight
        switch caption.weight ?? .semibold {
        case .regular: weight = .regular
        case .semibold: weight = .semibold
        case .bold: weight = .bold
        }
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        let design: UIFontDescriptor.SystemDesign
        switch caption.typeface ?? (caption.serif ? .serif : .system) {
        case .system: design = .default
        case .serif: design = .serif
        case .rounded: design = .rounded
        case .mono: design = .monospaced
        }
        let system = base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? base
        let font = (caption.fontFamily ?? template?.face)?.font(size: size, weight: caption.weight ?? .semibold) ?? system
        let color: UIColor
        switch caption.palette ?? .white {
        case .white: color = .white
        case .yellow: color = .systemYellow
        case .lime: color = UIColor(red: 0.79, green: 0.99, blue: 0.39, alpha: 1)
        case .pink: color = .systemPink
        case .blue: color = .systemCyan
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .strokeColor: UIColor.black,
            .strokeWidth: -caption.outline, .paragraphStyle: style
        ]
        switch caption.titleEffect ?? .none {
        case .none: break
        case .outline:
            attributes[.strokeColor] = color
            attributes[.strokeWidth] = max(2, caption.outline)
        case .shadow, .glow:
            let shadow = NSShadow()
            let glow = caption.titleEffect == .glow
            shadow.shadowColor = glow ? color : UIColor.black.withAlphaComponent(0.9)
            shadow.shadowBlurRadius = size * (glow ? 0.21 : 0.15)
            shadow.shadowOffset = glow ? .zero : CGSize(width: size * 0.06, height: size * 0.08)
            attributes[.shadow] = shadow
        }
        let treatment = ExpandedTitleCatalog.treatment(for: caption)
        if let treatment {
            let ink = TitleTreatment.color(treatment.ink)
            let accent = TitleTreatment.color(treatment.accent)
            attributes[.foregroundColor] = ink
            attributes[.strokeWidth] = 0
            switch treatment.surface {
            case .outline, .faintOutline, .distressedOutline:
                attributes[.strokeColor] = accent
                attributes[.strokeWidth] = 0.8 + treatment.intensity * 4
                if treatment.surface == .faintOutline { attributes[.strokeWidth] = 0.8 }
            case .doubleOutline:
                attributes[.strokeColor] = accent
                attributes[.strokeWidth] = -(2.5 + treatment.intensity * 4)
            case .shadow:
                attributes[.shadow] = textShadow(.black, blur: size * (0.09 + 0.18 * treatment.intensity),
                                                 offset: CGSize(width: size * 0.12 * treatment.intensity,
                                                                height: size * 0.14 * treatment.intensity))
            case .glow, .neon, .electric:
                attributes[.shadow] = textShadow(accent, blur: size * (0.16 + 0.32 * treatment.intensity))
                if treatment.surface == .neon || treatment.surface == .electric {
                    attributes[.strokeColor] = UIColor.white.withAlphaComponent(0.94)
                    attributes[.strokeWidth] = -(1.2 + treatment.intensity * 3)
                }
            case .metal:
                attributes[.foregroundColor] = metallicInk(ink, accent: accent, size: size)
                attributes[.shadow] = textShadow(accent, blur: size * treatment.intensity * 0.08,
                                                 offset: CGSize(width: 0, height: size * 0.055))
            default: break
            }
        }
        var primaryAttributes = attributes
        if let rgb = template?.primaryFieldBackground { primaryAttributes[.backgroundColor] = TitleTreatment.color(rgb) }
        if let rgb = template?.primaryFieldInk, caption.titleMaterialID == nil { primaryAttributes[.foregroundColor] = TitleTreatment.color(rgb) }
        let text = NSMutableAttributedString(string: caption.text, attributes: primaryAttributes)
        if let word, NSMaxRange(word.range) <= text.length {
            text.addAttribute(.foregroundColor, value: UIColor(red: 0.79, green: 0.99, blue: 0.39, alpha: 1), range: word.range)
        }
        for (field, value) in zip(fields, fieldValues) where !value.isEmpty {
            var fieldStyle = attributes
            fieldStyle[.font] = font.withSize(size * field.scale)
            if let rgb = field.background { fieldStyle[.backgroundColor] = TitleTreatment.color(rgb) }
            if let rgb = field.ink, caption.titleMaterialID == nil { fieldStyle[.foregroundColor] = TitleTreatment.color(rgb) }
            text.append(NSAttributedString(string: "\n", attributes: attributes))
            text.append(NSAttributedString(string: value, attributes: fieldStyle))
        }
        let ornament: CGFloat = treatment.map { [.neon, .glow, .electric, .flame, .burst, .drips].contains($0.surface) ? 0.48 : 0 } ?? 0
        let padding = max(canvas.width * 20 / 1080, treatment == nil ? 0 : size * (0.48 + ornament))
        let top = padding * 0.2 + size * ornament * 0.46
        let verticalPadding = max(canvas.width * 12 / 1080, size * (0.32 + ornament))
        let maxWidth = canvas.width * 0.9
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let textWidth = max(1, maxWidth - padding)
        let measureBounds = CGSize(width: textWidth, height: .greatestFiniteMagnitude)
        let maxTextHeight = max(1, canvas.height * 0.55 - verticalPadding)
        var measure = text.boundingRect(with: measureBounds, options: options, context: nil)
        if fieldValues.contains(where: { !$0.isEmpty }), measure.height > maxTextHeight {
            let fonts: [(NSRange, UIFont)] = {
                var runs: [(NSRange, UIFont)] = []
                text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                    if let font = value as? UIFont { runs.append((range, font)) }
                }
                return runs
            }()
            var low: CGFloat = 0
            var high: CGFloat = 1
            for _ in 0..<10 {
                let scale = (low + high) / 2
                for (range, font) in fonts { text.addAttribute(.font, value: font.withSize(max(1, font.pointSize * scale)), range: range) }
                if text.boundingRect(with: measureBounds, options: options, context: nil).height <= maxTextHeight {
                    low = scale
                } else {
                    high = scale
                }
            }
            for (range, font) in fonts { text.addAttribute(.font, value: font.withSize(max(1, font.pointSize * low)), range: range) }
            measure = text.boundingRect(with: measureBounds, options: options, context: nil)
        }
        let width = min(maxWidth, max(padding + 1, ceil(measure.width + padding)))
        let height = min(canvas.height * 0.55,
                         ceil(measure.height) + verticalPadding)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { renderer in
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            if let background = ExpandedTitleCatalog.bubble(for: caption) ?? treatment,
               [.paper, .brush, .badge, .strip, .tape, .grain, .hatch, .burst, .flame].contains(background.surface) {
                drawTreatment(background, in: bounds, context: renderer.cgContext)
            } else if caption.backdrop == true {
                UIColor.black.withAlphaComponent(0.65).setFill()
                UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height),
                             cornerRadius: padding * 0.6).fill()
            }
            let textBounds = CGRect(x: padding / 2, y: top, width: width - padding, height: height - top)
            if let treatment {
                drawDetails(treatment, in: bounds)
                if treatment.surface == .doubleOutline {
                    let outer = NSMutableAttributedString(attributedString: text)
                    let range = NSRange(location: 0, length: outer.length)
                    outer.removeAttribute(.backgroundColor, range: range)
                    outer.addAttributes([.strokeColor: UIColor.white,
                                         .strokeWidth: 7 + treatment.intensity * 5], range: range)
                    outer.draw(with: textBounds, options: options, context: nil)
                }
            }
            text.draw(with: textBounds, options: options, context: nil)
        }
        cache.setObject(bitmap, forKey: key, cost: Int(bitmap.size.width * bitmap.size.height) * 4)
        return bitmap
    }

    static func animated(_ bitmap: UIImage, motion: TextMotion) -> UIImage {
        guard let detail = motion.detail, detail.strength > 0.01,
              bitmap.size.width >= 1, bitmap.size.height >= 1 else { return bitmap }
        let size = bitmap.size
        let w = size.width
        let h = size.height
        let t = CGFloat(detail.progress)
        let strength = CGFloat(detail.strength)
        let color = TitleTreatment.color(detail.color)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            let bounds = CGRect(origin: .zero, size: size)
            switch detail.kind {
            case .particles, .smoke, .flame:
                let smoke = detail.kind == .smoke
                let flame = detail.kind == .flame
                let origin = flame ? 0.82 : 0.55
                for index in 0..<24 {
                    let seed = CGFloat((index * 37) % 97) / 97
                    let phase = (t + CGFloat(index % 5) * 0.13).truncatingRemainder(dividingBy: 1)
                    let radius = h * (smoke ? 0.08 + seed * 0.14 : 0.014 + seed * 0.045)
                    let x = w * ((seed + (smoke ? t * 0.43 : t * 0.08)).truncatingRemainder(dividingBy: 1))
                    let y = h * (origin - phase * (flame ? 0.56 : 0.32))
                    let ink = flame && index.isMultiple(of: 3) ? TitleTreatment.color(0xffda73) : color
                    context.setShadow(offset: .zero, blur: radius * 2, color: ink.cgColor)
                    ink.withAlphaComponent(strength * (1 - phase) * (smoke ? 0.21 : 0.85)).setFill()
                    let length = flame ? radius * 3.8 : radius * 2
                    UIBezierPath(ovalIn: CGRect(x: x, y: y, width: radius * 2, height: length)).fill()
                }
                context.setShadow(offset: .zero, blur: 0, color: nil)
            case .wires:
                let path = UIBezierPath()
                for row in 0..<5 {
                    for point in 0...22 {
                        let u = CGFloat(point) / 22
                        let wave = sin(u * 15 + CGFloat(row) * 0.8 - t * 12)
                        let y = h * (0.50 + wave * (0.06 + t * 0.12))
                        let p = CGPoint(x: w * u, y: y)
                        if point == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                }
                color.withAlphaComponent(strength * 0.86).setStroke()
                path.lineWidth = max(1, h * 0.019)
                path.stroke()
            case .echoes, .chromatic, .split:
                let copies = detail.kind == .echoes ? 7 : 2
                for copy in 0..<copies {
                    let side: CGFloat = copy.isMultiple(of: 2) ? -1 : 1
                    let x = side * w * (1 - t) * (0.035 + CGFloat(copy) * 0.028)
                    let y = side * h * (1 - t) * (0.04 + CGFloat(copy) * 0.04)
                    context.saveGState()
                    if detail.kind == .split {
                        context.clip(to: CGRect(x: copy == 0 ? 0 : w / 2, y: 0, width: w / 2, height: h))
                    }
                    let echo = detail.kind == .chromatic && copy == 1 ? TitleTreatment.color(0x5ee8ff) : color
                    bitmap.withTintColor(echo, renderingMode: .alwaysOriginal)
                        .draw(in: bounds.offsetBy(dx: x, dy: y), blendMode: .normal, alpha: strength * 0.52)
                    context.restoreGState()
                }
            case .cursor, .flare:
                let x = w * (0.08 + 0.84 * t)
                let radius = h * (detail.kind == .cursor ? 0.025 : 0.24)
                context.setShadow(offset: .zero, blur: h * 0.13, color: color.cgColor)
                color.withAlphaComponent(strength * 0.84).setFill()
                let rect = CGRect(x: x - radius / 2, y: h * 0.21, width: max(1, radius), height: h * 0.56)
                UIBezierPath(roundedRect: rect, cornerRadius: radius / 2).fill()
                context.setShadow(offset: .zero, blur: 0, color: nil)
            }
            bitmap.draw(in: bounds)
        }
    }

    private static func textShadow(_ color: UIColor, blur: CGFloat, offset: CGSize = .zero) -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = color
        shadow.shadowBlurRadius = blur
        shadow.shadowOffset = offset
        return shadow
    }

    private static func metallicInk(_ ink: UIColor, accent: UIColor, size: CGFloat) -> UIColor {
        let tileSize = CGSize(width: 4, height: max(4, size))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let tile = UIGraphicsImageRenderer(size: tileSize, format: format).image { renderer in
            let colors = [accent.cgColor, ink.cgColor, UIColor.white.cgColor, accent.cgColor, ink.cgColor]
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                            locations: [0, 0.33, 0.48, 0.62, 1]) else { return }
            renderer.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: tileSize.height), options: [])
        }
        return UIColor(patternImage: tile)
    }

    private static func drawDetails(_ style: TitleTreatment, in bounds: CGRect) {
        let h = bounds.height
        let w = bounds.width
        switch style.surface {
        case .electric:
            let arc = UIBezierPath()
            let bands: [CGFloat] = [0.23, 0.76]
            for band in bands {
                arc.move(to: CGPoint(x: w * 0.07, y: h * band))
                for step in 1...14 {
                    let jitter = CGFloat((step * 19) % 7 - 3) * h * 0.023
                    arc.addLine(to: CGPoint(x: w * (0.07 + CGFloat(step) * 0.061), y: h * band + jitter))
                }
            }
            arc.lineCapStyle = .round
            arc.lineWidth = max(1, h * 0.016)
            TitleTreatment.color(style.accent).withAlphaComponent(0.75).setStroke()
            arc.stroke()
        case .drips:
            TitleTreatment.color(style.accent).withAlphaComponent(0.86).setFill()
            for index in 0..<12 {
                let x = w * CGFloat(index + 2) / 16
                let length = h * CGFloat(3 + (index * 7) % 9) / 56
                let width = max(1, h * 0.028)
                let rect = CGRect(x: x, y: h * 0.69, width: width, height: length)
                UIBezierPath(roundedRect: rect, cornerRadius: width / 2).fill()
            }
        case .distressedOutline:
            TitleTreatment.color(style.accent).withAlphaComponent(0.5).setFill()
            for index in 0..<54 {
                let x = w * CGFloat((index * 47) % 97) / 97
                let y = h * CGFloat(10 + (index * 61) % 78) / 100
                UIBezierPath(rect: CGRect(x: x, y: y, width: max(1, h * 0.023), height: max(1, h * 0.015))).fill()
            }
        default: break
        }
    }

    private static func drawTreatment(_ style: TitleTreatment, in bounds: CGRect, context: CGContext) {
        let fill = TitleTreatment.color(style.accent)
        let w = bounds.width
        let h = bounds.height
        fill.setFill()
        switch style.surface {
        case .tape:
            let path = UIBezierPath()
            path.move(to: CGPoint(x: w * 0.02, y: h * 0.19))
            path.addLine(to: CGPoint(x: w * 0.96, y: h * 0.07))
            path.addLine(to: CGPoint(x: w * 0.99, y: h * 0.81))
            path.addLine(to: CGPoint(x: w * 0.04, y: h * 0.96))
            path.close()
            path.fill()
            return
        case .burst:
            let path = UIBezierPath()
            for index in 0..<36 {
                let theta = Double(index) * .pi / 18
                let radius = index.isMultiple(of: 2) ? 0.49 : 0.36
                let point = CGPoint(x: w * (0.5 + cos(theta) * radius), y: h * (0.5 + sin(theta) * radius))
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.close()
            path.fill()
            return
        case .flame:
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 0, y: h * 0.85))
            for index in 0..<12 {
                let x = w * CGFloat(index) / 12
                let step = w / 12
                let tip = h * (0.08 + CGFloat((index * 13) % 7) * 0.065)
                path.addQuadCurve(to: CGPoint(x: x + step * 0.56, y: tip),
                                  controlPoint: CGPoint(x: x, y: h * 0.24))
                path.addQuadCurve(to: CGPoint(x: x + step, y: h * 0.65),
                                  controlPoint: CGPoint(x: x + step * 0.93, y: h * 0.33))
            }
            path.addQuadCurve(to: CGPoint(x: 0, y: h * 0.85), controlPoint: CGPoint(x: w * 0.52, y: h * 1.16))
            path.close()
            context.saveGState()
            path.addClip()
            let colors = [TitleTreatment.color(0xea2434).cgColor, fill.cgColor, TitleTreatment.color(0xffda49).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                         locations: [0, 0.43, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: h), options: [])
            } else {
                path.fill()
            }
            context.restoreGState()
            return
        default: break
        }
        if [.brush, .grain, .hatch].contains(style.surface) {
            let path = UIBezierPath()
            let step = bounds.width / 12
            path.move(to: CGPoint(x: 0, y: bounds.height * 0.18))
            for index in 1...12 {
                let ripple = Double((index * 7) % 5) * 0.025 * style.intensity
                path.addLine(to: CGPoint(x: CGFloat(index) * step, y: bounds.height * ripple))
            }
            path.addLine(to: CGPoint(x: bounds.width, y: bounds.height * 0.82))
            for index in (0..<12).reversed() {
                let ripple = Double((index * 3) % 7) * 0.018 * style.intensity
                path.addLine(to: CGPoint(x: CGFloat(index) * step, y: bounds.height * (1 - ripple)))
            }
            path.close()
            path.fill()
            if style.surface == .grain || style.surface == .hatch {
                context.saveGState()
                path.addClip()
                UIColor.black.withAlphaComponent(style.surface == .hatch ? 0.52 : 0.22).setFill()
                let count = style.surface == .hatch ? 31 : 112
                for index in 0..<count {
                    let x = w * CGFloat((index * 73) % 113) / 113
                    let y = h * CGFloat((index * 43) % 107) / 107
                    let width = style.surface == .hatch ? w * 0.64 : h * CGFloat(1 + index % 4) * 0.017
                    UIBezierPath(rect: CGRect(x: x, y: y, width: width, height: max(1, h * 0.016))).fill()
                }
                context.restoreGState()
            }
        } else {
            let radius = style.surface == .badge ? bounds.height * 0.28 : bounds.height * (style.surface == .paper ? 0.08 : 0.04)
            UIBezierPath(roundedRect: bounds, cornerRadius: radius).fill()
            if style.surface == .paper {
                UIColor.white.withAlphaComponent(0.17).setFill()
                for index in 0..<38 {
                    let x = Double((index * 79) % 101) / 101 * bounds.width
                    let y = Double((index * 37) % 53) / 53 * bounds.height
                    UIBezierPath(ovalIn: CGRect(x: x, y: y, width: bounds.height * 0.035, height: bounds.height * 0.025)).fill()
                }
            }
        }
    }

    // Top-left coordinates for both the editing surface and the exported frame.
    static func frame(_ caption: Caption, artwork: CGSize, canvas: CGSize,
                      position: TitleCanvasPosition? = nil) -> CGRect {
        let x: CGFloat
        let y: CGFloat
        if let position = position ?? caption.canvasPosition {
            x = canvas.width * position.x - artwork.width / 2
            y = canvas.height * position.y - artwork.height / 2
        } else {
            switch caption.alignment ?? .center {
            case .left: x = canvas.width * 0.05
            case .center: x = (canvas.width - artwork.width) / 2
            case .right: x = canvas.width * 0.95 - artwork.width
            }
            y = canvas.height * (1 - caption.height) - artwork.height
        }
        return CGRect(x: max(0, min(canvas.width - artwork.width, x)),
                      y: max(0, min(canvas.height - artwork.height, y)),
                      width: artwork.width, height: artwork.height)
    }
}

class Main10Compositor: FrameCompositor, @unchecked Sendable {
    override var pixelFormat: OSType { kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange }
}

final class HDRCompositor: Main10Compositor, @unchecked Sendable {
    override var supportsHDRSourceFrames: Bool { true }
}

// Optional per-job trace. The encoder records the actual frame it receives, keyed by PTS.
final class UpscaleAudit: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    private var origins: [Int64: [String]] = [:]
    private var counts: [String: Int] = [:]
    private var elapsed: [String: Double] = [:]
    let captureFrame: ((CMSampleBuffer) -> Void)?
    #if DEBUG
    let markerTime: Double?
    let traceOpticalFlow: Bool

    init(markerTime: Double? = nil, traceOpticalFlow: Bool = false, captureFrame: ((CMSampleBuffer) -> Void)? = nil) {
        self.markerTime = markerTime
        self.traceOpticalFlow = traceOpticalFlow
        self.captureFrame = captureFrame
    }
    #else
    init() { captureFrame = nil }
    #endif

    func note(_ text: String) {
        lock.lock()
        events.append(text)
        lock.unlock()
    }

    func composed(at time: Double, sources: [String]) {
        lock.lock()
        origins[timelineTime(time).value] = sources
        lock.unlock()
    }

    func inferred(clip: Clip, model: UpscaleModel, dimensions: CGSize, elapsedSeconds: Double) {
        lock.lock()
        let key = "\(clip.id) \(model.auditIdentity)"
        if counts[key] == nil {
            events.append("modelOutput clip=\(clip.name) model=\(model.auditIdentity) raster=\(Int(dimensions.width))x\(Int(dimensions.height))")
        }
        counts[key, default: 0] += 1
        elapsed[key, default: 0] += elapsedSeconds
        lock.unlock()
    }

    func appended(_ buffer: CMSampleBuffer) {
        let ts = buffer.presentationTimeStamp.seconds
        lock.lock()
        let sources = origins.removeValue(forKey: timelineTime(ts).value) ?? ["unattributed"]
        events.append("encoder pts=\(String(format: "%.6f", ts)) source=\(sources.joined(separator: ","))")
        lock.unlock()
        captureFrame?(buffer)
    }

    var report: String {
        lock.lock()
        defer { lock.unlock() }
        let totals = counts.keys.sorted().map {
            "inference model=\($0) frames=\(counts[$0, default: 0]) seconds=\(elapsed[$0, default: 0])"
        }
        return (events + totals).joined(separator: "\n") + "\n"
    }
}

struct UpscaleDecision {
    var model: UpscaleModel?
    var error: String?
    var note: String?
}

struct RenderPlan {
    let asset: AVMutableComposition
    let video: AVMutableVideoComposition
    let audio: AVMutableAudioMix
    let profile: OutputProfile
    let color: VideoColor
    let bitrate: Int
    let duration: CMTime
    let cancellation: ExportCancellation?

    var audit: UpscaleAudit? = nil

    var usesAppleUpscale: Bool {
        video.instructions.contains { instruction in
            (instruction as? FrameInstruction)?.layers.contains { $0.aiModel == .apple } == true
        }
    }

    private static func needsUpscale(_ size: CGSize, canvas: CGSize, profile: OutputProfile) -> Bool {
        let output = profile.dimensions(canvas: canvas)
        let fit = min(output.width / canvas.width, output.height / canvas.height)
        let projectWidth = canvas.width * fit
        let projectHeight = canvas.height * fit
        return min(projectWidth / size.width, projectHeight / size.height) > 1.001
    }

    static func upscaleDecision(_ project: EditProject, clip: Clip, profile: OutputProfile,
                                size: CGSize, quality: UpscaleSourceQuality? = nil,
                                modelAvailable: (UpscaleModel) -> Bool = { $0.isBundled }) -> UpscaleDecision {
        guard project.appliesAI(to: clip) else { return UpscaleDecision() }
        let configuredModel = project.requestedModel(for: clip)
        guard profile.allowsAI else {
            let reason = "Для \(configuredModel.rawValue) выберите 2K или 4K SDR либо выключите модель для этого экспорта."
            return configuredModel == .automatic
                ? UpscaleDecision(note: "Экспорт \(profile.shortLabel) с исходным видео")
                : UpscaleDecision(error: reason)
        }
        guard project.upscaleStrength(for: clip) > 0 else {
            return UpscaleDecision(note: "Сила ИИ 0% · обычное масштабирование")
        }
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return UpscaleDecision(error: "Не удалось определить размеры кадра.")
        }
        let shortEdge = min(size.width, size.height)
        let longEdge = max(size.width, size.height)
        if configuredModel == .automatic {
            guard needsUpscale(size, canvas: project.canvasSize, profile: profile) else {
                return UpscaleDecision(note: "Авто · разрешения исходника достаточно. Для улучшения деталей выберите модель вручную.")
            }
            guard (360...1200).contains(shortEdge) else {
                return UpscaleDecision(note: "Авто · для исходника \(Int(size.width))×\(Int(size.height)) применяется обычное масштабирование.")
            }
        } else if configuredModel != .apple {
            guard shortEdge >= 360, longEdge <= 4096, size.width * size.height <= 4096 * 2160 else {
                return UpscaleDecision(error: "Локальная модель поддерживает исходники с короткой стороной от 360 пикселей и кадром до 4K.")
            }
        }
        if configuredModel == .apple {
            #if targetEnvironment(simulator)
            return UpscaleDecision(error: "Системная модель недоступна в iOS Simulator.")
            #else
            guard #available(iOS 26.0, *),
                  let setup = AppleVideoUpscale.configuration(width: Int(size.width), height: Int(size.height)) else {
                return UpscaleDecision(error: "Недоступна · устройство или размеры кадра не поддерживаются.")
            }
            switch setup.configurationModelStatus {
            case .downloadRequired: return UpscaleDecision(error: "Нужно загрузить системную модель.")
            case .downloading: return UpscaleDecision(error: "Подготавливается системная модель.")
            case .ready: return UpscaleDecision(model: .apple)
            @unknown default: return UpscaleDecision(error: "Неизвестный статус системной модели.")
            }
            #endif
        }
        guard let model = configuredModel.resolve(shortEdge: shortEdge, quality: quality,
                                                  target2K: profile == .qhd, available: modelAvailable) else {
            if configuredModel == .automatic {
                return UpscaleDecision(note: "Локальная модель недоступна · обычное масштабирование")
            }
            return UpscaleDecision(error: configuredModel.status)
        }
        return UpscaleDecision(model: model)
    }

    static func sourceQuality(_ project: EditProject, clip: Clip, profile: OutputProfile, url: URL,
                              size: CGSize) async -> UpscaleSourceQuality? {
        let edge = min(size.width, size.height)
        guard profile.allowsAI, project.requestedModel(for: clip) == .automatic, (360...1200).contains(edge),
              needsUpscale(size, canvas: project.canvasSize, profile: profile) else { return nil }
        return await UpscaleSourceAnalysis.shared.quality(for: url, clip: clip)
    }

    static func coreImageOrientation(_ videoTransform: CGAffineTransform, size: CGSize) -> CGAffineTransform {
        // Video track metadata uses top-left coordinates; Core Image uses bottom-left coordinates.
        let bounds = CGRect(origin: .zero, size: size).applying(videoTransform)
        let sourceFlip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        let outputFlip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -bounds.minX, ty: bounds.maxY)
        return sourceFlip.concatenating(videoTransform).concatenating(outputFlip)
    }

    static func sourceSize(_ track: AVAssetTrack, rotation: Double) async throws -> CGSize {
        let size = try await track.load(.naturalSize)
        let matrix = try await track.load(.preferredTransform)
        return CGRect(origin: .zero, size: size).applying(matrix)
            .applying(CGAffineTransform(rotationAngle: rotation * .pi / 180)).integral.size
    }

    func playerItem() -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        if !video.instructions.isEmpty { item.videoComposition = video }
        item.audioMix = audio
        return item
    }

    static func make(_ project: EditProject, media: URL, comparison: Bool = false,
                     profile: OutputProfile = .compatible, preview: Bool = false,
                     interactiveTitles: Bool = false, previewProxies: [String: URL] = [:],
                     backgroundSafe: Bool = false, forceSoftware: Bool = false, cancellation: ExportCancellation? = nil,
                     comparisonSplit: ComparisonSplit? = nil, audit: UpscaleAudit? = nil,
                     previewScaleLimit: CGFloat = 1) async throws -> RenderPlan {
        let asset = AVMutableComposition()
        let video = AVMutableVideoComposition()
        let audio = AVMutableAudioMix()
        var color = profile.convertsSDRToHDR ? VideoColor.hlg : .sdr
        let sharpness = min(1, max(0, project.exportSharpness ?? 0))
        if profile.hdr && !profile.convertsSDRToHDR {
            for clip in project.primary + project.overlays where clip.kind == .video {
                let source = AVURLAsset(url: media.appendingPathComponent(clip.file))
                if let track = try await source.loadTracks(withMediaType: .video).first {
                    color = try await VideoColor.detect(track)
                    if color != .sdr { break }
                }
            }
            guard color != .sdr else { throw EditError.message("В проекте нет видео с тегами HLG или PQ. Выберите SDR.") }
        }
        if profile.hdr {
            video.customVideoCompositorClass = HDRCompositor.self
        } else if profile.main10 {
            video.customVideoCompositorClass = Main10Compositor.self
        } else {
            video.customVideoCompositorClass = FrameCompositor.self
        }
        let envelope = profile.dimensions(canvas: project.canvasSize)
        if preview && !comparison {
            video.renderSize = OutputProfile.evenDimensions(project.canvasSize, scale: min(previewScaleLimit, profile.scale))
        } else if preview && profile.ultra {
            video.renderSize = CGSize(width: envelope.width / 2, height: envelope.height / 2)
        } else {
            video.renderSize = envelope
        }
        video.frameDuration = frameDuration(project)
        video.colorPrimaries = color.primaries
        video.colorTransferFunction = color.transfer
        video.colorYCbCrMatrix = color.matrix
        var mixes: [AVAudioMixInputParameters] = []
        let speech: [(Double, Double)] = project.duckMusic == true ? project.captions.compactMap { line in
            guard line.placement == nil, let range = project.titleRange(line) else { return nil }
            return (range.lowerBound, range.upperBound)
        } : []
        func insert(_ clip: Clip, at position: Double, length: Double, primary: Bool,
                    fadeIn: Double = 0, fadeOut: Double = 0) async throws -> FrameLayer {
            let url = media.appendingPathComponent(clip.file)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw EditError.message("Не найден исходник «\(clip.name)». Укажите его повторно.")
            }
            if clip.kind == .image {
                guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
                    throw EditError.message("Изображение «\(clip.name)» не читается.")
                }
                guard primary else { return FrameLayer(track: nil, still: image, clip: clip, transform: .identity, primary: false, position: position) }
                let clockURL = try await StillClock.shared.url()
                let clock = AVURLAsset(url: clockURL)
                guard let input = try await clock.loadTracks(withMediaType: .video).first,
                      let track = asset.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw EditError.message("Не удалось создать видеодорожку для фото.")
                }
                let clockRange = try await input.load(.timeRange)
                let start = timelineTime(position)
                try track.insertTimeRange(clockRange, of: input, at: start)
                track.scaleTimeRange(CMTimeRange(start: start, duration: clockRange.duration), toDuration: timelineTime(length))
                return FrameLayer(track: track.trackID, still: image, clip: clip, transform: .identity, primary: true,
                                  position: position, dissolve: fadeIn)
            }
            let source = AVURLAsset(url: url)
            let start = timelineTime(position)
            let sourceEnd = clip.sourceTime(at: length)
            func place(_ input: AVAssetTrack, in track: AVMutableCompositionTrack,
                       sourceAdvance: Double = 0) async throws -> Bool {
                let limits = try await input.load(.timeRange)
                let end = sourceAdvance == 0 ? sourceEnd : min(sourceEnd, limits.end.seconds)
                var placed = false
                for segment in clip.speedSegments where segment.start + sourceAdvance < end {
                    let span = CMTimeRange(start: timelineTime(segment.start + sourceAdvance),
                                           end: timelineTime(min(end, segment.end + sourceAdvance)))
                    let available = span.intersection(limits)
                    guard available.duration > .zero else { continue }
                    let segmentStart = timelineTime(position + clip.elapsed(at: available.start.seconds - sourceAdvance))
                    let segmentEnd = timelineTime(position + clip.elapsed(at: available.end.seconds - sourceAdvance))
                    guard segmentEnd > segmentStart else { continue }
                    try track.insertTimeRange(available, of: input, at: segmentStart)
                    track.scaleTimeRange(CMTimeRange(start: segmentStart, duration: available.duration),
                                         toDuration: CMTimeSubtract(segmentEnd, segmentStart))
                    placed = true
                }
                return placed
            }
            var videoID: CMPersistentTrackID?
            var transform = CGAffineTransform.identity
            var naturalSize = CGSize.zero
            var flow: FlowTrack?
            var model: UpscaleModel?
            var sourceColor = VideoColor.sdr
            if clip.kind == .video {
                let originalTrack = try await source.loadTracks(withMediaType: .video).first
                let proxyURL = preview && !comparison && !profile.hdr && !project.usesOpticalFlow ? previewProxies[clip.file] : nil
                let videoSource = proxyURL.map { AVURLAsset(url: $0) } ?? source
                let selectedTrack = videoSource === source ? originalTrack : (try? await videoSource.loadTracks(withMediaType: .video))?.first
                guard let input = selectedTrack ?? originalTrack,
                      let track = asset.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw EditError.message("В «\(clip.name)» отсутствует видеодорожка.")
                }
                guard try await place(input, in: track) else { throw EditError.message("Выбранный отрезок видео недоступен.") }
                videoID = track.trackID
                transform = try await input.load(.preferredTransform)
                naturalSize = try await input.load(.naturalSize)
                if profile.convertsSDRToHDR || project.usesOpticalFlow {
                    sourceColor = try await VideoColor.detect(input)
                }
                if project.usesOpticalFlow {
                    let rate = try await input.load(.nominalFrameRate)
                    if rate.isFinite, rate >= 10, rate <= 120, clip.speedSegments.contains(where: {
                        Double(rate) * $0.rate < 0.98 / video.frameDuration.seconds
                    }) {
                        let limits = try await input.load(.timeRange)
                        let step = 1 / Double(rate)
                        let begin = position + clip.elapsed(at: max(clip.sourceStart, limits.start.seconds - step))
                        let end = position + clip.elapsed(at: min(sourceEnd, limits.end.seconds) - step)
                        if !preview && end > begin {
                            let format = sourceColor == .sdr ? kCVPixelFormatType_32BGRA
                                : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                            let sampleRange = CMTimeRange(start: limits.start, end: min(limits.end, timelineTime(sourceEnd)))
                            flow = FlowTrack(track: nil, range: begin...end,
                                             sourceFrameDuration: step, sourceOrigin: limits.start.seconds,
                                             samples: FlowSampleSource(asset: videoSource, track: input,
                                                                       range: sampleRange, pixelFormat: format))
                        } else if preview && end > begin, let neighbor = asset.addMutableTrack(withMediaType: .video,
                                                                            preferredTrackID: kCMPersistentTrackID_Invalid) {
                            do {
                                if try await place(input, in: neighbor, sourceAdvance: step) {
                                    flow = FlowTrack(track: neighbor.trackID, range: begin...end,
                                                     sourceFrameDuration: step, sourceOrigin: limits.start.seconds)
                                } else {
                                    asset.removeTrack(neighbor)
                                }
                            } catch {
                                asset.removeTrack(neighbor)
                            }
                        }
                    }
                }
                if project.appliesAI(to: clip), !preview || comparison {
                    let size = try await sourceSize(input, rotation: clip.rotation)
                    let quality = await sourceQuality(project, clip: clip, profile: profile, url: url, size: size)
                    try Task.checkCancellation()
                    let decision = upscaleDecision(project, clip: clip, profile: profile, size: size, quality: quality)
                    if let audit {
                        let fast = project.aiFastProcessing == true && decision.model != .apple
                        let inputScale = fast ? SuperResolution.fastInputScale(for: size) : 1
                        audit.note("clip=\(clip.id) \(clip.name) requested=\(project.requestedModel(for: clip).rawValue) resolved=\(decision.model?.auditIdentity ?? "resample") input=\(Int(size.width))x\(Int(size.height)) inputScale=\(inputScale) strength=\(project.upscaleStrength(for: clip)) reason=\(decision.error ?? decision.note ?? "selected")")
                    }
                    if let reason = decision.error, project.requestedModel(for: clip) != .automatic || project.aiSkipIncompatible != true {
                        throw EditError.message("«\(clip.name)»: \(reason)")
                    }
                    model = decision.model
                }
            }
            let audioSource = clip.cleanAudioFile.map { AVURLAsset(url: media.appendingPathComponent($0)) } ?? source
            if clip.sourceAudioDetached != true, clip.gain > 0,
               let input = try await audioSource.loadTracks(withMediaType: .audio).first,
               let track = asset.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                if try await place(input, in: track) {
                    let mix = AVMutableAudioMixInputParameters(track: track)
                    mix.audioTimePitchAlgorithm = clip.preservePitch == false ? .varispeed : .spectral
                    let volume = Float(clip.gain)
                    let fadeIn = min(length, clip.separatedFadeIn ?? fadeIn)
                    let fadeOut = min(length, clip.separatedFadeOut ?? fadeOut)
                    let fade = min(length / 2, clip.fade)
                    let attack = max(0.02, project.duckAttack ?? 0.18)
                    let release = max(0.02, project.duckRelease ?? 0.18)
                    let depth = min(1, max(0, project.duckDepth ?? 0.7))
                    let windows = clip.kind == .audio && clip.isDialogue != true ? speech.filter {
                        $0.1 + release > position && $0.0 - attack < position + length
                    } : []
                    let points = windows.flatMap { [$0.0 - attack, $0.0, $0.1, $0.1 + release] }
                    let tail = position + length
                    let envelope = Set([position, position + fade, tail - fade, tail,
                                        position + fadeIn, tail - fadeOut]
                                       + points.filter { $0 > position && $0 < tail }).sorted()
                    func volumeAt(_ time: Double) -> Float {
                        let edge = fade > 0 ? max(0, min(1, min(time - position, tail - time) / fade)) : 1
                        let duck = windows.map { bounds -> Double in
                            let phase = max(0, max((bounds.0 - time) / attack, (time - bounds.1) / release))
                            return 1 - depth * (1 - min(1, phase))
                        }.min() ?? 1
                        let incoming = fadeIn > 0 ? min(1, max(0, (time - position) / fadeIn)) : 1
                        let outgoing = fadeOut > 0 ? min(1, max(0, (tail - time) / fadeOut)) : 1
                        return volume * Float(edge * duck * incoming * outgoing)
                    }
                    mix.setVolume(volumeAt(position), at: start)
                    for (left, right) in zip(envelope, envelope.dropFirst()) where timelineTime(right) > timelineTime(left) {
                        mix.setVolumeRamp(fromStartVolume: volumeAt(left), toEndVolume: volumeAt(right),
                                          timeRange: CMTimeRange(start: timelineTime(left), end: timelineTime(right)))
                    }
                    mixes.append(mix)
                }
            }
            let strength = model == nil ? 0 : project.upscaleStrength(for: clip)
            return FrameLayer(track: videoID, still: nil, clip: clip, transform: transform, primary: primary,
                              aiStrength: strength, aiModel: model, aiFastProcessing: project.aiFastProcessing == true,
                              position: position, dissolve: fadeIn, naturalSize: naturalSize, flow: flow, sourceColor: sourceColor)
        }
        var overlays: [(FrameLayer, Double, Double)] = []
        for clip in project.overlays where clip.position < project.duration {
            let end = min(project.duration, clip.position + clip.length)
            overlays.append((try await insert(clip, at: clip.position, length: end - clip.position, primary: false), clip.position, end))
        }
        let duration = preview ? project.timelineDuration : project.duration
        for clip in project.audio where clip.position < duration {
            _ = try await insert(clip, at: clip.position, length: min(clip.length, duration - clip.position), primary: false)
        }
        var mainClips: [(FrameLayer, Double, Double)] = []
        var offset = 0.0
        for (index, clip) in project.primary.enumerated() {
            try Task.checkCancellation()
            let transition = project.crossfade(after: index)
            var main = try await insert(clip, at: offset, length: clip.length, primary: true,
                                        fadeIn: project.crossfade(after: index - 1), fadeOut: transition)
            if index > 0 {
                main.transitionIn = project.primary[index - 1].transitionMaterial ?? .dissolve
                main.direction = project.primary[index - 1].transitionDirection ?? .left
            }
            let end = offset + clip.length
            mainClips.append((main, offset, end))
            offset = end - transition
        }
        var instructions: [FrameInstruction] = []
        let cues = interactiveTitles ? [] : project.captions.compactMap(project.titleCue)
        let audioIDs = Set(project.audio.map(\.id))
        let boundaries = Set((mainClips + overlays).flatMap { item -> [Int64] in
            var times = [timelineTime(item.1).value, timelineTime(item.2).value]
            if let range = item.0.flow?.range {
                times += [timelineTime(range.lowerBound).value, timelineTime(range.upperBound).value]
            }
            return times
        }).sorted()
        for (start, stop) in zip(boundaries, boundaries.dropFirst()) {
            let startTime = CMTime(value: start, timescale: timelineScale)
            let endTime = CMTime(value: stop, timescale: timelineScale)
            let midpoint = (startTime.seconds + endTime.seconds) / 2
            let visible = mainClips.filter { $0.1 <= midpoint && $0.2 > midpoint }
            guard let front = visible.last else { continue }
            let layers = (visible.map { $0.0 } + overlays.filter { $0.1 <= midpoint && $0.2 > midpoint }.map { $0.0 })
                .map { layer -> FrameLayer in
                    var layer = layer
                    if layer.flow?.range.contains(midpoint) != true { layer.flow = nil }
                    return layer
                }
            instructions.append(FrameInstruction(range: CMTimeRange(start: startTime, end: endTime), layers: layers,
                captions: cues.filter { cue in
                    cue.range.lowerBound < endTime.seconds && cue.range.upperBound > startTime.seconds &&
                        (cue.source == nil || cue.caption.clipID == front.0.clip.id || audioIDs.contains(cue.caption.clipID))
                },
                effects: project.timelineEffects ?? [], comparison: comparison,
                profile: profile, color: color, projectSize: project.canvasSize, backgroundSafe: backgroundSafe,
                forceSoftware: forceSoftware, cancellation: cancellation, comparisonSplit: comparisonSplit, audit: audit,
                sharpness: sharpness))
        }
        if preview && !mainClips.isEmpty && duration > project.duration {
            let tail = CMTimeRange(start: timelineTime(project.duration), end: timelineTime(duration))
            instructions.append(FrameInstruction(range: tail, layers: [], captions: [], effects: [], comparison: false,
                                                 profile: profile, color: color, projectSize: project.canvasSize,
                                                 backgroundSafe: backgroundSafe, forceSoftware: forceSoftware,
                                                 cancellation: cancellation))
        }
        let wanted = timelineTime(duration)
        if asset.duration < wanted {
            asset.insertEmptyTimeRange(CMTimeRange(start: asset.duration, end: wanted))
        }
        if audit == nil && !preview && !forceSoftware && profile.ultra && !comparison &&
           !profile.convertsSDRToHDR && sharpness == 0 &&
           project.captions.isEmpty && project.overlays.isEmpty && (project.timelineEffects ?? []).isEmpty,
           let native = nativeInstructions(mainClips, project: project, composition: asset, size: video.renderSize) {
            video.customVideoCompositorClass = nil
            video.instructions = native
        } else {
            video.instructions = instructions
        }
        audio.inputParameters = mixes
        audit?.note("output=\(Int(video.renderSize.width))x\(Int(video.renderSize.height)) profile=\(profile.rawValue) fps=\(1 / video.frameDuration.seconds) frameCache=none")
        let bitrate = Int((project.exportBitrate ?? profile.suggestedBitrate(for: project)) * 1_000_000)
        return RenderPlan(asset: asset, video: video, audio: audio, profile: profile, color: color, bitrate: bitrate,
                          duration: wanted, cancellation: cancellation, audit: audit)
    }

    private static func nativeInstructions(_ layers: [(FrameLayer, Double, Double)], project: EditProject,
                                           composition: AVMutableComposition, size: CGSize) -> [AVMutableVideoCompositionInstruction]? {
        guard !layers.isEmpty else { return nil }
        var result: [AVMutableVideoCompositionInstruction] = []
        for (index, item) in layers.enumerated() {
            let (layer, start, end) = item
            let clip = layer.clip
            guard clip.kind == .video, let id = layer.track, let track = composition.track(withTrackID: id),
                  layer.aiModel == nil, layer.flow == nil, project.crossfade(after: index) == 0,
                  clip.fade == 0, clip.enhancement == 0, clip.rotation == 0, (clip.freeRotation ?? 0) == 0,
                  clip.zoom == 1, clip.x == 0, clip.y == 0, clip.opacity == 1, clip.motion?.isEmpty != false,
                  (clip.stabilizationStrength ?? 0) == 0, (clip.trackingStrength ?? 0) == 0,
                  clip.mask == nil, clip.chromaColor == nil, clip.isolatePerson != true,
                  clip.colorPreset == nil, clip.videoEffect == nil,
                  (clip.look ?? .original) == .original, (clip.blend ?? .normal) == .normal,
                  (clip.exposure ?? 0) == 0, (clip.saturation ?? 1) == 1, (clip.contrast ?? 1) == 1,
                  (clip.whiteTemperature ?? 0) == 0, (clip.tint ?? 0) == 0,
                  (clip.shadows ?? 0) == 0, (clip.highlights ?? 1) == 1 else { return nil }
            let oriented = CGRect(origin: .zero, size: layer.naturalSize).applying(layer.transform)
            guard oriented.width > 0, oriented.height > 0 else { return nil }
            let projectScale = min(size.width / project.canvasSize.width, size.height / project.canvasSize.height)
            let extent = CGSize(width: project.canvasSize.width * projectScale, height: project.canvasSize.height * projectScale)
            let fit = min(extent.width / oriented.width, extent.height / oriented.height)
            let transform = layer.transform.concatenating(CGAffineTransform(scaleX: fit, y: fit))
                .concatenating(CGAffineTransform(translationX: size.width / 2 - oriented.midX * fit,
                                                 y: size.height / 2 - oriented.midY * fit))
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: timelineTime(start), end: timelineTime(end))
            let videoLayer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
            videoLayer.setTransform(transform, at: timelineTime(start))
            instruction.layerInstructions = [videoLayer]
            result.append(instruction)
        }
        return result
    }

    static func frameDuration(_ project: EditProject) -> CMTime {
        if project.followsSourceFrameRate, let fps = project.sourceFrameRate {
            for nominal in [24, 30, 60, 120] where abs(fps - Double(nominal) * 1000 / 1001) < 0.015 {
                return CMTime(value: 1001, timescale: CMTimeScale(nominal * 1000))
            }
            return timelineTime(1 / fps)
        }
        return CMTime(value: 1, timescale: CMTimeScale(project.fps))
    }
}

enum MaterialRenderer {
    static func color(_ preset: ColorPreset, strength: Double, image: CIImage) -> CIImage {
        guard strength > 0 else { return image }
        let t = preset.tone
        let adjusted = image.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 1 + (t.saturation - 1) * strength,
            kCIInputContrastKey: 1 + (t.contrast - 1) * strength,
            kCIInputBrightnessKey: t.light * strength
        ])
        guard t.temperature != 0 || t.tint != 0 else { return adjusted }
        return adjusted.applyingFilter("CITemperatureAndTint", parameters: [
            "inputNeutral": CIVector(x: 6500, y: 0),
            "inputTargetNeutral": CIVector(x: 6500 + t.temperature * strength, y: t.tint * strength)
        ])
    }

    static func effect(_ effect: VideoEffect, strength: Double, image: CIImage, time: Double) -> CIImage {
        guard strength > 0 else { return image }
        let bounds = image.extent
        let unit = max(0.25, min(bounds.width, bounds.height) / 720)
        let center = CIVector(x: bounds.midX, y: bounds.midY)
        let result: CIImage
        switch effect {
        case .bloom:
            result = image.clampedToExtent().applyingFilter("CIBloom", parameters: ["inputRadius": 15 * unit, "inputIntensity": 1.15])
        case .grain:
            guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return image }
            let phase = (time * 24).rounded(.down).truncatingRemainder(dividingBy: 71)
            let monochrome = noise.transformed(by: CGAffineTransform(translationX: phase * 19, y: phase * 13))
                .cropped(to: bounds).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            result = monochrome.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        case .vignette:
            result = image.applyingFilter("CIVignette", parameters: ["inputIntensity": 2.2, "inputRadius": 1.4])
        case .blur:
            result = image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 11 * unit])
        case .chromatic:
            result = channels(image, distance: 8 * unit)
        case .pixel:
            result = image.applyingFilter("CIPixellate", parameters: ["inputScale": 24 * unit, "inputCenter": center])
        case .glitch:
            let distance = 10 + 12 * sin(time * 40)
            let separated = channels(image, distance: distance * unit)
            result = separated.applyingFilter("CILineScreen", parameters: ["inputWidth": 8 * unit, "inputSharpness": 0.9])
        case .scanlines:
            result = image.applyingFilter("CILineScreen", parameters: ["inputWidth": 5 * unit, "inputSharpness": 0.7])
        case .edges:
            let edges = image.applyingFilter("CIEdges", parameters: ["inputIntensity": 4])
            result = edges.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        case .poster:
            result = image.applyingFilter("CIColorPosterize", parameters: ["inputLevels": 4])
        case .prism:
            result = image.applyingFilter("CIKaleidoscope", parameters: ["inputCount": 6, "inputCenter": center, "inputAngle": Double.pi / 8])
        case .halftone:
            result = image.applyingFilter("CICMYKHalftone", parameters: ["inputWidth": 8 * unit, "inputCenter": center])
        }
        let filtered = result.cropped(to: bounds)
        return mix(image, filtered, strength).cropped(to: bounds)
    }

    private static func channels(_ image: CIImage, distance: CGFloat) -> CIImage {
        func channel(_ key: String, _ amount: CGFloat) -> CIImage {
            var parameters = [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0)
            ]
            parameters[key] = key == "inputRVector" ? CIVector(x: 1, y: 0, z: 0, w: 0) : CIVector(x: 0, y: 0, z: 1, w: 0)
            return image.clampedToExtent().transformed(by: CGAffineTransform(translationX: amount, y: 0))
                .applyingFilter("CIColorMatrix", parameters: parameters).cropped(to: image.extent)
        }
        let green = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ])
        let red = channel("inputRVector", distance)
        let blue = channel("inputBVector", -distance)
        return red.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: green])
            .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: blue])
    }

    static func transition(_ style: CutTransition, direction: CutDirection, progress: Double,
                           outgoing: CIImage, incoming: CIImage, canvas: CGRect) -> CIImage {
        let p = min(1, max(0, progress))
        let black = CIImage(color: .black).cropped(to: canvas)
        let before = outgoing.cropped(to: canvas)
        let after = incoming.composited(over: black).cropped(to: canvas)
        let extent = direction.vertical ? canvas.height : canvas.width
        let movement = direction.sign * extent
        func shift(_ image: CIImage, _ distance: CGFloat) -> CIImage {
            image.transformed(by: CGAffineTransform(translationX: direction.vertical ? 0 : distance,
                                                    y: direction.vertical ? distance : 0))
        }
        switch style {
        case .dissolve:
            return mix(before, after, p)
        case .dip, .flash:
            let solid = style == .dip ? black : CIImage(color: .white).cropped(to: canvas)
            return p < 0.5 ? mix(before, solid, p * 2) : mix(solid, after, (p - 0.5) * 2)
        case .slide, .push:
            let under = style == .push ? shift(before, movement * p).composited(over: black) : before
            return shift(after, -movement * (1 - p)).composited(over: under).cropped(to: canvas)
        case .zoom:
            let scale = 1.22 - 0.22 * p
            let zoomed = after.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                                tx: canvas.midX * (1 - scale), ty: canvas.midY * (1 - scale)))
            return mix(before, zoomed.cropped(to: canvas), p)
        case .blur:
            let radius = min(canvas.width, canvas.height) * 0.04 * sin(p * .pi)
            return mix(before, after, p).clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius])
                .cropped(to: canvas)
        case .wipe, .split:
            let length = extent * p
            let origin: CGFloat = style == .split ? (extent - length) / 2 : direction.sign > 0 ? 0 : extent - length
            let reveal = direction.vertical ? CGRect(x: canvas.minX, y: canvas.minY + origin, width: canvas.width, height: length)
                : CGRect(x: canvas.minX + origin, y: canvas.minY, width: length, height: canvas.height)
            return after.cropped(to: reveal).composited(over: before).cropped(to: canvas)
        case .iris:
            let radius = hypot(canvas.width, canvas.height) * p / 2
            let gradient = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: canvas.midX, y: canvas.midY),
                "inputRadius0": max(0, radius - 4), "inputRadius1": max(0.01, radius),
                "inputColor0": CIColor.white, "inputColor1": CIColor.black
            ])?.outputImage
            guard let mask = gradient?.cropped(to: canvas) else { return mix(before, after, p) }
            return after.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: before, kCIInputMaskImageKey: mask
            ]).cropped(to: canvas)
        }
    }

    private static func mix(_ first: CIImage, _ second: CIImage, _ amount: Double) -> CIImage {
        first.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: second, kCIInputTimeKey: min(1, max(0, amount))
        ])
    }
}

private final class FrameFlowInterpolator {
    private enum Interpolation {
        case cut
        case dissolve
        case warp(CIImage, CIImage)
    }

    private struct Pair {
        let clip: UUID
        let index: Int
        let first: CIImage
        let next: CIImage?
        var interpolation: Interpolation?
    }

    private var previous: Pair?
    private let kernel = CIKernel(source: """
        kernel vec4 interpolate(sampler a, sampler b, sampler forward, sampler backward,
                                float fraction, float scale) {
            vec2 p = destCoord();
            vec2 v = sample(forward, samplerTransform(forward, p)).rg * scale;
            vec2 w = sample(backward, samplerTransform(backward, p)).rg * scale;
            v.y = -v.y;
            w.y = -w.y;
            vec4 left = sample(a, samplerTransform(a, p - v * fraction));
            vec4 right = sample(b, samplerTransform(b, p - w * (1.0 - fraction)));
            vec4 sourceLeft = sample(a, samplerTransform(a, p));
            vec4 sourceRight = sample(b, samplerTransform(b, p));
            vec4 baseline = mix(sourceLeft, sourceRight, fraction);
            vec4 warped = mix(left, right, fraction);
            vec2 leftPoint = p - v * fraction;
            vec2 rightPoint = p - w * (1.0 - fraction);
            vec2 forwardAtLeft = sample(forward, samplerTransform(forward, leftPoint)).rg;
            vec2 backwardAtRight = sample(backward, samplerTransform(backward, rightPoint)).rg;
            float agreement = 1.0 - smoothstep(0.75, 4.0, length(forwardAtLeft + backwardAtRight));
            return mix(baseline, warped, agreement);
        }
        """)
    private let context = CIContext(options: [.useSoftwareRenderer: true])

    #if DEBUG
    func redCenter(in image: CIImage?) -> Double {
        guard let image, image.extent.width > 0, image.extent.height > 0 else { return -1 }
        let width = 96
        let height = 54
        let origin = image.extent.origin
        let transform = CGAffineTransform(translationX: -origin.x, y: -origin.y)
            .concatenating(CGAffineTransform(scaleX: CGFloat(width) / image.extent.width,
                                             y: CGFloat(height) / image.extent.height))
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(image.transformed(by: transform), toBitmap: base, rowBytes: width * 4,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        var total = 0.0
        var weighted = 0.0
        for index in stride(from: 0, to: buffer.count, by: 4) {
            let weight = Double(max(0, Int(buffer[index]) - Int(buffer[index + 2]) - 30))
            weighted += Double(index / 4 % width) * weight
            total += weight
        }
        return weighted / max(total, 1)
    }
    #endif

    func interpolate(_ source: CIImage, with neighbor: CIImage?, clip: UUID, index: Int,
                     fraction: Double, hdrSource: Bool, software: Bool) -> CIImage {
        if previous?.clip != clip || previous?.index != index || previous?.first.extent != source.extent {
            previous = Pair(clip: clip, index: index, first: source, next: neighbor)
        }
        guard var pair = previous else { return source }
        // AVFoundation can select a different sample for a request between source timestamps.
        // Keep the images and their motion vectors together for the entire source interval.
        let first = pair.first
        if fraction <= 0.015 { return first }
        guard let next = pair.next, first.extent == next.extent else { return first }
        if fraction >= 0.985 { return next }
        let bounds = first.extent
        let ratio = min(1, 540 / max(bounds.width, bounds.height))
        let scale = CGAffineTransform(scaleX: ratio, y: ratio)
        let reduced = bounds.applying(scale).integral
        if pair.interpolation == nil {
            let interpolation: Interpolation
            if let from = analysisFrame(first, scale: scale, bounds: reduced, hdrSource: hdrSource),
               let to = analysisFrame(next, scale: scale, bounds: reduced, hdrSource: hdrSource) {
                if isSceneChange(CIImage(cgImage: from), CIImage(cgImage: to), bounds: CGRect(origin: .zero, size: reduced.size)) {
                    interpolation = .cut
                } else if let forward = flow(from, to, software: software),
                          let backward = flow(to, from, software: software) {
                    let expand = CGAffineTransform(scaleX: 1 / ratio, y: 1 / ratio)
                    interpolation = .warp(forward.transformed(by: expand), backward.transformed(by: expand))
                } else {
                    interpolation = .dissolve
                }
            } else {
                interpolation = .dissolve
            }
            pair.interpolation = interpolation
            previous = pair
        }
        if case .cut? = pair.interpolation { return first }
        if case let .warp(forward, backward)? = pair.interpolation, let kernel {
            let limit = min(bounds.width, bounds.height) * 0.2
            if let warped = kernel.apply(extent: bounds, roiCallback: { _, rect in rect.insetBy(dx: -limit, dy: -limit) },
                                         arguments: [first.clampedToExtent(), next.clampedToExtent(),
                                                     forward.clampedToExtent(), backward.clampedToExtent(), fraction, 1 / ratio]) {
                return warped
            }
        }
        return first.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: next,
            kCIInputTimeKey: fraction
        ]).cropped(to: bounds)
    }

    private func analysisFrame(_ image: CIImage, scale: CGAffineTransform, bounds: CGRect, hdrSource: Bool) -> CGImage? {
        var reduced = image.transformed(by: scale)
        // Vision analyzes an SDR proxy, while the interpolation kernel warps the original frames.
        if hdrSource { reduced = reduced.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1]) }
        return context.createCGImage(reduced, from: bounds, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    private func flow(_ first: CGImage, _ next: CGImage, software: Bool) -> CIImage? {
        let request = VNGenerateOpticalFlowRequest(targetedCGImage: next)
        request.computationAccuracy = .medium
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        request.usesCPUOnly = software
        do {
            try VNImageRequestHandler(cgImage: first).perform([request])
            guard let buffer = request.results?.first?.pixelBuffer,
                  CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_TwoComponent32Float,
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: height)
            // Treat the two signed components as data, with no video color conversion.
            return CIImage(bitmapData: Data(bytes: base, count: rowBytes * height), bytesPerRow: rowBytes,
                           size: size, format: .RGf, colorSpace: nil)
        } catch { return nil }
    }

    private func isSceneChange(_ first: CIImage, _ next: CIImage, bounds: CGRect) -> Bool {
        let delta = first.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: next])
        let average = delta.applyingFilter("CIAreaAverage", parameters: ["inputExtent": CIVector(cgRect: bounds)])
        var rgba = [UInt8](repeating: 0, count: 4)
        rgba.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(average, toBitmap: base, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        return rgba.prefix(3).map(Int.init).reduce(0, +) > 270
    }
}
