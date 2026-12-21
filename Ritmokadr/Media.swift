import CryptoKit
import CoreText
import AVFoundation
import BackgroundTasks
import Combine
import CoreImage
import Photos
import Speech
import UniformTypeIdentifiers
import VideoToolbox
import UIKit
import Vision

enum EditorAudioPlayback {
    @MainActor static func configure() throws {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || session.mode != .moviePlayback {
            try session.setCategory(.playback, mode: .moviePlayback)
        }
        try session.setActive(true)
    }

    @MainActor static func play(_ player: AVPlayer) throws {
        try configure()
        player.play()
    }
}

final class ExportComputeMode: @unchecked Sendable {
    static let shared = ExportComputeMode()
    private let lock = NSLock()
    private var background = false

    func setBackground(_ value: Bool) {
        lock.lock()
        background = value
        lock.unlock()
    }

    var isBackground: Bool {
        lock.lock()
        defer { lock.unlock() }
        return background
    }
}

final class ExportCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var action: (() -> Void)?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func onCancel(_ action: (() -> Void)?) {
        lock.lock()
        self.action = cancelled ? nil : action
        let run = cancelled ? action : nil
        lock.unlock()
        run?()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let run = action
        action = nil
        lock.unlock()
        run?()
    }
}

@MainActor
final class ExportSession: ObservableObject {
    static let shared = ExportSession()
    private static let identifierPrefix = (Bundle.main.bundleIdentifier ?? "com.dexsium.ritmokadr") + ".export."

    @Published private(set) var progress = 0.0
    @Published private(set) var rendering = false
    @Published private(set) var wroteFrame = false
    @Published private(set) var waitingForForeground = false
    @Published private(set) var cancelling = false
    @Published private(set) var startedAt = Date()
    @Published private(set) var running = false
    @Published private(set) var result: URL?
    @Published private(set) var projectID: UUID?
    @Published private(set) var profile: OutputProfile = .compatible
    private(set) var sourceProject: EditProject?
    @Published var error: String?
    @Published var saved = false

    private var work: Task<Void, Never>?
    private var cancellation: ExportCancellation?
    private var backgroundTask: BGTask?
    private var lease = UIBackgroundTaskIdentifier.invalid
    private var pendingRequest: String?
    private var taskIdentifier: String?
    private var backgroundEpoch = 0
    private var foreground = true
    private var pauseAttempt = false
    private var needsForegroundRenderer = false
    private var previousIdleTimerState: Bool?

    func updateScene(isActive: Bool, isBackground: Bool) {
        ExportComputeMode.shared.setBackground(!isActive)
        if foreground && !isActive { backgroundEpoch += 1 }
        foreground = isActive
        updateIdleTimer()
        if isBackground && running && needsForegroundRenderer { interruptAttempt() }
    }

    private func interruptAttempt() {
        pauseAttempt = true
        waitingForForeground = true
        cancellation?.cancel()
    }

    private func beginLease() {
        guard lease == .invalid && backgroundTask == nil else { return }
        lease = UIApplication.shared.beginBackgroundTask(withName: "Ritmokadr video export") { [weak self] in
            MainActor.assumeIsolated { self?.expireLease() }
        }
    }

    func start(project: EditProject, media: URL, profile: OutputProfile) {
        guard !running else {
            error = "Дождитесь завершения текущего экспорта."
            return
        }
        result = nil
        error = nil
        saved = false
        progress = 0
        rendering = false
        wroteFrame = false
        cancelling = false
        startedAt = Date()
        running = true
        updateIdleTimer()
        projectID = project.id
        sourceProject = project
        self.profile = profile
        waitingForForeground = false
        pauseAttempt = false
        needsForegroundRenderer = false
        beginLease()
        if #available(iOS 26.0, *) {
            let id = Self.identifierPrefix + UUID().uuidString
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
                MainActor.assumeIsolated {
                    if let self { self.attach(task) }
                    else { task.setTaskCompleted(success: false) }
                }
            }
            if registered {
                taskIdentifier = id
                pendingRequest = id
                let request = BGContinuedProcessingTaskRequest(identifier: id, title: "Ритмокадр", subtitle: "Экспорт видео")
                request.strategy = .queue
                do {
                    try BGTaskScheduler.shared.submit(request)
                } catch {
                    pendingRequest = nil
                    taskIdentifier = nil
                }
            }
        }
        work = Task {
            let url = URL.temporaryDirectory.appendingPathComponent("Ritmokadr-\(UUID().uuidString).mp4")
            var completed = false
            defer {
                if !completed { try? FileManager.default.removeItem(at: url) }
                finish(success: completed)
            }
            do {
                try await export(project: project, media: media, profile: profile, to: url)
                try Task.checkCancellation()
                updateProgress(1)
                result = url
                completed = true
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func export(project: EditProject, media: URL, profile: OutputProfile, to url: URL) async throws {
        var triedSoftware = false
        while true {
            try Task.checkCancellation()
            if !foreground && (pauseAttempt || needsForegroundRenderer) {
                try await waitForForeground()
                triedSoftware = false
            }
            pauseAttempt = false
            let epoch = backgroundEpoch
            let attempt = ExportCancellation()
            cancellation = attempt
            let forceSoftware = !foreground && !needsForegroundRenderer
            #if DEBUG
            let audit = ProcessInfo.processInfo.arguments.contains("--trace-upscale-export") ? UpscaleAudit() : nil
            let traceFile = URL.documentsDirectory.appendingPathComponent("AI-export-\(UUID().uuidString).txt")
            defer { try? audit?.report.write(to: traceFile, atomically: true, encoding: .utf8) }
            #else
            let audit: UpscaleAudit? = nil
            #endif
            do {
                let plan = try await RenderPlan.make(project, media: media, profile: profile, backgroundSafe: true,
                                                     forceSoftware: forceSoftware, cancellation: attempt, audit: audit)
                needsForegroundRenderer = plan.usesAppleUpscale
                if !foreground && needsForegroundRenderer { interruptAttempt() }
                if attempt.isCancelled { throw CancellationError() }
                rendering = true
                try await Exporter.write(plan, to: url, validateFrameRate: true) { fraction in
                    Task { @MainActor in
                        guard self.running && !self.cancelling && self.cancellation === attempt && !attempt.isCancelled else { return }
                        self.wroteFrame = true
                        self.updateProgress(fraction)
                    }
                }
                return
            } catch {
                try Task.checkCancellation()
                let interrupted = pauseAttempt || epoch != backgroundEpoch
                guard interrupted || forceSoftware else { throw error }
                try? FileManager.default.removeItem(at: url)
                rendering = false
                wroteFrame = false
                progress = 0
                updateProgress(0)
                if !foreground && !pauseAttempt && !needsForegroundRenderer && !triedSoftware && !forceSoftware {
                    triedSoftware = true
                } else if !foreground {
                    try await waitForForeground()
                    triedSoftware = false
                } else if !triedSoftware {
                    triedSoftware = true
                    beginLease()
                } else {
                    throw error
                }
            }
        }
    }

    private func waitForForeground() async throws {
        waitingForForeground = true
        defer { waitingForForeground = false }
        while !foreground { try await Task.sleep(for: .milliseconds(250)) }
        try Task.checkCancellation()
        beginLease()
    }

    func cancel() {
        guard running, !cancelling else { return }
        cancelling = true
        cancellation?.cancel()
        work?.cancel()
    }

    func clearResult() {
        guard !running else { return }
        result = nil
    }

    @available(iOS 26.0, *)
    private func attach(_ task: BGTask) {
        guard let continued = task as? BGContinuedProcessingTask, running, task.identifier == taskIdentifier else {
            task.setTaskCompleted(success: false)
            return
        }
        backgroundTask = continued
        pendingRequest = nil
        continued.progress.totalUnitCount = 1000
        continued.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.backgroundTask === continued else { return }
                self.cancel()
            }
        }
        updateProgress(progress)
        endLease()
    }

    private func updateProgress(_ fraction: Double) {
        progress = max(progress, min(1, fraction))
        if #available(iOS 26.0, *), let task = backgroundTask as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = Int64(progress * 1000)
        }
    }

    private func expireLease() {
        if backgroundTask == nil && !foreground && running { interruptAttempt() }
        endLease()
    }

    private func finish(success: Bool) {
        if let pendingRequest { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: pendingRequest) }
        pendingRequest = nil
        taskIdentifier = nil
        backgroundTask?.setTaskCompleted(success: success)
        backgroundTask = nil
        endLease()
        work = nil
        cancellation = nil
        cancelling = false
        waitingForForeground = false
        needsForegroundRenderer = false
        running = false
        updateIdleTimer()
    }

    private func updateIdleTimer() {
        let app = UIApplication.shared
        if running && foreground {
            if previousIdleTimerState == nil { previousIdleTimerState = app.isIdleTimerDisabled }
            app.isIdleTimerDisabled = true
        } else if let previous = previousIdleTimerState {
            app.isIdleTimerDisabled = previous
            previousIdleTimerState = nil
        }
    }

    private func endLease() {
        guard lease != .invalid else { return }
        UIApplication.shared.endBackgroundTask(lease)
        lease = .invalid
    }
}

enum MotionAnalysis {
    static func suggestTrim(_ clip: Clip, url: URL) async throws -> ClosedRange<Double>? {
        let reader = generator(url: url)
        let times = sampleTimes(clip, rate: 7, limit: 165)
        guard times.count >= 8 else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let gray = CGColorSpace(name: CGColorSpace.linearGray)
        var previous: [UInt8]?
        var scores: [Double] = [0]
        for time in times {
            try Task.checkCancellation()
            let frame = try await reader.image(at: timelineTime(time)).image
            let result = try autoreleasepool {
                let request = VNGenerateAttentionBasedSaliencyImageRequest()
                try VNImageRequestHandler(cgImage: frame, options: [:]).perform([request])
                let area = request.results?.first?.salientObjects?.first?.boundingBox
                let sample = CIImage(cgImage: frame).transformed(by: CGAffineTransform(
                    scaleX: 32 / Double(frame.width), y: 24 / Double(frame.height)
                ))
                var pixels = [UInt8](repeating: 0, count: 32 * 24)
                pixels.withUnsafeMutableBytes { bytes in
                    if let base = bytes.baseAddress {
                        context.render(sample, toBitmap: base, rowBytes: 32,
                                       bounds: CGRect(x: 0, y: 0, width: 32, height: 24), format: .L8, colorSpace: gray)
                    }
                }
                return (pixels, area)
            }
            if let previous {
                var change = 0.0
                var weight = 0.0
                for index in result.0.indices {
                    let point = CGPoint(x: (Double(index % 32) + 0.5) / 32, y: (Double(index / 32) + 0.5) / 24)
                    let importance = result.1?.contains(point) == true ? 3.0 : 1.0
                    change += Double(abs(Int(result.0[index]) - Int(previous[index]))) * importance
                    weight += importance
                }
                scores.append(change / weight)
            }
            previous = result.0
        }
        let ranked = scores.sorted()
        let threshold = max(2.5, ranked[Int(Double(ranked.count - 1) * 0.8)] * 0.35)
        let active = scores.indices.dropFirst().filter { index in
            scores[index] >= threshold && (scores[index - 1] >= threshold || (index + 1 < scores.count && scores[index + 1] >= threshold))
        }
        guard let first = active.first, let last = active.last else { return nil }
        let start = max(clip.sourceStart, times[first - 1] - 0.22)
        let end = min(clip.sourceEnd, times[last] + 0.28)
        guard end - start >= 0.55, start - clip.sourceStart >= 0.22 || clip.sourceEnd - end >= 0.22 else { return nil }
        return start...end
    }

    static func image(_ clip: Clip, url: URL, at time: Double, fullResolution: Bool = false) async throws -> CGImage {
        let reader = generator(url: url)
        if fullResolution { reader.maximumSize = .zero }
        return try await reader.image(at: timelineTime(time)).image
    }

    static func stabilize(_ clip: Clip, url: URL) async throws -> [MotionSample] {
        let reader = generator(url: url)
        let times = sampleTimes(clip, rate: 12, limit: 1800)
        var path = [MotionSample(time: times[0], x: 0, y: 0)]
        var previous = try await reader.image(at: timelineTime(times[0])).image
        for time in times.dropFirst() {
            try Task.checkCancellation()
            let current = try await reader.image(at: timelineTime(time)).image
            let translation = try autoreleasepool {
                let request = VNTranslationalImageRegistrationRequest(targetedCGImage: current, options: [:])
                try VNImageRequestHandler(cgImage: previous, options: [:]).perform([request])
                return request.results?.first?.alignmentTransform ?? .identity
            }
            if let last = path.last {
                let x = translation.tx / Double(previous.width)
                let y = translation.ty / Double(previous.height)
                path.append(MotionSample(time: time, x: last.x + (abs(x) < 0.13 ? x : 0),
                                         y: last.y + (abs(y) < 0.13 ? y : 0)))
            }
            previous = current
        }
        return path.enumerated().map { index, item in
            let neighbors = path[max(0, index - 5)...min(path.count - 1, index + 5)]
            let x = neighbors.reduce(0.0) { $0 + $1.x } / Double(neighbors.count)
            let y = neighbors.reduce(0.0) { $0 + $1.y } / Double(neighbors.count)
            return MotionSample(time: item.time, x: min(0.08, max(-0.08, item.x - x)),
                                y: min(0.08, max(-0.08, item.y - y)))
        }
    }

    static func track(_ clip: Clip, url: URL, region: CGRect) async throws -> [MotionSample] {
        let reader = generator(url: url)
        let sequence = VNSequenceRequestHandler()
        var object = VNDetectedObjectObservation(boundingBox: region)
        let times = sampleTimes(clip, rate: 14, limit: 1800)
        var output: [MotionSample] = []
        for time in times {
            try Task.checkCancellation()
            let image = try await reader.image(at: timelineTime(time)).image
            let next = try autoreleasepool {
                let request = VNTrackObjectRequest(detectedObjectObservation: object)
                request.trackingLevel = .accurate
                try sequence.perform([request], on: image)
                return request.results?.first as? VNDetectedObjectObservation
            }
            guard let next, next.confidence >= 0.35 else { break }
            object = next
            output.append(MotionSample(time: time, x: 0.5 - next.boundingBox.midX, y: 0.5 - next.boundingBox.midY))
        }
        guard output.count >= 2 else { throw EditError.message("Объект потерян. Выберите более заметную область.") }
        return output
    }

    private static func generator(url: URL) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        generator.requestedTimeToleranceBefore = timelineTime(0.035)
        generator.requestedTimeToleranceAfter = timelineTime(0.035)
        return generator
    }

    private static func sampleTimes(_ clip: Clip, rate: Int, limit: Int) -> [Double] {
        let span = clip.sourceEnd - clip.sourceStart
        let count = max(2, min(limit, Int((span * Double(rate)).rounded(.up))))
        let end = max(clip.sourceStart, clip.sourceEnd - min(0.035, span / 4))
        return (0..<count).map { clip.sourceStart + (end - clip.sourceStart) * Double($0) / Double(count - 1) }
    }
}

struct AudioWaveformPeaks: Codable, Sendable {
    let secondsPerPeak: Double
    let peaks: [Float]

    func bars(for clip: Clip, count: Int) -> [Float] {
        let segments = clip.speedSegments
        let duration = segments.reduce(0) { $0 + $1.duration }
        guard count > 0, duration > 0, !peaks.isEmpty else { return [] }
        var index = 0
        var segmentStart = 0.0
        func sourceTime(_ elapsed: Double) -> Double {
            while index + 1 < segments.count && elapsed > segmentStart + segments[index].duration {
                segmentStart += segments[index].duration
                index += 1
            }
            let segment = segments[index]
            return min(segment.end, segment.start + max(0, elapsed - segmentStart) * segment.rate)
        }
        let interval = duration / Double(count)
        var lower = sourceTime(0)
        return (0..<count).map { bar in
            let upper = sourceTime(Double(bar + 1) * interval)
            let first = min(peaks.count, max(0, Int(floor(lower / secondsPerPeak))))
            let end = min(peaks.count, max(first + 1, Int(ceil(upper / secondsPerPeak))))
            lower = upper
            let window = peaks[first..<end]
            guard !window.isEmpty else { return 0 }
            var energy: Float = 0
            var peak: Float = 0
            for value in window {
                energy += value * value
                peak = max(peak, value)
            }
            // Keep short hits visible while letting sustained loudness shape each bar.
            return 0.85 * sqrt(energy / Float(window.count)) + 0.15 * peak
        }
    }
}

actor AudioWaveformCache {
    static let shared = AudioWaveformCache()
    private let directory: URL
    private var jobs: [String: Task<AudioWaveformPeaks, Error>] = [:]

    init(directory: URL = URL.cachesDirectory.appendingPathComponent("Ritmokadr/Waveforms", isDirectory: true)) {
        self.directory = directory
    }

    func peaks(for source: URL) async throws -> AudioWaveformPeaks {
        let info = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let identity = "v1|\(source.standardizedFileURL.path)|\(info.fileSize ?? 0)|\(info.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)"
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        if let job = jobs[key] { return try await job.value }
        let directory = directory
        let job = Task.detached(priority: .utility) {
            let cached = directory.appendingPathComponent(key).appendingPathExtension("plist")
            if let data = try? Data(contentsOf: cached),
               let peaks = try? PropertyListDecoder().decode(AudioWaveformPeaks.self, from: data),
               peaks.secondsPerPeak > 0, !peaks.peaks.isEmpty {
                return peaks
            }
            let result = try await Self.decode(source)
            if let data = try? PropertyListEncoder().encode(result) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: cached, options: .atomic)
            }
            return result
        }
        jobs[key] = job
        defer { jobs[key] = nil }
        return try await job.value
    }

    private static func decode(_ source: URL) async throws -> AudioWaveformPeaks {
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw EditError.message("В исходнике нет звуковой дорожки.")
        }
        let duration = try await track.load(.timeRange).end.seconds
        guard duration.isFinite, duration > 0 else { throw EditError.message("Некорректная длительность звука.") }
        let interval = max(0.005, duration / 360_000)
        var peaks = [Float](repeating: 0, count: Int(ceil(duration / interval)))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw EditError.message("Не удалось прочитать звуковую волну.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? EditError.message("Не удалось декодировать звук.") }
        var samples: [Float] = []
        var decoded = false
        while let sample = output.copyNextSampleBuffer() {
            guard let format = sample.formatDescription.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee,
                  let buffer = sample.dataBuffer, format.mSampleRate > 0 else { continue }
            let channels = Int(format.mChannelsPerFrame)
            let start = sample.presentationTimeStamp.seconds
            let frames = CMSampleBufferGetNumSamples(sample)
            let count = frames * channels
            guard channels > 0, start.isFinite, count > 0 else { continue }
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            let bytes = count * MemoryLayout<Float>.stride
            let status = samples.withUnsafeMutableBytes { destination in
                CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: bytes, destination: destination.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            decoded = true
            for frame in 0..<frames {
                let position = start + Double(frame) / format.mSampleRate
                guard position >= 0 else { continue }
                let bucket = Int(position / interval)
                guard bucket < peaks.count else { break }
                for channel in 0..<channels {
                    peaks[bucket] = max(peaks[bucket], min(1, abs(samples[frame * channels + channel])))
                }
            }
        }
        guard reader.status == .completed, decoded else { throw reader.error ?? EditError.message("Чтение звуковой волны прервано.") }
        return AudioWaveformPeaks(secondsPerPeak: interval, peaks: peaks)
    }
}

actor PreviewProxyCache {
    static let shared = PreviewProxyCache()

    private var jobs: [URL: Task<URL?, Never>] = [:]

    nonisolated static func shouldProxy(size: CGSize, fps: Float, bitrate: Float) -> Bool {
        let edge = max(size.width, size.height)
        let shortEdge = min(size.width, size.height)
        return edge >= 2560 || (edge >= 1920 && shortEdge >= 1000 && (fps > 45 || bitrate >= 24_000_000))
    }

    func proxy(for source: URL, force: Bool = false) async -> URL? {
        if let job = jobs[source] { return await job.value }
        let job = Task.detached(priority: .utility) { try? await Self.make(for: source, force: force) }
        jobs[source] = job
        let result = await job.value
        jobs[source] = nil
        return result
    }

    private static func make(for source: URL, force: Bool) async throws -> URL? {
        let options: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        let original = AVURLAsset(url: source, options: options)
        guard let input = try await original.loadTracks(withMediaType: .video).first else { return nil }
        let size = try await input.load(.naturalSize)
        let fps = try await input.load(.nominalFrameRate)
        let bitrate = try await input.load(.estimatedDataRate)
        guard shouldProxy(size: size, fps: fps, bitrate: bitrate) || force else { return nil }
        let range = try await input.load(.timeRange)
        let descriptions = try await input.load(.formatDescriptions)
        let supportedColor = descriptions.allSatisfy { description in
            let primaries = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
            return primaries == nil || primaries == AVVideoColorPrimaries_ITU_R_709_2
        }
        guard supportedColor, abs(range.start.seconds) < 0.002, range.duration.seconds.isFinite,
              try await VideoColor.detect(input) == .sdr else { return nil }

        let resources = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let version = "v1|" + source.path + "|" + String(resources.fileSize ?? 0)
            + "|" + String(resources.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)
        let key = SHA256.hash(data: Data(version.utf8)).map { String(format: "%02x", $0) }.joined()
        let folder = URL.cachesDirectory.appendingPathComponent("Ritmokadr/PreviewProxies", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cached = folder.appendingPathComponent(key).appendingPathExtension("mov")
        if FileManager.default.fileExists(atPath: cached.path) { return cached }

        let transform = try await input.load(.preferredTransform)
        let dimensions = CGRect(origin: .zero, size: size).applying(transform).size
        let target = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        defer { try? FileManager.default.removeItem(at: target) }
        // Retain original video timestamps; the editor reads audio from the original separately.
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        try track.insertTimeRange(range, of: input, at: range.start)
        track.preferredTransform = transform
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPreset960x540),
              session.supportedFileTypes.contains(.mov) else { return nil }
        session.outputURL = target
        session.outputFileType = .mov
        await session.export()
        guard session.status == .completed else { return nil }

        let proxy = AVURLAsset(url: target, options: options)
        guard let output = try await proxy.loadTracks(withMediaType: .video).first else { return nil }
        let proxySize = try await output.load(.naturalSize)
        let proxyMatrix = try await output.load(.preferredTransform)
        let oriented = CGRect(origin: .zero, size: proxySize).applying(proxyMatrix).size
        let proxyRange = try await output.load(.timeRange)
        guard oriented.height > 0, dimensions.height > 0,
              abs(oriented.width / oriented.height - dimensions.width / dimensions.height) < 0.015,
              abs(proxyRange.start.seconds - range.start.seconds) < 0.002,
              abs(proxyRange.end.seconds - range.end.seconds) <= max(0.002, 1 / Double(max(24, fps))),
              max(oriented.width, oriented.height) <= 970 else { return nil }
        if !FileManager.default.fileExists(atPath: cached.path) { try FileManager.default.moveItem(at: target, to: cached) }
        return cached
    }
}

enum Media {
    static func cleanSpeech(from source: URL, to output: URL, strength: Double) async throws {
        try await withAudio(from: source) { audio in
            let input = try AVAudioFile(forReading: audio, commonFormat: .pcmFormatFloat32, interleaved: false)
            let format = input.processingFormat
            let writer = try AVAudioFile(forWriting: output, settings: format.settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
                throw EditError.message("Не удалось создать аудиобуфер.")
            }
            let rate = Float(format.sampleRate)
            let count = Int(format.channelCount)
            let amount = Float(strength)
            let highPass = exp(-2 * Float.pi * 85 / rate)
            let envelopeAttack = exp(-1 / (0.008 * rate))
            let envelopeRelease = exp(-1 / (0.12 * rate))
            var oldInput = [Float](repeating: 0, count: count)
            var oldOutput = oldInput
            var envelope: Float = 0
            var gain: Float = 1
            while input.framePosition < input.length {
                try Task.checkCancellation()
                try input.read(into: buffer)
                guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { break }
                for index in 0..<Int(buffer.frameLength) {
                    var peak: Float = 0
                    for channel in 0..<count {
                        let raw = channels[channel][index]
                        let filtered = highPass * (oldOutput[channel] + raw - oldInput[channel])
                        oldInput[channel] = raw
                        oldOutput[channel] = filtered
                        channels[channel][index] = raw * (1 - amount) + filtered * amount
                        peak = max(peak, abs(filtered))
                    }
                    let coefficient = peak > envelope ? envelopeAttack : envelopeRelease
                    envelope = coefficient * envelope + (1 - coefficient) * peak
                    let threshold = 0.008 + 0.026 * amount
                    let target = 1 - amount * 0.82 * max(0, 1 - envelope / threshold)
                    gain += (target - gain) * 0.004
                    for channel in 0..<count { channels[channel][index] *= gain }
                }
                try writer.write(from: buffer)
            }
            guard writer.framePosition > 0 else { throw EditError.message("В исходнике нет звука для очистки.") }
        }
    }

    static func reverseVideo(from source: URL, to output: URL) async throws -> Double {
        let asset = AVURLAsset(url: source)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw EditError.message("В исходнике нет видеодорожки.")
        }
        let dimensions = try await video.load(.naturalSize)
        let orientation = try await video.load(.preferredTransform)
        let oriented = CGRect(origin: .zero, size: dimensions).applying(orientation)
        let width = max(2, Int(abs(oriented.width)) / 2 * 2)
        let height = max(2, Int(abs(oriented.height)) / 2 * 2)
        let videoRange = try await video.load(.timeRange)
        let duration = videoRange.duration.seconds
        let nominal = try await video.load(.nominalFrameRate)
        let fps = nominal >= 10 && nominal <= 60 ? Double(nominal) : 30
        let frames = max(1, Int((duration * fps).rounded()))
        let work = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let reversedVideo = work.appendingPathComponent("reverse.mov")
        let writer = try AVAssetWriter(outputURL: reversedVideo, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(8_000_000, width * height * 8)]
        ])
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: settings)
        guard writer.canAdd(input) else { throw EditError.message("Кодировщик реверса недоступен.") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EditError.message("Не удалось запустить реверс.") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw EditError.message("Не удалось создать буфер кадров.") }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = timelineTime(0.06)
        generator.requestedTimeToleranceAfter = timelineTime(0.02)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let color = CGColorSpace(name: CGColorSpace.itur_709)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let first = videoRange.start.seconds
        for frame in 0..<frames {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? EditError.message("Запись реверса остановлена.") }
                try await Task.sleep(nanoseconds: 4_000_000)
            }
            let sourceTime = first + max(0, duration - (Double(frame) + 0.65) * duration / Double(frames))
            let image = try await generator.image(at: timelineTime(sourceTime)).image
            try autoreleasepool {
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
                guard let buffer else { throw EditError.message("Не удалось подготовить кадр.") }
                let picture = CIImage(cgImage: image).transformed(by: CGAffineTransform(
                    scaleX: Double(width) / Double(image.width), y: Double(height) / Double(image.height)
                ))
                context.render(picture, to: buffer, bounds: bounds, colorSpace: color)
                guard adaptor.append(buffer, withPresentationTime: timelineTime(Double(frame) * duration / Double(frames))) else {
                    throw writer.error ?? EditError.message("Не удалось записать кадр реверса.")
                }
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: timelineTime(duration))
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? EditError.message("Реверс не завершён.") }
        if (try await asset.loadTracks(withMediaType: .audio)).isEmpty {
            try FileManager.default.moveItem(at: reversedVideo, to: output)
            return duration
        }
        let audioURL = work.appendingPathComponent("reverse.caf")
        try await withAudio(from: source) { url in try reverseAudio(from: url, to: audioURL) }
        let composition = AVMutableComposition()
        for (url, kind) in [(reversedVideo, AVMediaType.video), (audioURL, AVMediaType.audio)] {
            let part = AVURLAsset(url: url)
            guard let sourceTrack = try await part.loadTracks(withMediaType: kind).first,
                  let target = composition.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw EditError.message("Не удалось приложить звук к реверсу.")
            }
            let trackRange = try await sourceTrack.load(.timeRange)
            try target.insertTimeRange(CMTimeRange(start: trackRange.start, duration: min(trackRange.duration, timelineTime(duration))),
                                        of: sourceTrack, at: .zero)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw EditError.message("Не удалось собрать реверс.")
        }
        session.outputURL = output
        session.outputFileType = .mov
        await session.export()
        try Task.checkCancellation()
        guard session.status == .completed else { throw session.error ?? EditError.message("Не удалось сохранить реверс.") }
        return duration
    }

    private static func reverseAudio(from source: URL, to output: URL) throws {
        let reader = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = reader.processingFormat
        let writer = try AVAudioFile(forWriting: output, settings: format.settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        let capacity = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)) else {
            throw EditError.message("Не удалось создать аудиобуфер реверса.")
        }
        var end = reader.length
        while end > 0 {
            try Task.checkCancellation()
            let start = max(0, end - AVAudioFramePosition(capacity))
            reader.framePosition = start
            try reader.read(into: buffer, frameCount: AVAudioFrameCount(end - start))
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            for channel in 0..<Int(format.channelCount) {
                let pointer = channels[channel]
                let size = Int(buffer.frameLength)
                for index in 0..<(size / 2) {
                    let opposite = size - 1 - index
                    let sample = pointer[index]
                    pointer[index] = pointer[opposite]
                    pointer[opposite] = sample
                }
            }
            try writer.write(from: buffer)
            end = start
        }
    }

    @MainActor
    static func voiceover(_ text: String, to url: URL) async throws {
        let utterance = AVSpeechUtterance(string: text)
        let cyrillic = text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
        guard let voice = AVSpeechSynthesisVoice(language: cyrillic ? "ru-RU" : "en-US") else {
            throw EditError.message("Установите нужный язык системного голоса в настройках iOS.")
        }
        utterance.voice = voice
        let synthesizer = AVSpeechSynthesizer()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let lock = NSLock()
            var file: AVAudioFile?
            var finished = false
            var wroteAudio = false
            synthesizer.write(utterance) { buffer in
                lock.lock()
                defer { lock.unlock() }
                guard !finished, let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    finished = true
                    file = nil
                    if wroteAudio { continuation.resume() }
                    else { continuation.resume(throwing: EditError.message("Системный голос не вернул аудио.")) }
                    return
                }
                do {
                    if file == nil {
                        file = try AVAudioFile(forWriting: url, settings: pcm.format.settings,
                                               commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                    }
                    try file?.write(from: pcm)
                    wroteAudio = true
                } catch {
                    finished = true
                    file = nil
                    continuation.resume(throwing: error)
                }
            }
        }
        _ = synthesizer.isSpeaking
    }

    static func ingest(_ url: URL, into directory: URL, audioOnly: Bool = false) async throws -> Clip {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let base = directory.appendingPathComponent(UUID().uuidString)
        let local = url.pathExtension.isEmpty ? base : base.appendingPathExtension(url.pathExtension)
        let file = local.lastPathComponent
        do {
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
                do { try FileManager.default.copyItem(at: source, to: local) }
                catch { copyError = error }
            }
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }
            if !audioOnly, UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                guard let image = CIImage(contentsOf: local, options: [.applyOrientationProperty: true]) else {
                    throw EditError.message("Формат изображения не поддерживается.")
                }
                var clip = Clip(file: file, name: url.deletingPathExtension().lastPathComponent,
                                kind: .image, sourceLength: 3, sourceEnd: 3)
                clip.sourceFrameSize = image.extent.size
                return clip
            }
            let asset = AVURLAsset(url: local)
            let video = audioOnly ? nil : try await asset.loadTracks(withMediaType: .video).first
            let audio = if audioOnly {
                (try? await asset.loadTracks(withMediaType: .audio))?.first
            } else {
                try await asset.loadTracks(withMediaType: .audio).first
            }
            if audioOnly {
                if let audio, let range = try? await audio.load(.timeRange),
                   range.end.seconds.isFinite, range.end.seconds >= 0.04 {
                    return Clip(file: file, name: url.deletingPathExtension().lastPathComponent,
                                kind: .audio, sourceLength: range.end.seconds, sourceStart: max(0, range.start.seconds),
                                sourceEnd: range.end.seconds)
                }
                let normalized = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
                do {
                    let seconds = try normalizeImportedAudio(local, to: normalized)
                    try? FileManager.default.removeItem(at: local)
                    return Clip(file: normalized.lastPathComponent, name: url.deletingPathExtension().lastPathComponent,
                                kind: .audio, sourceLength: seconds, sourceEnd: seconds)
                } catch {
                    try? FileManager.default.removeItem(at: normalized)
                    if error is CancellationError { throw error }
                    throw EditError.message("Не удалось прочитать звук из «\(url.lastPathComponent)»: \(error.localizedDescription)")
                }
            }
            let length: Double
            if video == nil, let audio { length = try await audio.load(.timeRange).end.seconds }
            else { length = try await asset.load(.duration).seconds }
            guard (video != nil || audio != nil), length.isFinite, length >= 0.04 else {
                throw EditError.message(audioOnly ? "В выбранном файле нет читаемой аудиодорожки."
                                                  : "Файл не содержит читаемого видео или звука.")
            }
            var clip = Clip(file: file, name: url.deletingPathExtension().lastPathComponent,
                            kind: video != nil ? .video : .audio, sourceLength: length, sourceEnd: length)
            if let video {
                clip.sourceFPS = try await video.load(.nominalFrameRate)
                clip.sourceFrameSize = try await RenderPlan.sourceSize(video, rotation: 0)
            }
            clip.hasSourceAudio = audio != nil
            return clip
        } catch {
            try? FileManager.default.removeItem(at: local)
            throw error
        }
    }

    private static func normalizeImportedAudio(_ input: URL, to output: URL) throws -> Double {
        let source = try AVAudioFile(forReading: input)
        let format = source.processingFormat
        let destination = try AVAudioFile(forWriting: output, settings: format.settings,
                                          commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else {
            throw EditError.message("Не удалось выделить буфер для чтения аудио.")
        }
        var frames: Int64 = 0
        while source.framePosition < source.length {
            try Task.checkCancellation()
            try source.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            try destination.write(from: buffer)
            frames += Int64(buffer.frameLength)
        }
        let seconds = Double(frames) / format.sampleRate
        guard seconds.isFinite, seconds >= 0.04 else { throw EditError.message("Аудиофайл пуст.") }
        return seconds
    }

    static func beats(_ url: URL, for clip: Clip, limit: Double) throws -> [Marker] {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else { return [] }
        file.framePosition = min(file.length, AVAudioFramePosition(clip.sourceStart * rate))
        let end = min(file.length, AVAudioFramePosition(clip.sourceTime(at: limit) * rate))
        var baseline: Float = 0
        var previous: Float = 0
        var last = -1.0
        var markers: [Marker] = []
        while file.framePosition < end {
            try Task.checkCancellation()
            let time = clip.elapsed(at: Double(file.framePosition) / rate) + clip.position
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(end - file.framePosition, 1024)))
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            var energy: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                for i in 0..<Int(buffer.frameLength) {
                    let value = channels[channel][i]
                    energy += value * value
                }
            }
            let rms = sqrt(energy / Float(buffer.frameLength * buffer.format.channelCount))
            if rms > max(0.012, baseline * 1.45), rms > previous * 1.18, time - last >= 0.2 {
                markers.append(Marker(time: max(0, time), detected: true))
                last = time
            }
            baseline += (rms - baseline) * 0.06
            previous = rms
        }
        return markers
    }

    static func hasAudio(at url: URL) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        return !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
    }

    static func withAudio<T>(from url: URL, action: (URL) async throws -> T) async throws -> T {
        let asset = AVURLAsset(url: url)
        if (try await asset.loadTracks(withMediaType: .video)).isEmpty { return try await action(url) }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw EditError.message("Не удалось извлечь звук.")
        }
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        defer { try? FileManager.default.removeItem(at: file) }
        session.outputURL = file
        session.outputFileType = .m4a
        await session.export()
        guard session.status == .completed else { throw session.error ?? EditError.message("В видео нет доступной звуковой дорожки.") }
        return try await action(file)
    }

    static func transcribe(_ url: URL, clip: Clip, language: SubtitleLanguage) async throws -> [Caption] {
        try await withAudio(from: url) { try await transcribeAudio($0, clip: clip, language: language) }
    }

    private static func transcribeAudio(_ url: URL, clip: Clip, language: SubtitleLanguage) async throws -> [Caption] {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw EditError.message("Разрешите распознавание речи в настройках iOS.")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language.rawValue)),
              recognizer.supportsOnDeviceRecognition else {
            throw EditError.message("Язык «\(language.title)» недоступен для локального распознавания на этом устройстве.")
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Caption], Error>) in
            let lock = NSLock()
            var finished = false
            recognizer.recognitionTask(with: request) { result, error in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                if let error {
                    finished = true
                    continuation.resume(throwing: error)
                } else if let result, result.isFinal {
                    finished = true
                    var captions: [Caption] = []
                    var current: Caption?
                    for segment in result.bestTranscription.segments {
                        let start = max(clip.sourceStart, segment.timestamp)
                        let end = min(clip.sourceEnd, segment.timestamp + max(segment.duration, 0.20))
                        guard start < end else { continue }
                        if var line = current, end - line.start <= 3,
                           line.text.count + segment.substring.count < 50, start - line.end < 0.65 {
                            let location = line.text.utf16.count + 1
                            line.text += " " + segment.substring
                            line.words = (line.words ?? []) + [CaptionWord(start: start, end: end, location: location,
                                                                           length: segment.substring.utf16.count)]
                            line.end = end
                            current = line
                        } else {
                            if let current { captions.append(current) }
                            current = Caption(clipID: clip.id, text: segment.substring, start: start, end: end)
                            current?.words = [CaptionWord(start: start, end: end, location: 0, length: segment.substring.utf16.count)]
                        }
                    }
                    if let current { captions.append(current) }
                    continuation.resume(returning: captions)
                }
            }
        }
    }
}

// Gives the composition a real stream to drive still-image segments.
actor StillClock {
    static let shared = StillClock()
    private var creation: Task<URL, Error>?

    func url() async throws -> URL {
        if let creation {
            let existing = try await creation.value
            if FileManager.default.fileExists(atPath: existing.path) { return existing }
        }
        let task = Task { try await Self.create() }
        creation = task
        do { return try await task.value }
        catch { creation = nil; throw error }
    }

    private static func create() async throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent("Ritmokadr-clock-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var finished = false
        defer { if !finished { writer.cancelWriting(); try? FileManager.default.removeItem(at: url) } }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
        ])
        guard writer.canAdd(input) else { throw EditError.message("Не удалось подготовить фото.") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EditError.message("Не удалось подготовить фото.") }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw EditError.message("Нет буфера кадра для фото.") }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard let buffer else { throw EditError.message("Нет буфера кадра для фото.") }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let address = CVPixelBufferGetBaseAddress(buffer) {
            memset(address, 0, CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for frame in 0..<2 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? EditError.message("Не удалось подготовить фото.") }
                try await Task.sleep(nanoseconds: 4_000_000)
            }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 2)) else {
                throw writer.error ?? EditError.message("Не удалось записать кадр для фото.")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EditError.message("Не удалось завершить подготовку фото.") }
        finished = true
        return url
    }
}

enum Exporter {
    static func write(_ plan: RenderPlan, to output: URL, timeRange: CMTimeRange? = nil,
                      validateFrameRate: Bool = false, progress: @escaping (Double) -> Void) async throws {
        try Task.checkCancellation()
        if plan.cancellation?.isCancelled == true { throw CancellationError() }
        let reader = try AVAssetReader(asset: plan.asset)
        let range = timeRange ?? CMTimeRange(start: .zero, duration: plan.duration)
        if timeRange != nil || CMTimeCompare(plan.asset.duration, plan.duration) > 0 {
            reader.timeRange = range
        }
        plan.cancellation?.onCancel {
            DispatchQueue.global(qos: .userInitiated).async { reader.cancelReading() }
        }
        defer { plan.cancellation?.onCancel(nil) }
        let size = plan.video.renderSize
        let pixelFormat = plan.profile.main10
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        let video = AVAssetReaderVideoCompositionOutput(videoTracks: plan.asset.tracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat])
        video.videoComposition = plan.video
        video.alwaysCopiesSampleData = false
        guard reader.canAdd(video) else { throw EditError.message("Экспорт видеодорожки недоступен.") }
        reader.add(video)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: plan.profile.main10 ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: plan.color.primaries,
                AVVideoTransferFunctionKey: plan.color.transfer,
                AVVideoYCbCrMatrixKey: plan.color.matrix
            ]
        ]
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: plan.bitrate,
            AVVideoExpectedSourceFrameRateKey: 1 / plan.video.frameDuration.seconds
        ]
        if plan.profile.main10 { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
        videoSettings[AVVideoCompressionPropertiesKey] = compression
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.mediaTimeScale = timelineScale
        guard writer.canAdd(videoInput) else { throw EditError.message("Кодировщик выбранного профиля недоступен.") }
        writer.add(videoInput)
        var streams: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(video, videoInput)]
        let tracks = plan.asset.tracks(withMediaType: .audio)
        if !tracks.isEmpty {
            let audio = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false
            ])
            audio.audioMix = plan.audio
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000
            ])
            guard reader.canAdd(audio), writer.canAdd(audioInput) else {
                throw EditError.message("Кодировщик AAC недоступен.")
            }
            reader.add(audio)
            writer.add(audioInput)
            streams.append((audio, audioInput))
        }
        var succeeded = false
        defer {
            if !succeeded {
                reader.cancelReading()
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: output)
            }
        }
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? EditError.message("Не удалось начать экспорт.")
        }
        writer.startSession(atSourceTime: range.start)
        var ended = Set<Int>()
        var writtenFrames = 0
        while ended.count < streams.count {
            try Task.checkCancellation()
            if plan.cancellation?.isCancelled == true { throw CancellationError() }
            if reader.status == .failed || writer.status == .failed {
                throw reader.error ?? writer.error ?? EditError.message("Экспорт прерван.")
            }
            var advanced = false
            for (index, stream) in streams.enumerated() where !ended.contains(index) && stream.1.isReadyForMoreMediaData {
                advanced = true
                guard let sample = stream.0.copyNextSampleBuffer() else {
                    stream.1.markAsFinished()
                    ended.insert(index)
                    continue
                }
                if index == 0, plan.profile.main10,
                   sample.imageBuffer.map(CVPixelBufferGetPixelFormatType) != pixelFormat {
                    throw EditError.message("Система не предоставила 10-битный кадр для экспорта Main10.")
                }
                guard stream.1.append(sample) else { throw writer.error ?? EditError.message("Не удалось записать данные.") }
                if index == 0 {
                    writtenFrames += CMSampleBufferGetNumSamples(sample)
                    plan.audit?.appended(sample)
                    progress(min(0.99, (sample.presentationTimeStamp.seconds - range.start.seconds) / range.duration.seconds))
                }
            }
            if !advanced { try await Task.sleep(nanoseconds: 4_000_000) }
        }
        guard writtenFrames > 0, reader.status == .completed else { throw reader.error ?? EditError.message("Чтение исходников было прервано.") }
        writer.endSession(atSourceTime: range.end)
        await writer.finishWriting()
        try Task.checkCancellation()
        if plan.cancellation?.isCancelled == true { throw CancellationError() }
        guard writer.status == .completed else { throw writer.error ?? EditError.message("Не удалось завершить экспорт.") }
        if validateFrameRate {
            try await verifyFrameRate(of: output, frameDuration: plan.video.frameDuration, duration: range.duration,
                                      writtenFrames: writtenFrames, cancellation: plan.cancellation)
        }
        succeeded = true
        progress(1)
    }

    private static func verifyFrameRate(of url: URL, frameDuration: CMTime, duration: CMTime,
                                        writtenFrames: Int, cancellation: ExportCancellation?) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw EditError.message("В готовом файле нет видеодорожки.")
        }
        let step = frameDuration.seconds
        let videoDuration = try await track.load(.timeRange).duration.seconds
        guard videoDuration.isFinite, abs(videoDuration - duration.seconds) <= step + 0.001 else {
            throw EditError.message("Длительность видео после кодирования не совпала с таймлайном.")
        }
        let reader = try AVAssetReader(asset: asset)
        // Inspect encoded sample timing without decoding the images a second time.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw EditError.message("Не удалось проверить частоту кадров файла.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? EditError.message("Не удалось прочитать частоту кадров файла.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var firstTimestamp: Double?
        var earliest = Double.infinity
        var latest = -Double.infinity
        var count = 0
        var alignsWithFrameGrid = true
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            if cancellation?.isCancelled == true { throw CancellationError() }
            for index in 0..<CMSampleBufferGetNumSamples(sample) {
                var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
                let status = CMSampleBufferGetSampleTimingInfo(sample, at: index, timingInfoOut: &timing)
                let timestamp = timing.presentationTimeStamp.seconds
                guard status == 0, timestamp.isFinite else {
                    throw EditError.message("Не удалось проверить таймкоды кадров готового файла.")
                }
                let origin = firstTimestamp ?? timestamp
                firstTimestamp = origin
                let frameIndex = (timestamp - origin) / step
                alignsWithFrameGrid = alignsWithFrameGrid && abs(frameIndex - frameIndex.rounded()) < 0.05
                earliest = min(earliest, timestamp)
                latest = max(latest, timestamp)
                count += 1
            }
            if count.isMultiple(of: 240) { await Task.yield() }
        }
        guard reader.status == .completed else { throw reader.error ?? EditError.message("Не удалось дочитать таймкоды кадров.") }
        let expectedCount = max(1, Int((duration.seconds / step).rounded(.up)))
        guard count == writtenFrames, abs(count - expectedCount) <= 1, alignsWithFrameGrid,
              abs((latest - earliest) / step - Double(count - 1)) < 0.05 else {
            let fps = (1 / step).formatted(.number.precision(.fractionLength(0...2)))
            throw EditError.message("Готовый файл не выдержал выбранную частоту \(fps) кадр/с.")
        }
    }

    static func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw EditError.message("Разрешите добавление видео в «Фото» в настройках iOS.") }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}

#if DEBUG
enum ExportSmoke {
    static func generateEffectPreviews() async {
        let output = URL.documentsDirectory.appendingPathComponent("GeneratedEffectPreviews")
        let inputs = URL.documentsDirectory.appendingPathComponent("EffectInputs")
        let report = URL.documentsDirectory.appendingPathComponent("EffectPreviews.txt")
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let fps = 12
            let frameCount = 24
            let size = CGSize(width: 192, height: 94)
            let bounds = CGRect(origin: .zero, size: size)
            let context = CIContext(options: [.cacheIntermediates: false])
            var sources: [String: [CIImage]] = [:]
            for name in ["motion", "lights"] {
                let asset = AVURLAsset(url: inputs.appendingPathComponent("\(name).mp4"))
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                var frames: [CIImage] = []
                for frame in 0...frameCount / 2 {
                    let result = try await generator.image(at: timelineTime(Double(frame) / Double(fps)))
                    frames.append(CIImage(cgImage: result.image))
                }
                sources[name] = frames
            }
            var results: [String] = []
            for effect in VideoEffect.allCases {
                guard let frames = sources[effect == .bloom ? "lights" : "motion"] else {
                    throw EditError.message("Missing preview source for \(effect.id)")
                }
                func sample(_ index: Int, applyingEffect: Bool = true) -> CIImage {
                    let original = frames[min(index, frameCount - index)]
                    let impulse = effect == .glitch && !(3..<21).contains(index)
                    let processed = applyingEffect && !impulse
                        ? MaterialRenderer.effect(effect, strength: VideoEffect.defaultIntensity,
                                                  image: original, time: Double(index) / Double(fps))
                        : original
                    return processed.cropped(to: original.extent)
                        .transformed(by: CGAffineTransform(scaleX: size.width / original.extent.width,
                                                           y: size.height / original.extent.height))
                        .cropped(to: bounds)
                }
                guard let poster = context.createCGImage(sample(0), from: bounds),
                      let jpeg = UIImage(cgImage: poster).jpegData(compressionQuality: 0.85),
                      let original = context.createCGImage(sample(12, applyingEffect: false), from: bounds),
                      let rendered = context.createCGImage(sample(12), from: bounds) else {
                    throw EditError.message("Could not render \(effect.id)")
                }
                try require(frameSamples(original) != frameSamples(rendered), "No visible frame change: \(effect.id)")
                let movie = output.appendingPathComponent("\(effect.previewName).mp4")
                try jpeg.write(to: output.appendingPathComponent("\(effect.previewName).jpg"))
                try await writeDiagnosticVideo(to: movie, size: size, frames: frameCount, fps: fps,
                                               bitrate: 140_000, keyframeInterval: fps) { sample($0) }
                let asset = AVURLAsset(url: movie)
                let video = try await asset.loadTracks(withMediaType: .video)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                let duration = try await asset.load(.duration).seconds
                try require(video.count == 1 && audio.isEmpty && abs(duration - 2) < 0.09, "Invalid loop: \(effect.id)")
                results.append(effect.previewName)
            }
            try ("PASS \(results.count) rendered loops\n" + results.joined(separator: "\n"))
                .write(to: report, atomically: true, encoding: .utf8)
        } catch {
            try? "FAIL \(error)".write(to: report, atomically: true, encoding: .utf8)
        }
    }

    static func timelineDemoProject(media: URL) async throws -> EditProject {
        var project = EditProject()
        project.name = "Проверка таймлайна"
        project.canvas = .landscape
        let size = CGSize(width: 640, height: 360)
        for (index, color) in [UIColor.systemTeal, .systemOrange, .systemPurple].enumerated() {
            let url = media.appendingPathComponent("timeline-\(UUID().uuidString).mp4")
            try await writeDiagnosticVideo(to: url, size: size, frames: 48, fps: 24, bitrate: 1_500_000) { frame in
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    color.setFill()
                    UIBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
                    UIColor.white.setFill()
                    UIBezierPath(ovalIn: CGRect(x: 70 + CGFloat(frame) * 8, y: 130, width: 100, height: 100)).fill()
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor.white
                    ]
                    ("Клип \(index + 1)" as NSString).draw(at: CGPoint(x: 30, y: 30), withAttributes: attrs)
                }
                guard let frame = image.cgImage else { throw EditError.message("Не удалось создать кадр проверки.") }
                return CIImage(cgImage: frame)
            }
            project.primary.append(Clip(file: url.lastPathComponent, name: "Клип \(index + 1)", kind: .video,
                                        sourceLength: 2, sourceEnd: 2))
        }
        let audioURL = media.appendingPathComponent("timeline-\(UUID().uuidString).caf")
        try waveformFixture(to: audioURL)
        project.audio = [Clip(file: audioURL.lastPathComponent, name: "Пауза и удар", kind: .audio,
                              sourceLength: 4, sourceEnd: 4)]
        return project
    }

    static func run() async {
        let report = URL.documentsDirectory.appendingPathComponent("ExportSmoke.txt")
        let progress = URL.documentsDirectory.appendingPathComponent("ExportSmokeProgress.txt")
        try? "Started".write(to: progress, atomically: true, encoding: .utf8)
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let split = ComparisonSplit()
            let comparisonCanvas = CGRect(x: 120, y: 30, width: 800, height: 450)
            try require(split.processedRegion(in: comparisonCanvas) == CGRect(x: 520, y: 30, width: 400, height: 450),
                        "Comparison did not start in the center of the video")
            split.position = 0.25
            try require(split.processedRegion(in: comparisonCanvas) == CGRect(x: 320, y: 30, width: 600, height: 450),
                        "Comparison did not follow the moved divider")
            split.position = 1.5
            try require(split.processedRegion(in: comparisonCanvas).width == 0,
                        "Comparison did not clamp the divider to the video edge")
            let source = folder.appendingPathComponent("source.mov")
            try await fixtureVideo(to: source)
            try await verifySourceSlipExport(in: folder)
            let wideSource = folder.appendingPathComponent("wide.mov")
            try await fixtureVideo(to: wideSource, width: 320, height: 136)
            let wideClip = try await Media.ingest(wideSource, into: folder, audioOnly: false)
            var sourceCanvas = EditProject()
            sourceCanvas.addImportedVisual(wideClip, overlay: false)
            let widePreview = try await RenderPlan.make(sourceCanvas, media: folder, preview: true)
            try require(wideClip.sourceFrameSize == CGSize(width: 320, height: 136)
                        && sourceCanvas.canvasSize == CGSize(width: 1920, height: 816)
                        && widePreview.video.renderSize == sourceCanvas.canvasSize
                        && OutputProfile.qhd.dimensions(canvas: sourceCanvas.canvasSize) == CGSize(width: 2560, height: 1088),
                        "A widescreen source did not set the native aspect ratio for preview and QHD")
            let reverse = folder.appendingPathComponent("reverse.mov")
            let duration = try await Media.reverseVideo(from: source, to: reverse)
            let clip = Clip(file: "reverse.mov", name: "Synthetic reverse", kind: .video, sourceLength: duration, sourceEnd: duration)
            var keyed = clip
            keyed.motion = [MotionKey(sourceTime: 0, x: 0, y: 0, zoom: 1, opacity: 1, outgoingCurve: .easeIn),
                            MotionKey(sourceTime: duration, x: 1, y: 0, zoom: 2, opacity: 1)]
            try require(abs(keyed.motion(at: duration / 2).x - 0.125) < 0.001 && keyed.motion(at: duration).zoom == 2,
                        "A keyframe curve did not affect interpolation or moved its endpoint")
            try verifyMotionCurves(using: clip)
            try verifyRippleDeletion()
            try verifyGroupedTimeline()
            try verifySourceSlip()
            var customSpeed = SpeedCurve.ramp
            customSpeed.middlePosition = 0.3
            try require(abs(customSpeed.multiplier(at: 0.3) - customSpeed.middle) < 0.001 &&
                        abs(customSpeed.reversed().multiplier(at: 0.7) - customSpeed.middle) < 0.001,
                        "Dragging or reversing the middle speed point changed its value")
            var studio = SpeedCurve.custom([1, 0.5, 2, 1, 1])
            studio.sourceWindow = [duration * 0.25, duration * 0.75]
            keyed.sourceStart = duration * 0.25
            keyed.sourceEnd = duration * 0.75
            keyed.speedCurve = studio
            let studioPoint = duration * 0.375
            try require(studio.points.count == 5 && keyed.speedSegments.count == 24
                        && abs(keyed.sourceTime(at: keyed.elapsed(at: studioPoint)) - studioPoint) < 0.001,
                        "The speed studio lost a point or mapped the trimmed clip incorrectly")
            let first = try await MotionAnalysis.image(clip, url: reverse, at: 0.1)
            let last = try await MotionAnalysis.image(clip, url: reverse, at: 0.9)
            let firstPixel = pixel(first)
            let lastPixel = pixel(last)
            try require(firstPixel[2] > firstPixel[0] + 45 && lastPixel[0] > lastPixel[2] + 45,
                        "Reverse did not swap the blue and red sections")

            let audio = folder.appendingPathComponent("original.caf")
            try fixtureAudio(to: audio)
            let imported = try await Media.ingest(audio, into: folder, audioOnly: true)
            try require(imported.kind == .audio && imported.length >= 0.9, "Audio import did not produce an editable clip")
            var audioOnly = EditProject()
            audioOnly.audio = [imported]
            let audioPreview = try await RenderPlan.make(audioOnly, media: folder, preview: true, interactiveTitles: true)
            try require(audioOnly.timelineDuration == imported.length && !audioPreview.asset.tracks(withMediaType: .audio).isEmpty,
                        "Imported sound is missing from an empty project's preview")
            let soundTrim = imported.trimming(leading: true, by: 0.25, position: 0, sequential: false).clip
            try require(abs(soundTrim.sourceStart - 0.25) < 0.001 && abs(soundTrim.position - 0.25) < 0.001,
                        "Leading sound trim did not preserve sync")
            let capped = imported.trimming(leading: false, by: -0.1, position: 0, sequential: false, visibleEnd: 0.6)
            try require(abs(capped.clip.length - 0.5) < 0.001, "Trailing sound handle did not track the visible boundary")
            let cleaned = folder.appendingPathComponent("clean.caf")
            try await Media.cleanSpeech(from: audio, to: cleaned, strength: 1)
            let dry = try rms(audio)
            let wet = try rms(cleaned)
            try require(wet < dry * 0.75 && wet > 0.00005, "Cleanup did not reduce the synthetic rumble")

            var project = EditProject()
            project.canvas = .landscape
            project.exportBitrate = 3
            var ramped = clip
            ramped.speedCurve = .ramp
            let time = ramped.elapsed(at: 0.43)
            try require(abs(ramped.sourceTime(at: time) - 0.43) < 0.001, "Speed-curve round trip failed")
            let shorter = ramped.trimming(leading: false, by: -0.2, position: 0, sequential: true).clip
            let restored = shorter.trimming(leading: false, by: 0.2, position: 0, sequential: true).clip
            try require(abs(shorter.length - (ramped.length - 0.2)) < 0.001 && abs(restored.length - ramped.length) < 0.001,
                        "Video handles did not trim and restore a speed-ramped source")
            project.primary = [ramped]
            var hdrProject = project
            hdrProject.exportSharpness = 0.4
            let hdrPlan = try await RenderPlan.make(hdrProject, media: folder, profile: .ultraHDRConversion)
            let hdrInstruction = hdrPlan.video.instructions.first as? FrameInstruction
            try require(hdrPlan.profile.main10 && hdrPlan.color == .hlg &&
                        hdrInstruction?.layers.first?.sourceColor == .sdr && hdrInstruction?.sharpness == 0.4,
                        "SDR conversion must use the 10-bit HLG compositor and keep export sharpening")
            var sound = imported
            sound.cleanAudioFile = "clean.caf"
            project.audio = [sound]
            SavedTemplate(id: UUID(), name: "Mono", canvas: .landscape, look: .mono,
                          intensity: 1, transition: 0).apply(to: &project)
            let plan = try await RenderPlan.make(project, media: folder, profile: .compact, backgroundSafe: true)
            let coverGenerator = AVAssetImageGenerator(asset: plan.asset)
            coverGenerator.videoComposition = plan.video
            let cover = try await coverGenerator.image(at: timelineTime(0.15)).image
            let coverPixel = pixel(cover)
            try require(coverPixel.max()! - coverPixel.min()! < 18 && coverPixel.max()! > 5,
                        "Could not generate an edited cover frame")
            let output = folder.appendingPathComponent("example.mp4")
            try? "Checking edited export timing".write(to: progress, atomically: true, encoding: .utf8)
            try await Exporter.write(plan, to: output, validateFrameRate: true) { _ in }
            let exported = AVURLAsset(url: output)
            try await verifyImportedVideoSound(output, media: folder)
            let actualDuration = try await exported.load(.duration).seconds
            try require(abs(actualDuration - project.duration) < 0.08, "Speed curve was not reflected in export duration")
            let outputVideo = try await exported.loadTracks(withMediaType: .video)
            let outputAudio = try await exported.loadTracks(withMediaType: .audio)
            try require(!outputVideo.isEmpty && !outputAudio.isEmpty, "Export is missing video or audio")
            let frame = try await MotionAnalysis.image(clip, url: output, at: 0.15)
            let gray = pixel(frame)
            try require(gray.max()! - gray.min()! < 18 && gray.max()! > 5, "Effect preset was not rendered into the MP4")
            var basic = EditProject()
            basic.canvas = .landscape
            let raw = Clip(file: "source.mov", name: "Native export", kind: .video, sourceLength: 1, sourceEnd: 0.25)
            basic.primary = [raw]
            let fast = try await RenderPlan.make(basic, media: folder, profile: .ultraH264)
            try require(fast.video.customVideoCompositorClass == nil && fast.video.renderSize == CGSize(width: 3840, height: 2160),
                        "A simple 4K clip did not use the native compositor")
            let ultra = folder.appendingPathComponent("4k.mp4")
            let started = Date()
            try await Exporter.write(fast, to: ultra) { _ in }
            let seconds = Date().timeIntervalSince(started)
            let check = AVURLAsset(url: ultra)
            let settings = try await check.loadTracks(withMediaType: .video)
            guard let video = settings.first else { throw EditError.message("Native 4K export lacks a video track") }
            let size = try await video.load(.naturalSize)
            try require(size == CGSize(width: 3840, height: 2160), "Native export is not 4K")
            var second = raw
            second.id = UUID()
            basic.primary.append(second)
            var left = Caption(clipID: raw.id, text: "Across the cut", start: 0, end: 0)
            left.placement = TitlePlacement(start: 0.05, end: 0.2)
            var right = Caption(clipID: raw.id, text: "Second row", start: 0, end: 0)
            right.placement = TitlePlacement(start: 0.08, end: 0.22)
            basic.captions = [left, right]
            basic.trimTitle(left.id, leading: false, to: 0.45)
            try require(basic.titleLanes.count == 2, "Overlapping titles did not receive independent lanes")
            try require(basic.titleRange(basic.captions[0])?.upperBound == 0.45, "Title could not be extended across the cut")
            try require(basic.subtitleFile().contains("00:00:00,450"), "Trimmed title timing was not exported to SRT")
            var trimCheck = basic
            trimCheck.trimTitle(left.id, leading: false, to: trimCheck.duration + 1)
            try require(trimCheck.titleRange(trimCheck.captions[0])?.upperBound == trimCheck.duration,
                        "Dragging past the project end did not stop at the last frame")
            let linked = Caption(clipID: raw.id, text: "Linked title", start: 0.05, end: 0.15)
            trimCheck.captions = [linked]
            trimCheck.trimTitle(linked.id, leading: false, to: trimCheck.duration)
            try require(trimCheck.titleRange(trimCheck.captions[0])?.upperBound == trimCheck.duration,
                        "A title linked to a source clip could not be extended to the project end")
            basic.captions[0].text = "TEST"
            basic.captions[0].palette = .lime
            basic.captions[0].size = 100
            basic.captions[0].canvasPosition = TitleCanvasPosition(x: 0.78, y: 0.25)
            basic.captions[0].canvasScale = 1.2
            basic.captions[0].canvasRotation = 180
            basic.primary[0].zoom = 0.5
            basic.primary[0].freeRotation = 90
            let reopened = try JSONDecoder().decode(EditProject.self, from: JSONEncoder().encode(basic))
            try require(reopened.captions == basic.captions && reopened.primary == basic.primary,
                        "Project reload lost canvas transformations")
            let titledPlan = try await RenderPlan.make(reopened, media: folder, profile: .compact)
            let titledURL = folder.appendingPathComponent("positioned-title.mp4")
            try await Exporter.write(titledPlan, to: titledURL) { _ in }
            let titledFrame = try await MotionAnalysis.image(raw, url: titledURL, at: 0.12)
            let extent = CGSize(width: titledFrame.width, height: titledFrame.height)
            let artwork = TitleArtwork.image(reopened.captions[0], canvas: extent)
            let titleRect = TitleArtwork.frame(reopened.captions[0], artwork: artwork.size, canvas: extent)
            guard let titleRegion = titledFrame.cropping(to: titleRect.integral),
                  let otherRegion = titledFrame.cropping(to: titleRect.offsetBy(dx: -extent.width * 0.55, dy: 0).integral) else {
                throw EditError.message("Could not read the exported title region")
            }
            try require(pixel(titleRegion)[1] > pixel(otherRegion)[1] + 10, "MP4 did not place the title at the saved coordinates")
            guard let vertical = titledFrame.cropping(to: CGRect(x: extent.width * 0.49, y: extent.height * 0.16,
                                                                   width: extent.width * 0.02, height: extent.height * 0.02)),
                  let outside = titledFrame.cropping(to: CGRect(x: extent.width * 0.68, y: extent.height * 0.49,
                                                               width: extent.width * 0.02, height: extent.height * 0.02)) else {
                throw EditError.message("Could not read the exported clip region")
            }
            try require(pixel(vertical)[0] > pixel(outside)[0] + 45, "MP4 did not apply video scaling and rotation")
            try await verifyExportResolutionWithSavedAI(in: folder, source: raw)
            try verifyAutomaticUpscalePolicy()
            try verifyTransitionPairBinding()
            try await verifyWaveform(in: folder)
            try SuperResolution(backgroundSafe: true).verifyInferenceTiles()
            try verifyVideoOrientation()
            try? "Checking 120 FPS and optical flow".write(to: progress, atomically: true, encoding: .utf8)
            try await verifyMotionAndFlow(in: folder, source: raw, progress: progress)
            try await verifyAnimatedExport(in: folder, source: raw)
            try await verifyPreviewProxy(in: folder)
            try verifyEffectKeysAndSpeechTiming(in: basic, audio: imported)
            try await verifyCatalog(in: folder, source: raw)
            try await verifyEffectPreviewBundle()
            try await verifyTextEffectExport(in: folder, source: raw)
            try await verifyAnimatedTitleExport(in: folder, source: raw)
            let result = "PASS: waveform silence, peak, trim, zoom and reopened cache; audio import and preview, automatic imported sound separation and independent deletion, audio and video trim, reverse, speech cleanup, speed curve, catalog effect, cover, MP4 audio/video, native 4K H.264 (0.25 s source in \(seconds) s), independent title lanes, trims across cuts and saved title position and animated keyframes in MP4. 2K AI selection, 2K MP4 and native 4K input bypass. SDR proxy preview with original-only export and comparison. Offline catalog: bundled fonts and script glyph checks, 50 text entrances, six independent credits entries, eight effect variants in MP4, animated title in 1080p and 4K H.264, 16 styles, 10 transitions, 12 video effects, 12 filters, 6 templates, 2 exported projects."
            try result.write(to: report, atomically: true, encoding: .utf8)
        } catch {
            try? "FAIL: \(error.localizedDescription)".write(to: report, atomically: true, encoding: .utf8)
        }
    }

    private static func verifyVideoOrientation() throws {
        let size = CGSize(width: 160, height: 90)
        let portrait = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 90, ty: 0)
        let converted = RenderPlan.coreImageOrientation(portrait, size: size)
        let topLeft = CGPoint(x: 0, y: 90).applying(converted)
        let bottomRight = CGPoint(x: 160, y: 0).applying(converted)
        try require(topLeft == CGPoint(x: 90, y: 160) && bottomRight == .zero,
                    "Portrait track metadata rotated the canvas the wrong way")
        let mirrored = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 160, ty: 0)
        let mirroredPoint = CGPoint(x: 10, y: 70).applying(RenderPlan.coreImageOrientation(mirrored, size: size))
        try require(mirroredPoint == CGPoint(x: 150, y: 70), "Mirrored track metadata was lost")
        try require(RenderPlan.coreImageOrientation(.identity, size: size) == .identity,
                    "An ordinary video frame changed orientation")
    }

    private static func verifyImportedVideoSound(_ source: URL, media: URL) async throws {
        var video = try await Media.ingest(source, into: media)
        try require(video.kind == .video && video.hasSourceAudio == true, "Video import lost metadata for embedded sound")
        video.sourceStart = 0.1
        video.sourceEnd = min(0.55, video.sourceEnd)
        video.speed = 0.8
        var project = EditProject()
        project.addImportedVisual(video, overlay: false)
        guard let sound = project.audio.first else { throw EditError.message("Import did not create an audio clip") }
        try require(project.audio.count == 1 && project.primary[0].sourceAudioDetached == true &&
                    sound.position == 0 && abs(sound.length - video.length) < 0.001 && sound.sourceStart == video.sourceStart,
                    "Imported sound did not preserve the trim, speed, or timing")
        let plan = try await RenderPlan.make(project, media: media, profile: .compact)
        let tracks = try await plan.asset.loadTracks(withMediaType: .audio)
        try require(tracks.count == 1, "Detached sound was duplicated or missing from the mix")
        var onlyVideo = project
        onlyVideo.removeClip(sound.id)
        let silent = try await RenderPlan.make(onlyVideo, media: media, profile: .compact)
        let afterRemovingSound = try await silent.asset.loadTracks(withMediaType: .audio)
        try require(onlyVideo.primary.count == 1 && afterRemovingSound.isEmpty, "Deleting the sound removed or unmuted the video")
        project.removeClip(video.id)
        let soundOnly = try await RenderPlan.make(project, media: media, preview: true, interactiveTitles: true)
        let remaining = try await soundOnly.asset.loadTracks(withMediaType: .audio)
        try require(project.primary.isEmpty && project.audio.map(\.id) == [sound.id] && remaining.count == 1,
                    "Deleting the video also removed its independent sound")
    }

    private static func verifyExportResolutionWithSavedAI(in folder: URL, source: Clip) async throws {
        var project = EditProject()
        project.canvas = .landscape
        var clip = source
        clip.sourceEnd = 0.16
        clip.aiModelOverride = .esr2
        project.primary = [clip]
        let hasModel: (UpscaleModel) -> Bool = { $0 == .esr2 }
        let native = RenderPlan.upscaleDecision(project, clip: clip, profile: .ultraH264,
                                                size: CGSize(width: 3840, height: 2160), modelAvailable: hasModel)
        let qhd = RenderPlan.upscaleDecision(project, clip: clip, profile: .qhd,
                                             size: CGSize(width: 1920, height: 1080), modelAvailable: { $0 == .esr2 })
        let smallSource = CGSize(width: 848, height: 464)
        let smallManual = RenderPlan.upscaleDecision(project, clip: clip, profile: .qhd,
                                                     size: smallSource, modelAvailable: hasModel)
        var smallAutoClip = clip
        smallAutoClip.aiModelOverride = .automatic
        let smallAuto = RenderPlan.upscaleDecision(project, clip: smallAutoClip, profile: .ultraH264,
                                                   size: smallSource, modelAvailable: { $0 == .esr4 })
        try require(smallManual.model == .esr2 && smallAuto.model == .esr4,
                    "RealESRGAN did not accept the 848×464 input for 2K and 4K")
        let sourceAtTarget = RenderPlan.upscaleDecision(project, clip: clip, profile: .qhd,
                                                       size: CGSize(width: 2560, height: 1440), modelAvailable: hasModel)
        try require(native.model == .esr2 && qhd.model == .esr2 && sourceAtTarget.model == .esr2,
                    "Manual AI choice was dropped for a 2K or 4K source")
        project.canvas = .portrait
        let portrait = RenderPlan.upscaleDecision(project, clip: clip, profile: .main10SDR,
                                                  size: CGSize(width: 2160, height: 3840), modelAvailable: hasModel)
        let unsupported = RenderPlan.upscaleDecision(project, clip: clip, profile: .main10SDR,
                                                     size: CGSize(width: 3000, height: 5000), modelAvailable: hasModel)
        var automatic = clip
        automatic.aiModelOverride = .automatic
        let autoNative = RenderPlan.upscaleDecision(project, clip: automatic, profile: .main10SDR,
                                                    size: CGSize(width: 2160, height: 3840), modelAvailable: hasModel)
        try require(portrait.model == .esr2 && unsupported.error != nil && autoNative.model == nil && autoNative.note != nil,
                    "Manual portrait AI, input limits, or automatic native-resolution bypass failed")
        project.canvas = .landscape
        project.aiSkipIncompatible = true
        do {
            _ = try await RenderPlan.make(project, media: folder, profile: .compatible)
            throw EditError.message("Manual selection silently switched to ordinary scaling")
        } catch {
            try require(error.localizedDescription.contains("2K"), "Manual model did not report an incompatible profile")
        }
        project.primary[0].aiModelOverride = .automatic
        let plan = try await RenderPlan.make(project, media: folder, profile: .qhd)
        let output = folder.appendingPathComponent("qhd-with-saved-ai.mp4")
        try await Exporter.write(plan, to: output) { _ in }
        let asset = AVURLAsset(url: output)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw EditError.message("2K output did not contain video")
        }
        let size = try await track.load(.naturalSize)
        try require(size == CGSize(width: 2560, height: 1440) && project.requestedModel(for: clip) == .esr2,
                    "2K export changed the output dimensions or the saved AI choice")
    }

    private static func verifySourceSlipExport(in folder: URL) async throws {
        let clip = Clip(file: "source.mov", name: "Slip fixture", kind: .video, sourceLength: 1, sourceEnd: 0.25)
        var first = clip
        first.id = UUID()
        first.transition = 0.05
        var middle = clip
        middle.id = UUID()
        middle.transition = 0.05
        var last = clip
        last.id = UUID()
        var project = EditProject()
        project.canvas = .landscape
        project.primary = [first, middle, last]
        let changed = try project.slippingSource(of: middle.id, by: 0.6)
        let time = timelineTime((project.offset(of: middle.id) ?? 0) + 0.125)
        let before = try await RenderPlan.make(project, media: folder, profile: .compact, preview: true)
        let reference = AVAssetImageGenerator(asset: before.asset)
        reference.videoComposition = before.video
        reference.requestedTimeToleranceBefore = .zero
        reference.requestedTimeToleranceAfter = .zero
        let original = pixel(try await reference.image(at: time).image)
        let plan = try await RenderPlan.make(changed, media: folder, profile: .compact)
        let file = folder.appendingPathComponent("source-slip.mp4")
        try await Exporter.write(plan, to: file) { _ in }
        let result = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        result.requestedTimeToleranceBefore = .zero
        result.requestedTimeToleranceAfter = .zero
        let exported = pixel(try await result.image(at: time).image)
        try require(original[0] > original[2] + 40 && exported[2] > exported[0] + 40,
                    "Source slip did not export the newly selected source frames")
    }

    private static func verifySourceSlip() throws {
        var project = EditProject()
        var before = Clip(file: "before.mov", name: "Before", kind: .video, sourceLength: 4, sourceEnd: 4)
        before.transition = 0.3
        var item = Clip(file: "slip.mov", name: "Slip", kind: .video, sourceLength: 9, sourceStart: 2, sourceEnd: 6)
        item.transition = 0.4
        item.transitionMaterial = .slide
        item.transitionDirection = .right
        item.speedCurve = .custom([0.6, 1.7, 0.5, 1])
        item.motion = [MotionKey(sourceTime: 3, x: 0, y: 0, zoom: 1, opacity: 1),
                       MotionKey(sourceTime: 5, x: 0.1, y: 0, zoom: 1.5, opacity: 1)]
        let after = Clip(file: "after.mov", name: "After", kind: .video, sourceLength: 4, sourceEnd: 4)
        project.primary = [before, item, after]
        guard let sound = project.detachSourceAudio(of: item.id) else { throw EditError.message("Could not link slip audio") }
        let subtitle = Caption(clipID: sound, text: "Связанная речь", start: 3.5, end: 4.5)
        var title = Caption(clipID: item.id, text: "Титр проекта", start: 0, end: 1)
        title.placement = TitlePlacement(start: 4.5, end: 5.5)
        project.captions = [subtitle, title]
        let bounds = try project.sourceSlipBounds(for: item.id)
        let moved = try project.slippingSource(of: item.id, by: 1)
        let shifted = moved.primary[1]
        let epsilon = 0.00001
        try require(bounds == -2...3 && shifted.sourceStart == 3 && shifted.sourceEnd == 7 &&
                    abs(shifted.length - item.length) < epsilon && abs(moved.duration - project.duration) < epsilon &&
                    moved.offset(of: item.id) == project.offset(of: item.id) &&
                    abs((moved.offset(of: after.id) ?? 0) - (project.offset(of: after.id) ?? 0)) < epsilon,
                    "Source slip changed the clip length or position")
        try require(moved.crossfade(after: 0) == project.crossfade(after: 0) &&
                    moved.crossfade(after: 1) == project.crossfade(after: 1) &&
                    shifted.transitionMaterial == .slide && shifted.transitionDirection == .right,
                    "Source slip changed the adjacent transitions")
        guard let audio = moved.audio.first(where: { $0.id == sound }),
              let subtitleCue = moved.titleCue(subtitle) else { throw EditError.message("Slip lost audio or subtitles") }
        let samples = (0...20).map { item.length * Double($0) / 20 }
        try require(audio.sourceStart == shifted.sourceStart &&
                    samples.allSatisfy { t in
                        abs(shifted.sourceTime(at: t) - audio.sourceTime(at: t)) < epsilon &&
                        abs(shifted.sourceTime(at: t) - item.sourceTime(at: t) - 1) < epsilon
                    } &&
                    abs(subtitleCue.range.lowerBound - audio.position - audio.elapsed(at: subtitle.start)) < epsilon &&
                    moved.titleRange(title) == project.titleRange(title),
                    "Slip retimed linked audio or lost source- and project-based subtitle alignment")
        var history = ProjectHistory()
        history.record(project)
        let undone = history.stepBack(from: moved, save: { _ in true })
        let redone = history.stepForward(from: project, save: { _ in true })
        try require(undone == project && redone == moved, "Source slip was not a single undoable operation")
        var locked = project
        locked.lockedTracks = [.audio]
        do {
            _ = try locked.slippingSource(of: item.id, by: 1)
            throw EditError.message("Slip went through a locked source-audio lane")
        } catch {
            try require(error.localizedDescription.contains("заблокирована"), "Unexpected slip conflict")
        }
    }

    private static func verifyGroupedTimeline() throws {
        var project = EditProject()
        let a = Clip(file: "a.mov", name: "A", kind: .video, sourceLength: 2, sourceEnd: 2)
        let b = Clip(file: "b.mov", name: "B", kind: .video, sourceLength: 2, sourceEnd: 2)
        let c = Clip(file: "c.mov", name: "C", kind: .video, sourceLength: 3, sourceEnd: 3)
        project.primary = [a, b, c]
        guard let voice = project.detachSourceAudio(of: a.id) else { throw EditError.message("Could not link voice") }
        project.captions = [Caption(clipID: voice, text: "Связанная речь", start: 0.25, end: 1.5)]
        let shiftedVoice = try project.movingTimelineClips([voice], anchor: voice, to: 1)
        try require(shiftedVoice.primary.map(\.id) == project.primary.map(\.id) &&
                    shiftedVoice.audio.first?.position == 1 &&
                    shiftedVoice.captions.first.flatMap { shiftedVoice.titleRange($0) } == 1.25...2.5,
                    "Direct audio movement did not preserve its captions")
        var shiftedTitle = shiftedVoice
        let title = shiftedTitle.captions[0].id
        shiftedTitle.moveTitle(title, to: 4)
        try require(shiftedTitle.titleRange(shiftedTitle.captions[0]) == 4...5.25 &&
                    shiftedTitle.audio == shiftedVoice.audio, "Title movement changed duration or audio placement")
        var overlay = Clip(file: "overlay.mov", name: "Наложение", kind: .video, sourceLength: 1, sourceEnd: 1)
        overlay.position = 0.5
        project.overlays = [overlay]
        let ungrouped = project
        try project.setTimelineGroup([a.id, b.id, overlay.id], grouping: true)
        let grouped = try JSONDecoder().decode(EditProject.self, from: JSONEncoder().encode(project))
        try require(grouped.expandedTimelineSelection([a.id]) == [a.id, b.id, overlay.id],
                    "Grouping did not survive re-opening")
        let moved = try grouped.movingTimelineClips([a.id], anchor: a.id, to: 4, before: c.id)
        let toCursor = try grouped.movingTimelineClips([a.id], anchor: a.id, to: 4)
        try require(moved.primary.map(\.id) == [c.id, a.id, b.id] &&
                    toCursor == moved &&
                    moved.overlays.first?.position == 3.5 && moved.audio.first?.position == 3 &&
                    moved.captions.first.flatMap { moved.titleRange($0) } == 3.25...4.5,
                    "Group movement separated image, overlay, voice or subtitles")
        var history = ProjectHistory()
        history.record(ungrouped)
        history.record(grouped)
        let back = history.stepBack(from: moved, save: { _ in true })
        let ungroupedAgain = history.stepBack(from: grouped, save: { _ in true })
        let groupAgain = history.stepForward(from: ungrouped, save: { _ in true })
        let movedAgain = history.stepForward(from: grouped, save: { _ in true })
        try require(back == grouped && ungroupedAgain == ungrouped && groupAgain == grouped && movedAgain == moved,
                    "Group and move did not undo and redo as separate atomic edits")
        for track in [RippleTrack.video, .overlay, .audio, .titles] {
            var locked = grouped
            locked.lockedTracks = [track]
            do {
                _ = try locked.movingTimelineClips([a.id], anchor: a.id, to: 4, before: c.id)
                throw EditError.message("Unexpected successful move")
            } catch {
                try require(error.localizedDescription.lowercased().contains("заблокирован"),
                            "A locked lane did not reject the entire group movement")
            }
        }
        var released = moved
        try released.setTimelineGroup([a.id], grouping: false)
        try require(released.expandedTimelineSelection([a.id]) == [a.id] && released.overlays.first?.position == 3.5,
                    "Ungrouping changed placement")
    }

    private static func verifyRippleDeletion() throws {
        var project = EditProject()
        let first = Clip(file: "first.mov", name: "Первое видео", kind: .video, sourceLength: 4, sourceEnd: 4)
        let second = Clip(file: "second.mov", name: "Второе видео", kind: .video, sourceLength: 4, sourceEnd: 4)
        project.addImportedVisual(first, overlay: false)
        project.addImportedVisual(second, overlay: false)
        guard let voiceID = project.detachSourceAudio(of: first.id), project.detachSourceAudio(of: second.id) != nil else {
            throw EditError.message("Ripple fixture could not link the voice clips")
        }
        var music = Clip(file: "music.m4a", name: "Музыка", kind: .audio, sourceLength: 8, sourceEnd: 8)
        music.position = 0
        project.audio.append(music)
        let linked = Caption(clipID: voiceID, text: "Связанная речь", start: 0.5, end: 3.5)
        var free = Caption(clipID: first.id, text: "Текст проекта", start: 0, end: 4)
        free.placement = TitlePlacement(start: 0.5, end: 4.5)
        project.captions = [linked, free]
        project.markers = [Marker(time: 1.5), Marker(time: 4)]
        let lane = try project.rippleDeleting(1..<2, track: .video).result
        let whole = try project.rippleDeleting(1..<2, track: nil).result
        try require(lane.duration == 7 && lane.audio.contains(music) && lane.captions.contains(free),
                    "Track-only ripple touched independent music or timeline text")
        try require(whole.duration == 7 && whole.timelineDuration == 7 && whole.markers.map(\.time) == [3],
                    "Project ripple did not close the gap on every track")
        for updated in [lane, whole] {
            let video = updated.primary[1]
            guard let sound = updated.audio.first(where: { $0.linkedVideoID == video.id }),
                  let subtitle = updated.captions.first(where: { $0.clipID == sound.id }),
                  let timing = updated.titleRange(subtitle) else {
                throw EditError.message("Ripple lost the split voice or its subtitle")
            }
            try require(sound.position == updated.offset(of: video.id) && sound.sourceStart == video.sourceStart
                        && timing == 1...2.5,
                        "Ripple changed synchronization of picture, separated voice or subtitle")
        }
        do {
            _ = try project.rippleDeleting(1..<2, track: .audio)
            throw EditError.message("The audio-only conflict was not rejected")
        } catch {
            try require(error.localizedDescription.contains("связанного видео"), "Unexpected audio-only ripple result")
        }
        var history = ProjectHistory()
        history.record(project)
        let undone = history.stepBack(from: whole, save: { _ in true })
        let redone = history.stepForward(from: project, save: { _ in true })
        try require(undone == project && redone == whole && history.undo.count == 1 && history.redo.isEmpty,
                    "Ripple did not undo and redo as a single transaction")
    }

    private static func verifyMotionCurves(using original: Clip) throws {
        let presets = MotionCurve.groups.flatMap { $0.1 }
        let shapes = Set(presets.map { curve in (1..<16).map { curve.progress(Double($0) / 16) } })
        try require(presets.count == 15 && shapes.count == 15 &&
                    presets.allSatisfy { $0.progress(0) == 0 && $0.progress(1) == 1 },
                    "Motion preset shapes or their exact endpoints are incorrect")
        try require(MotionCurve.bounceStrong.progress(0.5) > MotionCurve.bounceMedium.progress(0.5) &&
                    MotionCurve.bounceMedium.progress(0.5) > MotionCurve.bounceSoft.progress(0.5),
                    "Bounce amplitudes are not distinct")
        var clip = original
        let end = original.sourceEnd
        let a = MotionKey(sourceTime: 0, x: 0, y: 0, zoom: 1, opacity: 1)
        let b = MotionKey(sourceTime: end / 2, x: 0.5, y: 0, zoom: 1.5, opacity: 0.65)
        let c = MotionKey(sourceTime: end, x: 1, y: 0, zoom: 2, opacity: 0.2)
        clip.motion = [a, b, c]
        clip.setMotionCurve(.easeIn, left: a.id, right: b.id, property: .scale)
        clip.setMotionCurve(.bounceStrong, left: b.id, right: c.id, property: .scale)
        clip.setMotionCurve(.outQuad, left: a.id, right: b.id, property: .opacity)
        let first = clip.motion(at: end / 4)
        try require(abs(first.zoom - 1.0625) < 0.00001 && abs(first.x - 0.25) < 0.00001 &&
                    abs(first.opacity - 0.7375) < 0.00001 && clip.motion(at: end * 0.75).zoom > c.zoom,
                    "Curve changes leaked across properties or intervals")
        let times = (0...60).map { end * Double($0) / 60 }
        let expected = times.map { clip.motion(at: $0).zoom }
        let insertion = end * 0.77
        clip.setMotionKey(clip.motion(at: insertion), at: insertion)
        let differences = zip(times, expected).map { abs(clip.motion(at: $0).zoom - $1) }
        try require((differences.max() ?? 1) < 0.00001, "Inserting a key changed the bounce shape")
        guard let inserted = clip.keyframe(at: insertion) else { throw EditError.message("Inserted key is missing") }
        clip.removeMotionKey(inserted)
        try require(clip.motionInterval(b, c, .scale).curve == .linear &&
                    clip.motionInterval(a, b, .scale).curve == .easeIn, "Removing a key reset the wrong interval")
        clip.moveMotionKey(b.id, to: end * 0.55)
        let reopened = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        try require(reopened.motion?[1].id == b.id && reopened.motionInterval(a, b, .opacity).curve == .outQuad,
                    "Moving or reopening the key lost its independent interval")
        var customized = MotionInterval(left: a.id, right: b.id, property: .scale, curve: .linear)
        customized.points = [MotionCurvePoint(time: 0, progress: 0), MotionCurvePoint(time: 0.3, progress: 0.9),
                             MotionCurvePoint(time: 1, progress: 1)]
        clip.setMotionInterval(customized)
        let customTime = (clip.motion?[1].sourceTime ?? b.sourceTime) * 0.3
        let sample = clip.motion(at: customTime)
        let persisted = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        let reopenedSample = persisted.motion(at: customTime)
        try require(abs(sample.zoom - 1.45) < 0.00001
                    && persisted.motionInterval(a, b, .scale).points == customized.points
                    && reopenedSample.zoom == sample.zoom && reopenedSample.opacity == sample.opacity
                    && persisted.motionInterval(a, b, .opacity).curve == .outQuad,
                    "Custom motion points did not preserve the shape or changed a neighboring property")
        var legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any] ?? [:]
        legacyJSON.removeValue(forKey: "linearMotionDefault")
        var legacy = try JSONDecoder().decode(Clip.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
        legacy.motion = [a, c]
        try require(legacy.motionInterval(a, c, .scale).curve == .smooth, "Legacy drafts lost their original easing")
    }

    private static func waveformFixture(to url: URL) throws {
        let rate = 48_000
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 4)),
              let samples = buffer.floatChannelData?.pointee else { throw EditError.message("Waveform fixture unavailable") }
        buffer.frameLength = AVAudioFrameCount(rate * 4)
        for frame in 0..<Int(buffer.frameLength) {
            let time = Double(frame) / Double(rate)
            let amplitude = (2.40..<2.55).contains(time) ? 0.92 : ((0.15..<0.75).contains(time) ? 0.15 : 0)
            samples[frame] = Float(amplitude * sin(2 * .pi * 200 * time))
        }
        let audio = try AVAudioFile(forWriting: url, settings: format.settings)
        try audio.write(from: buffer)
    }

    private static func verifyWaveform(in folder: URL) async throws {
        let source = folder.appendingPathComponent("waveform-pause-and-hit.caf")
        let cacheDir = folder.appendingPathComponent("waveform-cache", isDirectory: true)
        try waveformFixture(to: source)
        let peaks = try await AudioWaveformCache(directory: cacheDir).peaks(for: source)
        let clip = Clip(file: source.lastPathComponent, name: "Pause and hit", kind: .audio, sourceLength: 4, sourceEnd: 4)
        func check(_ waveform: AudioWaveformPeaks, _ item: Clip, count: Int) throws {
            let bars = waveform.bars(for: item, count: count)
            let pause = Int(item.elapsed(at: 1.65) / item.length * Double(count))
            let hit = Int(item.elapsed(at: 2.48) / item.length * Double(count))
            try require(bars.count == count && bars.indices.contains(pause) && bars.indices.contains(hit)
                        && bars[pause] < 0.002 && bars[hit] > 0.85,
                        "Waveform peak or silence drifted away from source time")
            if item.sourceStart <= 0.45 {
                let quiet = Int(item.elapsed(at: 0.45) / item.length * Double(count))
                try require(bars.indices.contains(quiet) && (0.10...0.20).contains(bars[quiet])
                            && bars[hit] > 4 * bars[quiet], "Waveform flattened the difference between quiet and loud audio")
            }
        }
        try check(peaks, clip, count: 40)
        try check(peaks, clip, count: 230)
        let trimmed = clip.trimming(leading: true, by: 1, position: 0, sequential: false).clip
        try check(peaks, trimmed, count: 65)
        var moved = trimmed
        moved.position = 2
        moved.speed = 1.5
        var project = EditProject()
        project.audio = [moved]
        let reopened = try JSONDecoder().decode(EditProject.self, from: JSONEncoder().encode(project))
        let stored = try await AudioWaveformCache(directory: cacheDir).peaks(for: source)
        try require(stored.peaks == peaks.peaks, "Reopen did not retain the cached source peaks")
        try check(stored, reopened.audio[0], count: 140)
        var split = reopened.audio[0]
        split.sourceStart = 1.5
        try check(stored, split, count: 190)
    }

    private static func verifyTransitionPairBinding() throws {
        var project = EditProject()
        project.fps = 30
        let first = Clip(file: "first.mov", name: "First", kind: .video, sourceLength: 2, sourceEnd: 2)
        let second = Clip(file: "second.mov", name: "Second", kind: .video, sourceLength: 0.4, sourceEnd: 0.4)
        let third = Clip(file: "third.mov", name: "Third", kind: .video, sourceLength: 2, sourceEnd: 2)
        project.primary = [first, second, third]
        project.setTransition(after: 0, material: .wipe, duration: 1, direction: .right)
        project.setTransition(after: 1, material: .dissolve, duration: 1, direction: .left)
        try require(abs(project.crossfade(after: 0) - 0.2) < 0.0001 &&
                    abs(project.crossfade(after: 1) - 0.2) < 0.0001,
                    "Adjacent transitions overlap on a short clip")
        let reopened = try JSONDecoder().decode(EditProject.self, from: JSONEncoder().encode(project))
        try require(reopened.primary[0].transitionToID == second.id &&
                    reopened.primary[0].transitionDirection == .right, "Cut pair does not survive reopening")
        var changed = reopened
        changed.removeClip(second.id)
        try require(changed.crossfade(after: 0) == 0, "Deleted cut moved its transition to a different partner")
        var history = ProjectHistory()
        history.record(reopened)
        let restored = history.stepBack(from: changed, save: { _ in true })
        try require(restored?.crossfade(after: 0) == reopened.crossfade(after: 0), "Undo did not restore the cut")
        let redone = history.stepForward(from: restored ?? reopened, save: { _ in true })
        try require(redone?.crossfade(after: 0) == 0, "Redo recreated the deleted transition")
    }

    private static func verifyAutomaticUpscalePolicy() throws {
        try require(SuperResolution.fastInputScale(for: CGSize(width: 1280, height: 720)) == 1
                    && SuperResolution.fastInputScale(for: CGSize(width: 3840, height: 2160)) == 1.0 / 3
                    && SuperResolution.fastInputScale(for: CGSize(width: 2160, height: 3840)) == 1.0 / 3,
                    "Fast AI processing changed 720p or chose the wrong scale for 4K")
        let clean = UpscaleSourceQuality(artifacts: 0.08, softness: 0.20, noise: 0.10, motion: 0.20)
        let compressed = UpscaleSourceQuality(artifacts: 0.6, softness: 0.55, noise: 0.26, motion: 0.19)
        let soft = UpscaleSourceQuality(artifacts: 0.1, softness: 0.8, noise: 0.16, motion: 0.2)
        let moving = UpscaleSourceQuality(artifacts: 0.1, softness: 0.8, noise: 0.16, motion: 0.8)
        try require(UpscaleModel.autoCandidates(shortEdge: 540, quality: clean).first == .esr4 &&
                    UpscaleModel.autoCandidates(shortEdge: 720, quality: clean) == [.esr2, .esr4] &&
                    UpscaleModel.autoCandidates(shortEdge: 720, quality: soft) == [.esr2, .esr4] &&
                    UpscaleModel.autoCandidates(shortEdge: 720, quality: moving) == [.esr2, .esr4] &&
                    UpscaleModel.autoCandidates(shortEdge: 720, quality: nil).first == .esr4 &&
                    UpscaleModel.autoCandidates(shortEdge: 720, quality: compressed).first == .esr4 &&
                    UpscaleModel.autoCandidates(shortEdge: 720, quality: clean, target2K: true).first == .piper &&
                    UpscaleModel.autoCandidates(shortEdge: 720, quality: compressed, target2K: true).first == .esr4 &&
                    UpscaleModel.autoCandidates(shortEdge: 1080, quality: clean).first == .piper &&
                    UpscaleModel.autoCandidates(shortEdge: 1080, quality: compressed).first == .esr2 &&
                    UpscaleModel.autoCandidates(shortEdge: 1080, quality: soft).first == .esr2 &&
                    UpscaleModel.autoCandidates(shortEdge: 1080, quality: moving).first == .piper &&
                    UpscaleModel.autoCandidates(shortEdge: 1080, quality: nil).first == .esr2,
                    "Unexpected 4K automatic model order")
    }

    private static func verifyAnimatedExport(in folder: URL, source: Clip) async throws {
        var clip = source
        clip.sourceEnd = 0.45
        clip.setMotionKey(MotionKey(sourceTime: 0, x: -0.25, y: 0, zoom: 0.45, opacity: 1), at: 0)
        clip.setMotionKey(MotionKey(sourceTime: 0.4, x: 0.25, y: 0, zoom: 0.45, opacity: 1), at: 0.4)
        guard let keys = clip.motion, keys.count == 2 else { throw EditError.message("Animated clip keys missing") }
        clip.setMotionCurve(.inOutSine, left: keys[0].id, right: keys[1].id, property: .position)
        var project = EditProject()
        project.canvas = .landscape
        project.primary = [clip]
        let restored = try JSONDecoder().decode(EditProject.self, from: JSONEncoder().encode(project))
        guard let animated = restored.primary.first else { throw EditError.message("Animated clip missing") }
        let expectedX = -0.25 + 0.5 * MotionCurve.inOutSine.progress(0.25)
        try require(animated.motion?.count == 2 && abs(animated.motion(at: 0.1).x - expectedX) < 0.001,
                    "Keyframes did not preserve the ease between the saved positions")
        let plan = try await RenderPlan.make(restored, media: folder, profile: .compact)
        let file = folder.appendingPathComponent("animated-keyframes.mp4")
        try await Exporter.write(plan, to: file) { _ in }
        let reader = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        for (elapsed, left, right) in [(0.0, true, false), (0.2, true, true), (0.4, false, true)] {
            let frame = try await reader.image(at: timelineTime(elapsed)).image
            func red(at x: Double) -> Bool {
                let box = CGRect(x: CGFloat(frame.width) * x, y: CGFloat(frame.height) * 0.5, width: 3, height: 3)
                return frame.cropping(to: box).map { pixel($0)[0] > 80 } ?? false
            }
            try require(red(at: 0.35) == left && red(at: 0.65) == right,
                        "Export did not match the transformed position at " + String(elapsed))
        }
    }

    private static func verifyMotionAndFlow(in folder: URL, source: Clip, progress: URL) async throws {
        var clip = source
        clip.sourceEnd = 0.82
        clip.setMotionKey(clip.motion(at: 0.08), at: 0.08)
        var zoom = clip.motion(at: 0.48)
        zoom.zoom = 2
        clip.setMotionKey(zoom, at: 0.48)
        zoom.zoom = 3
        clip.setMotionKey(zoom, at: 0.481)
        let keys = clip.motion ?? []
        try require(keys.count == 2 && keys[0].id != keys[1].id
                    && abs(clip.motion(at: 0.28).zoom - 2) < 0.001,
                    "Gesture zoom keys did not interpolate or had duplicate identities")
        var project = EditProject()
        project.primary = [clip]
        project.primary[0].sourceFPS = 24
        try require(RenderPlan.frameDuration(project) == CMTime(value: 1, timescale: 24),
                    "The default export rate did not preserve the 24 FPS source")
        project.preserveSourceFPS = false
        try require(RenderPlan.frameDuration(project) == CMTime(value: 1, timescale: 30) && project.usesOpticalFlow,
                    "Explicit 30 FPS export from a 24 FPS source did not enable interpolation")
        try require(OutputProfile.qhd.suggestedBitrate(for: project) == 20,
                    "Source frame-rate detection altered the 30 FPS bitrate")
        project.fps = 60
        project.opticalFlow = true
        let enabled = try await RenderPlan.make(project, media: folder, profile: .compact)
        let stages = enabled.video.instructions.compactMap { $0 as? FrameInstruction }
        guard let flow = stages.compactMap({ $0.layers.first?.flow }).first else {
            throw EditError.message("Optical flow did not request the adjacent frame")
        }
        let midpoint = flow.sourceOrigin + flow.sourceFrameDuration * 2.5
        try require(abs(flow.phase(at: midpoint).position - 0.5) < 0.001 && flow.range.upperBound < project.duration,
                    "Optical flow did not isolate the neighboring frame inside the edited clip")
        project.primary[0].speedCurve = .ramp
        let hdr = try await RenderPlan.make(project, media: folder, profile: .compactHDRConversion)
        try require(hdr.color == .hlg && hdr.video.instructions.compactMap { $0 as? FrameInstruction }.contains {
            $0.layers.contains { $0.flow != nil }
        }, "HDR export with a speed curve did not request adjacent frames for optical flow")
        project.opticalFlow = false
        let disabled = try await RenderPlan.make(project, media: folder, profile: .compact)
        try require(disabled.video.instructions.compactMap { $0 as? FrameInstruction }.allSatisfy {
            $0.layers.allSatisfy { $0.flow == nil }
        }, "Optical flow stayed on when disabled")

        project.fps = 120
        project.preserveSourceFPS = false
        project.opticalFlow = nil
        project.canvas = .landscape
        try require(project.usesOpticalFlow, "Explicit 120 FPS did not enable optical flow by default")
        for sourceFPS in [Int32(30), 60] {
            let url = folder.appendingPathComponent("flow-\(sourceFPS).mov")
            try await fixtureVideo(to: url, fps: sourceFPS, moving: true)
            project.primary = [Clip(file: url.lastPathComponent, name: url.lastPathComponent,
                                    kind: .video, sourceLength: 1, sourceEnd: sourceFPS == 30 ? 0.2 : 0.8)]
            for profile in [OutputProfile.compact, .compactHDRConversion] {
                let plan = try await RenderPlan.make(project, media: folder, profile: profile)
                let flow = plan.video.instructions.compactMap { $0 as? FrameInstruction }
                    .compactMap { $0.layers.first?.flow }.first
                try require(plan.video.frameDuration == CMTime(value: 1, timescale: 120) && flow != nil,
                            "Missing optical flow for \(sourceFPS) to 120 FPS in \(profile.rawValue)")
                let preview = try await RenderPlan.make(project, media: folder, profile: profile,
                                                        preview: true, previewScaleLimit: 2.0 / 3)
                try require(plan.video.frameDuration == preview.video.frameDuration && plan.duration == preview.duration
                            && plan.color == preview.color && plan.bitrate == 12_000_000,
                            "The 120 FPS export diverged from preview timing or used a 30 FPS bitrate")
                if sourceFPS == 30 && profile == .compact {
                    let output = folder.appendingPathComponent("verified-120-fps.mp4")
                    try? "Encoding the 120 FPS fixture".write(to: progress, atomically: true, encoding: .utf8)
                    try await Exporter.write(plan, to: output, validateFrameRate: true) { _ in }
                    try? "Decoding the 120 FPS fixture".write(to: progress, atomically: true, encoding: .utf8)
                    try await verifyEncodedMotion(at: output)
                }
            }
        }
    }

    private static func verifyEncodedMotion(at url: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw EditError.message("The encoded 120 FPS fixture has no video track")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        try require(reader.canAdd(output), "Cannot decode the 120 FPS fixture")
        reader.add(output)
        try require(reader.startReading(), "Cannot start decoding the 120 FPS fixture")
        defer { reader.cancelReading() }
        let context = CIContext(options: [.useSoftwareRenderer: true])
        var centers: [Double] = []
        let checkpoints: Set<Int> = [4, 6, 8]
        while let sample = output.copyNextSampleBuffer() {
            let index = Int((sample.presentationTimeStamp.seconds * 120).rounded())
            guard checkpoints.contains(index), let buffer = sample.imageBuffer else { continue }
            let frame = CIImage(cvPixelBuffer: buffer)
            if let image = context.createCGImage(frame, from: frame.extent) {
                centers.append(redObjectCenter(in: image))
            }
            if index == 8 { break }
        }
        try require(centers.count == 3 && centers[0] + 0.5 < centers[1] && centers[1] + 0.5 < centers[2],
                    "The encoded 120 FPS intermediate frame repeated a source frame")
    }

    private static func redObjectCenter(in image: CGImage) -> Double {
        let samples = frameSamples(image)
        var total = 0.0
        var weighted = 0.0
        for index in stride(from: 0, to: samples.count, by: 4) {
            let weight = Double(max(0, Int(samples[index]) - Int(samples[index + 2]) - 30))
            total += weight
            weighted += Double((index / 4) % 192) * weight
        }
        return weighted / max(1, total)
    }

    private static func verifyPreviewProxy(in folder: URL) async throws {
        try require(PreviewProxyCache.shouldProxy(size: CGSize(width: 3840, height: 2160), fps: 30, bitrate: 10_000_000),
                    "A 4K source did not qualify for a proxy")
        try require(!PreviewProxyCache.shouldProxy(size: CGSize(width: 1920, height: 1080), fps: 30, bitrate: 6_000_000),
                    "An ordinary source unnecessarily qualified for a proxy")
        let file = folder.appendingPathComponent("proxy-source.mov")
        try await fixtureVideo(to: file, width: 1280, height: 720)
        guard let proxy = await PreviewProxyCache.shared.proxy(for: file, force: true) else {
            throw EditError.message("Could not prepare an SDR preview proxy")
        }
        let cached = await PreviewProxyCache.shared.proxy(for: file, force: true)
        try require(cached == proxy, "Preview proxy was not reusable")
        var project = EditProject()
        project.canvas = .landscape
        let clip = Clip(file: file.lastPathComponent, name: "Proxy sample", kind: .video, sourceLength: 1, sourceEnd: 0.7)
        project.primary = [clip]
        let candidates = [clip.file: proxy]
        let preview = try await RenderPlan.make(project, media: folder, profile: .compact, preview: true,
                                                 previewProxies: candidates)
        let export = try await RenderPlan.make(project, media: folder, profile: .compact, previewProxies: candidates)
        let comparison = try await RenderPlan.make(project, media: folder, comparison: true, profile: .compact,
                                                    preview: true, previewProxies: candidates)
        func width(_ plan: RenderPlan) -> CGFloat? {
            (plan.video.instructions.first as? FrameInstruction)?.layers.first?.naturalSize.width
        }
        try require(width(preview) == 960 && width(export) == 1280 && width(comparison) == 1280,
                    "Proxy was not isolated to the editor preview")
        let previewDuration = try await preview.asset.load(.duration)
        let exportDuration = try await export.asset.load(.duration)
        try require(CMTimeCompare(previewDuration, exportDuration) == 0, "Proxy changed the edit duration")
    }

    private static func verifyEffectKeysAndSpeechTiming(in original: EditProject, audio: Clip) throws {
        var project = original
        var dialogue = audio
        dialogue.position = 0.05
        dialogue.speed = 2
        project.audio = [dialogue]
        let word = CaptionWord(start: 0.20, end: 0.30, location: 0, length: 6)
        var line = Caption(clipID: dialogue.id, text: "Привет", start: 0.20, end: 0.40, words: [word])
        line.highlightedWords = true
        project.captions = [line]
        let cue = project.titleCue(line)
        try require(abs((cue?.range.lowerBound ?? 0) - 0.15) < 0.001 && cue?.word(at: 0.16) == word,
                    "Audio caption did not follow the track position and playback speed")
        project.trimTitle(line.id, leading: true, to: 0.02)
        try require(project.captions[0].placement != nil && project.titleCue(project.captions[0])?.word(at: 0.10) == nil
                    && project.titleCue(project.captions[0])?.word(at: 0.16)?.location == word.location,
                    "Detaching an audio caption shifted its word highlights")
        var keys = EffectIntensityKey.setting(0.9, at: 0.35, in: [])
        keys = EffectIntensityKey.setting(0.1, at: 0.05, in: keys)
        let existing = keys[1].id
        keys = EffectIntensityKey.setting(0.7, at: 0.35, in: keys)
        try require(keys.count == 2 && keys[1].id == existing, "Updating an effect key inserted a duplicate")
        let effect = ClipVideoEffect(material: .blur, sourceStart: 0, sourceEnd: 0.4, keys: keys)
        try require(abs(effect.strength(at: 0.20) - 0.4) < 0.001 && effect.strength(at: 0) == 0.1,
                    "Effect keys did not interpolate in source time")
        project.primary[0].videoEffect = effect
        let restored = try JSONDecoder().decode(EditProject.self, from: JSONEncoder().encode(project))
        try require(restored.primary[0].videoEffect == effect && restored.captions == project.captions,
                    "Draft reload lost effect keys or word timing")
    }

    private static func verifyEffectPreviewBundle() async throws {
        for effect in VideoEffect.allCases {
            guard let video = effect.previewURL(extension: "mp4"),
                  let poster = effect.previewURL(extension: "jpg"),
                  UIImage(contentsOfFile: poster.path) != nil else {
                throw EditError.message("Missing bundled preview for \(effect.previewName)")
            }
            let asset = AVURLAsset(url: video)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            let duration = try await asset.load(.duration).seconds
            try require(videoTracks.count == 1 && audioTracks.isEmpty && (1.5...3.0).contains(duration),
                        "Invalid bundled preview for \(effect.previewName)")
        }
    }

    private static func verifyCatalog(in folder: URL, source: Clip) async throws {
        for family in CatalogFont.allCases {
            guard let font = family.font(size: 24) else { throw EditError.message("Bundled font not loaded: " + family.title) }
            try require(family.scripts.contains(.latin), "Font has no catalog script information: " + family.title)
            let core = CTFontCreateWithName(font.fontName as CFString, 24, nil)
            for script in family.scripts {
                let characters = Array(script.sample.utf16)
                var glyphs = Array(repeating: CGGlyph(0), count: characters.count)
                try require(CTFontGetGlyphsForCharacters(core, characters, &glyphs, characters.count) && glyphs.allSatisfy { $0 != 0 },
                            "Missing \(script.title) glyphs: " + family.title)
            }
        }
        for script in CatalogFont.Script.allCases {
            try require(CatalogFont.allCases.contains { $0.scripts.contains(script) },
                        "The font catalog has no family for " + script.title)
        }
        try require(TitleMotionPreset.entrance.count == 50 && Set(TitleMotionPreset.entrance.map(\.id)).count == 50,
                    "The entrance animation catalog is incomplete")
        for material in TitleMotionPreset.entrance {
            var label = Caption(clipID: source.id, text: "Скорость Aa", start: 0, end: 0.7)
            label.titleEntranceID = material.id
            let samples = (0...12).map { label.appearance(elapsed: Double($0) * 0.7 / 12, duration: 0.7) }
            try require(samples[0].opacity < 0.8 && samples.last?.opacity == 1 &&
                        samples.allSatisfy { $0.reveal >= 0 && $0.reveal <= 1 && $0.scale.isFinite && $0.scale > 0 },
                        "Invalid motion preset: " + material.id)
            let baseTitle = TitleArtwork.image(label, canvas: CGSize(width: 360, height: 240))
            let basePNG = baseTitle.pngData()
            let active = label.appearance(elapsed: 0.20, duration: 0.7)
            let animated = TitleArtwork.animated(baseTitle, motion: active).pngData()
            try require(basePNG != nil && animated != nil &&
                        (active.detail == nil || animated != basePNG) &&
                        TitleArtwork.animated(baseTitle, motion: samples[12]).pngData() == basePNG,
                        "Entrance detail did not render or did not clear: " + material.id)
            label.titleExitID = TitleMotionPreset.exits[0].id
            label.titleLoopID = TitleMotionPreset.loops[0].id
            label.titleEntranceDuration = 1
            label.titleExitDuration = 1
            let short = (0...6).map { label.appearance(elapsed: Double($0) * 0.02, duration: 0.12) }
            let hiddenAtStart = short.first.map { $0.opacity == 0 || $0.reveal == 0 } == true
            try require(hiddenAtStart && short.last?.opacity == 0 &&
                        short.allSatisfy { $0.opacity.isFinite && $0.scale > 0 },
                        "Entrance, exit and loop conflict on a short title: " + material.id)
        }
        var legacyTitle = Caption(clipID: source.id, text: "Старый титр", start: 0, end: 1)
        legacyTitle.titleAnimation = .rise
        let oldEntrance = legacyTitle.appearance(elapsed: 0.14, duration: 1)
        legacyTitle.titleExitID = TitleMotionPreset.exits[0].id
        let currentEntrance = legacyTitle.appearance(elapsed: 0.14, duration: 1)
        try require(currentEntrance.opacity == oldEntrance.opacity && currentEntrance.offset == oldEntrance.offset,
                    "Changing the exit replaced the entrance of a title from an older project")
        legacyTitle.titleEntranceID = ""
        try require(legacyTitle.appearance(elapsed: 0, duration: 1).opacity == 1,
                    "Removing the entrance did not clear the legacy phase")
        var templateText = Caption(clipID: source.id, text: "Свой текст Aa", start: 0, end: 1)
        templateText.titleSecondaryText = "Дополнительная строка"
        let titleCanvas = CGSize(width: 360, height: 240)
        for material in ExpandedTitleCatalog.templates {
            material.apply(to: &templateText)
            try require(templateText.text == "Свой текст Aa" && TitleArtwork.image(templateText, canvas: titleCanvas).cgImage != nil,
                        "Template cannot render editable text: " + material.id)
        }
        guard let credits = ExpandedTitleCatalog.templates.first(where: { $0.id == "text-template-087" }),
              let firstField = credits.fields.first else {
            throw EditError.message("The multi-field credits template is missing")
        }
        var creditText = Caption(clipID: source.id, text: "Режиссёр", start: 0, end: 1)
        credits.apply(to: &creditText)
        creditText.titleSecondaryText = "Имя из старого черновика"
        try require(credits.fields.count == 5 && creditText.titleField(firstField, in: credits) == "Имя из старого черновика",
                    "Credits lost the second line from an older draft")
        credits.fields.dropFirst().forEach {
            creditText.setTitleField("Независимая подпись " + $0.id, field: $0, in: credits)
        }
        creditText.selectTitleTemplate(nil)
        credits.apply(to: &creditText)
        let restoredCredits = try JSONDecoder().decode(Caption.self, from: JSONEncoder().encode(creditText))
        try require(restoredCredits == creditText &&
                    restoredCredits.titleField(firstField, in: credits) == "Имя из старого черновика" &&
                    credits.fields.dropFirst().allSatisfy {
                        restoredCredits.titleField($0, in: credits) == "Независимая подпись " + $0.id
                    }, "Switching templates or reopening the draft lost a credits field")
        let referenceCredits = TitleArtwork.image(restoredCredits, canvas: titleCanvas).pngData()
        for field in credits.fields {
            var changed = restoredCredits
            changed.setTitleField("Другое значение для " + field.label, field: field, in: credits)
            try require(TitleArtwork.image(changed, canvas: titleCanvas).pngData() != referenceCredits,
                        "Editing a credits field did not reach the shared renderer: " + field.id)
        }
        var effectTitle = Caption(clipID: source.id, text: "Эффект ART", start: 0, end: 1)
        let cleanText = TitleArtwork.image(effectTitle, canvas: titleCanvas).pngData()
        for material in ExpandedTitleCatalog.effects {
            effectTitle.titleMaterialID = material.id
            let restored = try JSONDecoder().decode(Caption.self, from: JSONEncoder().encode(effectTitle))
            let artwork = TitleArtwork.image(restored, canvas: titleCanvas).pngData()
            try require(restored.titleMaterialID == material.id && artwork != nil && artwork != cleanText,
                        "Title effect did not survive a reload or did not alter the bitmap: " + material.id)
        }
        effectTitle.titleMaterialID = nil
        try require(TitleArtwork.image(effectTitle, canvas: titleCanvas).pngData() == cleanText,
                    "Removing the text effect did not restore the clean title")
        templateText.titleMaterialID = nil
        templateText.titleTemplateID = nil
        for material in ExpandedTitleCatalog.bubbles {
            templateText.titleBubbleID = material.id
            try require(TitleArtwork.image(templateText, canvas: titleCanvas).cgImage != nil,
                        "Bubble cannot render: " + material.id)
        }
        let bounds = CGRect(x: 0, y: 0, width: 144, height: 96)
        let backdrop = CIImage(color: CIColor(red: 0.13, green: 0.31, blue: 0.71)).cropped(to: bounds)
        let tiles = CIFilter(name: "CICheckerboardGenerator", parameters: [
            "inputColor0": CIColor(red: 0.84, green: 0.50, blue: 0.16),
            "inputColor1": CIColor(red: 0.17, green: 0.62, blue: 0.23),
            "inputWidth": 17, "inputSharpness": 0.6
        ])!.outputImage!.cropped(to: CGRect(x: 10, y: 8, width: 100, height: 64))
        let pattern = tiles.composited(over: backdrop)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        func pixels(_ image: CIImage) -> Data {
            var bytes = Data(count: Int(bounds.width * bounds.height) * 4)
            _ = bytes.withUnsafeMutableBytes { raw in
                context.render(image, toBitmap: raw.baseAddress!, rowBytes: Int(bounds.width) * 4,
                               bounds: bounds, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            }
            return bytes
        }
        let original = pixels(pattern)
        var variants = Set<Data>()
        for effect in VideoEffect.allCases {
            let frame = pixels(MaterialRenderer.effect(effect, strength: 0.75, image: pattern, time: 0.31))
            try require(frame != original && variants.insert(frame).inserted, "Video effect did not change the frame distinctly: " + effect.title)
        }
        variants.removeAll()
        for filter in ColorPreset.allCases {
            let frame = pixels(MaterialRenderer.color(filter, strength: 0.75, image: pattern))
            try require(frame != original && variants.insert(frame).inserted, "Color preset did not change the frame distinctly: " + filter.title)
        }
        variants.removeAll()
        let next = MaterialRenderer.color(.warm, strength: 1, image: pattern.oriented(.down))
        let nextPixels = pixels(next)
        for transition in CutTransition.allCases {
            let frame = pixels(MaterialRenderer.transition(transition, direction: .up, progress: 0.37,
                                                            outgoing: pattern, incoming: next, canvas: bounds))
            try require(frame != original && frame != nextPixels && variants.insert(frame).inserted,
                        "Transition did not generate a distinct intermediate frame: " + transition.title)
        }
        var plain = EditProject()
        plain.canvas = .landscape
        var first = source
        first.sourceEnd = 0.45
        first.transition = 0.14
        first.transitionMaterial = .wipe
        first.colorPreset = .warm
        first.videoEffect = ClipVideoEffect(material: .grain, sourceStart: 0, sourceEnd: 0.35)
        var second = source
        second.id = UUID()
        second.sourceStart = 0.55
        second.sourceEnd = 0.95
        plain.primary = [first, second]
        plain.timelineEffects = [TimelineVideoEffect(material: .vignette, start: 0.25, end: 0.6)]
        let word = CaptionWord(start: 0, end: 0.14, location: 0, length: 6)
        var subtitle = Caption(clipID: first.id, text: "Привет, мир", start: 0, end: 0.22, words: [word])
        CaptionPreset.highlight.apply(to: &subtitle)
        plain.captions = [subtitle]
        try require(subtitle.activeWord(at: 0.10) == word && subtitle.activeWord(at: 0.19) == nil,
                    "Highlighted word did not honor its own timing")
        var stylings = Set<Data>()
        for style in CaptionPreset.allCases {
            var sample = subtitle
            style.apply(to: &sample)
            if let bytes = TitleArtwork.image(sample, canvas: CGSize(width: 720, height: 405),
                                              word: sample.activeWord(at: 0.10)).pngData() {
                stylings.insert(bytes)
            }
        }
        try require(stylings.count == CaptionPreset.allCases.count, "Two title presets produced the same sample")
        for template in StarterTemplate.allCases {
            let project = try template.makeProject(media: folder)
            try require(project.primary.count == 3 && project.primary.allSatisfy { $0.isTemplatePlaceholder == true },
                        "Template has missing media slots: " + template.title)
        }
        var template = try StarterTemplate.review.makeProject(media: folder)
        // Replace a slot with the same local video used by the plain project.
        template.primary[0].file = source.file
        template.primary[0].kind = .video
        template.primary[0].isTemplatePlaceholder = nil
        template.primary[0].sourceLength = 1
        template.primary[0].sourceEnd = 0.45
        template.primary[1].sourceEnd = 0.4
        template.primary[2].sourceEnd = 0.4
        template.captions[0].placement = TitlePlacement(start: 0.02, end: 0.5)
        guard let creditsTemplate = ExpandedTitleCatalog.templates.first(where: { $0.id == "text-template-087" }) else {
            throw EditError.message("The text catalog has no editable credits template")
        }
        creditsTemplate.apply(to: &template.captions[0])
        for field in creditsTemplate.fields {
            template.captions[0].setTitleField("Редактируемое поле экспорта " + field.label, field: field, in: creditsTemplate)
        }
        template.captions[0].titleMaterialID = nil
        template.captions[0].titleBubbleID = nil
        template.captions[0].titleEntranceID = ""
        template.captions[0].titleExitID = ""
        template.captions[0].titleLoopID = ""
        template.captions[0].titleOpacity = 1
        template.captions[0].canvasPosition = .init(x: 0.5, y: 0.5)
        for (index, project) in [plain, template].enumerated() {
            let restored = try JSONDecoder().decode(EditProject.self, from: JSONEncoder().encode(project))
            try require(restored == project, "Reload lost offline catalog parameters")
            let preview = try await RenderPlan.make(restored, media: folder, profile: .compact, preview: true)
            let generator = AVAssetImageGenerator(asset: preview.asset)
            generator.videoComposition = preview.video
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let withoutCredits: AVAssetImageGenerator?
            if index == 1 {
                var untitled = restored
                untitled.captions.removeAll()
                let baseline = try await RenderPlan.make(untitled, media: folder, profile: .compact)
                let blankURL = folder.appendingPathComponent("catalog-without-credits.mp4")
                try await Exporter.write(baseline, to: blankURL) { _ in }
                let blank = AVAssetImageGenerator(asset: AVURLAsset(url: blankURL))
                blank.requestedTimeToleranceBefore = .zero
                blank.requestedTimeToleranceAfter = .zero
                withoutCredits = blank
            } else {
                withoutCredits = nil
            }
            let plan = try await RenderPlan.make(restored, media: folder, profile: .compact)
            let output = folder.appendingPathComponent("catalog-\(index).mp4")
            try await Exporter.write(plan, to: output) { _ in }
            let exported = AVAssetImageGenerator(asset: AVURLAsset(url: output))
            exported.requestedTimeToleranceBefore = .zero
            exported.requestedTimeToleranceAfter = .zero
            for seconds in [0.13333333, 0.36666667] {
                let time = timelineTime(seconds)
                let reference = try await generator.image(at: time).image
                let delivered = try await exported.image(at: time).image
                let difference = zip(pixel(reference), pixel(delivered)).map { abs($0 - $1) }
                try require(difference.max()! < 30, "Catalog export disagreed with the rendered preview")
                if let withoutCredits, seconds > 0.3 {
                    let baseline = try await withoutCredits.image(at: time).image
                    try verifyVisibleTreatment(reference: reference, delivered: delivered, baseline: baseline,
                                               name: "Credits")
                }
            }
        }
    }

    private static func verifyTextEffectExport(in folder: URL, source: Clip) async throws {
        let materials = ExpandedTitleCatalog.effects.filter {
            ["text-effect-054", "text-effect-075", "text-effect-081", "text-effect-082",
             "text-effect-083", "text-effect-084", "text-effect-085", "text-effect-086"].contains($0.id)
        }
        try require(materials.count == 8, "Missing a text effect in the export fixture")
        var project = EditProject()
        project.canvas = .landscape
        var clip = source
        clip.sourceEnd = 1
        project.primary = [clip]
        let step = 1.0 / Double(materials.count)
        for (index, material) in materials.enumerated() {
            let start = Double(index) * step
            var caption = Caption(clipID: clip.id, text: "ART Кириллица", start: 0, end: 1)
            caption.size = 94
            caption.canvasPosition = .init(x: 0.5, y: 0.5)
            caption.placement = TitlePlacement(start: start, end: start + step)
            caption.titleMaterialID = material.id
            project.captions.append(caption)
        }

        let preview = try await RenderPlan.make(project, media: folder, profile: .compact, preview: true)
        let previewFrames = AVAssetImageGenerator(asset: preview.asset)
        previewFrames.videoComposition = preview.video
        let exported = try await RenderPlan.make(project, media: folder, profile: .compact)
        let output = folder.appendingPathComponent("text-effects.mp4")
        try await Exporter.write(exported, to: output) { _ in }

        var clean = project
        for index in clean.captions.indices { clean.captions[index].titleMaterialID = nil }
        let noEffects = try await RenderPlan.make(clean, media: folder, profile: .compact)
        let baselineURL = folder.appendingPathComponent("text-effects-clean.mp4")
        try await Exporter.write(noEffects, to: baselineURL) { _ in }

        let actualFrames = AVAssetImageGenerator(asset: AVURLAsset(url: output))
        let cleanFrames = AVAssetImageGenerator(asset: AVURLAsset(url: baselineURL))
        for generator in [previewFrames, actualFrames, cleanFrames] {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        for (index, material) in materials.enumerated() {
            let frame = ((Double(index) + 0.5) * step * 30).rounded() / 30
            let time = timelineTime(frame)
            let reference = try await previewFrames.image(at: time).image
            let delivered = try await actualFrames.image(at: time).image
            let baseline = try await cleanFrames.image(at: time).image
            try verifyVisibleTreatment(reference: reference, delivered: delivered, baseline: baseline,
                                       name: material.id)
        }
    }

    private static func verifyAnimatedTitleExport(in folder: URL, source: Clip) async throws {
        var project = EditProject()
        project.canvas = .landscape
        project.primary = [source]
        var caption = Caption(clipID: source.id, text: "Свет ART", start: 0, end: 0.25)
        caption.size = 94
        caption.canvasPosition = .init(x: 0.5, y: 0.5)
        caption.placement = TitlePlacement(start: 0, end: 0.25)
        caption.titleEntranceID = "flame-flash"
        caption.titleMaterialID = "text-effect-077"
        project.captions = [caption]
        let time = timelineTime(2.0 / 30)
        for profile in [OutputProfile.compatible, .ultraH264] {
            let preview = try await RenderPlan.make(project, media: folder, profile: profile, preview: true)
            let previewFrames = AVAssetImageGenerator(asset: preview.asset)
            previewFrames.videoComposition = preview.video
            var clean = project
            clean.captions.removeAll()
            let baseline = try await RenderPlan.make(clean, media: folder, profile: profile, preview: true)
            let cleanFrames = AVAssetImageGenerator(asset: baseline.asset)
            cleanFrames.videoComposition = baseline.video
            let plan = try await RenderPlan.make(project, media: folder, profile: profile)
            let url = folder.appendingPathComponent("animated-title-\(profile.outputResolution).mp4")
            try await Exporter.write(plan, to: url) { _ in }
            let actualFrames = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            for generator in [previewFrames, actualFrames, cleanFrames] {
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
            }
            let reference = try await previewFrames.image(at: time).image
            let actual = try await actualFrames.image(at: time).image
            let cleanFrame = try await cleanFrames.image(at: time).image
            let expectedSize = profile.dimensions(canvas: project.canvasSize)
            try require(actual.width == Int(expectedSize.width) && actual.height == Int(expectedSize.height),
                        "Incorrect animated title export dimensions: " + profile.outputResolution)
            try verifyVisibleTreatment(reference: reference, delivered: actual, baseline: cleanFrame,
                                       name: "Animated title " + profile.outputResolution)
        }
    }

    private static func verifyVisibleTreatment(reference: CGImage, delivered: CGImage, baseline: CGImage,
                                               name: String) throws {
        let expected = frameSamples(reference)
        let actual = frameSamples(delivered)
        let empty = frameSamples(baseline)
        try require(!expected.isEmpty && expected.count == actual.count && actual.count == empty.count,
                    "Could not compare frames for " + name)
        let channels = stride(from: 0, to: expected.count, by: 4).flatMap { [$0, $0 + 1, $0 + 2] }
        let changed = channels.filter { abs(Int(expected[$0]) - Int(empty[$0])) >= 25 }
        try require(changed.count >= 40, "No visible treatment in the rendered preview for " + name)
        let expectedDistance = changed.reduce(0) { $0 + abs(Int(actual[$1]) - Int(expected[$1])) }
        let baselineDistance = changed.reduce(0) { $0 + abs(Int(actual[$1]) - Int(empty[$1])) }
        try require(expectedDistance < baselineDistance,
                    "\(name): preview distance \(expectedDistance), clean MP4 distance \(baselineDistance), region \(changed.count)")
    }

    static func runUpscaleDiagnostic() async {
        let root = URL.documentsDirectory.appendingPathComponent("UpscaleDiagnostic")
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--dog-piper") {
                let dog = URL.documentsDirectory.appendingPathComponent("AI-diagnostic-dog.mp4")
                try await diagnosticPair(root: root, height: 720, model: .piper, frameCount: 6, fps: 12, external: dog,
                                         externalRange: 0..<0.5,
                                         externalCrop: CGRect(x: 1600, y: 710, width: 760, height: 530))
            } else if arguments.contains("--flower-only") {
                let flower = URL.documentsDirectory.appendingPathComponent("AI-diagnostic-flower.mp4")
                try await diagnosticPair(root: root, height: 540, model: .esr4, frameCount: 6, fps: 12, external: flower)
            } else {
                let only1080 = arguments.contains("--1080-only")
                if !only1080 { try await diagnosticPair(root: root, height: 720, model: .esr4, frameCount: 4, fps: 30) }
                try await diagnosticPair(root: root, height: 1080, model: .esr2,
                                         frameCount: only1080 ? 2 : 4, fps: only1080 ? 20 : 30)
            }
            try "PASS: real Core ML inference, 4K encoder and same-PTS MP4 comparison\n"
                .write(to: root.appendingPathComponent("Report.txt"), atomically: true, encoding: .utf8)
        } catch {
            try? "FAIL: \(error.localizedDescription)\n"
                .write(to: root.appendingPathComponent("Report.txt"), atomically: true, encoding: .utf8)
        }
    }

    private static func diagnosticPair(root: URL, height: Int, model: UpscaleModel, frameCount: Int, fps: Int, external: URL? = nil, externalRange: Range<Double> = 0.9..<5.905, externalCrop: CGRect? = nil) async throws {
        let folder = root.appendingPathComponent("\(height)p")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = CGSize(width: height * 16 / 9, height: height)
        let fixture = folder.appendingPathComponent("input.mp4")
        if let external {
            try FileManager.default.copyItem(at: external, to: fixture)
        } else {
            try await writeDiagnosticVideo(to: fixture, size: size, frames: frameCount, fps: fps,
                                       bitrate: height == 720 ? 380_000 : 18_000_000) { index in
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    let w = size.width
                    let h = size.height
                    for (offset, level) in [0.07, 0.26, 0.58, 0.90].enumerated() {
                        UIColor(white: level, alpha: 1).setFill()
                        UIBezierPath(rect: CGRect(x: 0, y: CGFloat(offset) * h / 4, width: w, height: h / 4)).fill()
                    }
                    for row in 0..<18 {
                        let x = w / 2 - 125 + CGFloat(index * 9)
                        let y = h / 2 - 95 + CGFloat(row * 10)
                        let luma: CGFloat = row.isMultiple(of: 2) ? 0.89 : 0.17
                        let attrs: [NSAttributedString.Key: Any] = [
                            .font: UIFont.monospacedSystemFont(ofSize: 8 + CGFloat(row % 5), weight: .medium),
                            .foregroundColor: UIColor(white: luma, alpha: 1)
                        ]
                        ("\(row) A8C-1  ДЕТАЛИ / texture lines / 720–1080" as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
                        for column in 0..<80 {
                            UIColor(white: (row + column).isMultiple(of: 2) ? 0.24 : 0.72, alpha: 1).setFill()
                            UIBezierPath(rect: CGRect(x: x + 250 + CGFloat(column * 2), y: y,
                                                      width: 2, height: 4)).fill()
                        }
                    }
                }
                guard let cg = image.cgImage else { throw EditError.message("Fixture has no bitmap") }
                return CIImage(cgImage: cg)
            }
        }
        let sourceStart = external == nil ? 0.0 : externalRange.lowerBound
        let sourceLength = external == nil ? Double(frameCount) / Double(fps) : externalRange.upperBound - externalRange.lowerBound
        try require(model.isBundled, "Missing real model " + model.auditIdentity)
        let middle = timelineTime(1.0 / Double(fps))
        let crop = external == nil ? CGRect(x: 1680, y: 945, width: 480, height: 270)
                                   : (externalCrop ?? CGRect(x: 1665, y: 980, width: 480, height: 270))
        let ci = CIContext(options: [.cacheIntermediates: false])
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        func writeCrop(_ image: CIImage, name: String) throws {
            guard let cg = ci.createCGImage(image, from: crop, format: .RGBA8, colorSpace: srgb),
                  let data = UIImage(cgImage: cg).pngData() else { throw EditError.message("Could not write 1:1 crop") }
            try data.write(to: folder.appendingPathComponent(name))
        }
        let profile = OutputProfile.ultraH264
        for variant in ["ordinary", "ai", "marker"] where variant != "marker" || height == 720 {
            var project = EditProject()
            project.canvas = .landscape
            project.fps = fps
            project.preserveSourceFPS = false
            project.aiFastProcessing = false
            project.exportBitrate = 55
            // Use the same saved per-clip model selection and RenderPlan/Exporter used by the editor.
            var clip = Clip(file: fixture.lastPathComponent, name: "\(height)p fixture", kind: .video,
                            sourceLength: sourceLength, sourceEnd: sourceStart + Double(frameCount) / Double(fps))
            clip.sourceStart = sourceStart
            clip.aiModelOverride = variant == "ordinary" ? .off : model
            clip.aiStrength = 1
            project.primary = [clip]
            let audit = UpscaleAudit(markerTime: variant == "marker" ? middle.seconds : nil) { buffer in
                guard timelineTime(buffer.presentationTimeStamp.seconds) == middle,
                      let imageBuffer = buffer.imageBuffer else { return }
                try? writeCrop(CIImage(cvPixelBuffer: imageBuffer), name: variant + "-before-encoder.png")
            }
            let trace = folder.appendingPathComponent(variant + "-trace.txt")
            defer { try? audit.report.write(to: trace, atomically: true, encoding: .utf8) }
            let plan = try await RenderPlan.make(project, media: folder, profile: profile, audit: audit)
            let file = folder.appendingPathComponent(variant + ".mp4")
            try await Exporter.write(plan, to: file) { _ in }
            if variant != "ordinary" {
                try require(audit.report.contains("encoder pts=" + String(format: "%.6f", middle.seconds) + " source=AI:" + model.auditIdentity),
                            "Encoder did not receive the selected model at the target PTS")
            }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let decoded = try await generator.image(at: middle)
            try require(decoded.actualTime == middle && decoded.image.width == 3840 && decoded.image.height == 2160,
                        "Decoded frame or PTS differs from the fixture")
            try writeCrop(CIImage(cgImage: decoded.image), name: variant + "-decoded.png")
            if variant == "marker" {
                for index in 0..<frameCount {
                    let frame = try await generator.image(at: timelineTime(Double(index) / Double(fps))).image
                    guard let target = frame.cropping(to: CGRect(x: 1900, y: 1060, width: 40, height: 40)) else {
                        throw EditError.message("Missing marker area")
                    }
                    let color = pixel(target)
                    let green = color[1] > color[0] + 85 && color[1] > color[2] + 85
                    try require(green == (index == 1), "Marker absent or leaked to frame \(index)")
                }
            }
        }
        for stage in ["before-encoder", "decoded"] {
            let a = try Data(contentsOf: folder.appendingPathComponent("ordinary-" + stage + ".png"))
            let b = try Data(contentsOf: folder.appendingPathComponent("ai-" + stage + ".png"))
            try require(a != b, "Selected model did not change pixels at stage " + stage)
        }
    }

    private static func writeDiagnosticVideo(to url: URL, size: CGSize, frames: Int, fps: Int, bitrate: Int,
                                             keyframeInterval: Int = 1,
                                             image: (Int) throws -> CIImage) async throws {
        let width = Int(size.width)
        let height = Int(size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate, AVVideoExpectedSourceFrameRateKey: fps,
                                              AVVideoMaxKeyFrameIntervalKey: keyframeInterval]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        try require(writer.startWriting(), "Could not start writing the fixture")
        writer.startSession(atSourceTime: .zero)
        let context = CIContext(options: [.cacheIntermediates: false])
        for index in 0..<frames {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw writer.error ?? EditError.message("Fixture encoder failed") }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard let pool = adaptor.pixelBufferPool else { throw EditError.message("Missing fixture pixel buffer pool") }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            guard let buffer else { throw EditError.message("Could not allocate fixture frame") }
            context.render(try image(index), to: buffer)
            try require(adaptor.append(buffer, withPresentationTime: timelineTime(Double(index) / Double(fps))),
                        "Could not append diagnostic frame")
        }
        writer.endSession(atSourceTime: timelineTime(Double(frames) / Double(fps)))
        input.markAsFinished()
        await writer.finishWriting()
        try require(writer.status == .completed, "Fixture writer did not finish")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw EditError.message(message) }
    }

    private static func frameSamples(_ image: CGImage) -> [UInt8] {
        let width = 192
        let height = 108
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        return rendered ? pixels : []
    }

    private static func pixel(_ image: CGImage) -> [Int] {
        var buffer = [UInt8](repeating: 0, count: 4)
        buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return buffer.prefix(3).map(Int.init)
    }

    private static func rms(_ file: URL) throws -> Float {
        let audio = try AVAudioFile(forReading: file)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 48000) else {
            throw EditError.message("Unable to allocate the test PCM buffer")
        }
        try audio.read(into: buffer)
        guard let samples = buffer.floatChannelData?.pointee, buffer.frameLength > 0 else {
            throw EditError.message("Empty audio output")
        }
        return sqrt((0..<Int(buffer.frameLength)).reduce(Float(0)) { $0 + samples[$1] * samples[$1] } / Float(buffer.frameLength))
    }

    private static func fixtureAudio(to url: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000),
              let channel = buffer.floatChannelData?.pointee else { throw EditError.message("Audio fixture unavailable") }
        buffer.frameLength = 48000
        for index in 0..<48000 { channel[index] = sin(Float(index) / 48_000 * 2 * .pi * 30) * 0.02 }
        let writer = try AVAudioFile(forWriting: url, settings: format.settings)
        try writer.write(from: buffer)
    }

    private static func fixtureVideo(to url: URL, width: Int = 160, height: Int = 90,
                                     fps: Int32 = 24, moving: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        try require(writer.canAdd(input), "No test video encoder")
        writer.add(input)
        try require(writer.startWriting(), "Cannot start fixture writer")
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw EditError.message("No test pixel pool") }
        let context = CIContext(options: [.useSoftwareRenderer: true])
        for index in 0..<Int(fps) {
            while !input.isReadyForMoreMediaData {
                try require(writer.status == .writing, "Fixture writer stopped")
                try await Task.sleep(nanoseconds: 4_000_000)
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            guard let buffer else { throw EditError.message("No test pixel buffer") }
            let color = index < Int(fps) / 2 ? CIColor(red: 0.85, green: 0.15, blue: 0.10)
                                           : CIColor(red: 0.10, green: 0.15, blue: 0.85)
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let frame: CIImage
            if moving {
                let mark = CGRect(x: 12 + (index * 5) % (width - 45), y: height / 3, width: 26, height: 28)
                frame = CIImage(color: CIColor(red: 1, green: 0.02, blue: 0.02)).cropped(to: mark)
                    .composited(over: CIImage(color: .black).cropped(to: bounds))
            } else {
                frame = CIImage(color: color).cropped(to: bounds)
            }
            context.render(frame, to: buffer)
            try require(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: fps)), "Fixture append failed")
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: timelineTime(1))
        await writer.finishWriting()
        try require(writer.status == .completed, "Fixture did not encode")
    }
}
#endif
