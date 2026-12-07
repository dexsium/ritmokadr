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

@MainActor
final class ExportSession: ObservableObject {
    static let shared = ExportSession()
    private static let identifier = (Bundle.main.bundleIdentifier ?? "com.dexsium.ritmokadr") + ".export"

    @Published private(set) var progress = 0.0
    @Published private(set) var running = false
    @Published private(set) var result: URL?
    @Published private(set) var projectID: UUID?
    @Published private(set) var profile: OutputProfile = .compatible
    @Published var error: String?
    @Published var saved = false

    private var work: Task<Void, Never>?
    private var backgroundTask: BGTask?
    private var lease = UIBackgroundTaskIdentifier.invalid
    private var registered = false
    private var requested = false

    func register() {
        guard #available(iOS 26.0, *), !registered else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
            MainActor.assumeIsolated { self.attach(task) }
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
        running = true
        projectID = project.id
        self.profile = profile
        lease = UIApplication.shared.beginBackgroundTask(withName: "Ritmokadr video export") { [weak self] in
            MainActor.assumeIsolated { self?.expireLease() }
        }
        if #available(iOS 26.0, *), registered {
            let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: "Ритмокадр",
                                                           subtitle: "Экспорт видео")
            request.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(request)
                requested = true
            } catch {
                // Keep the standard UIKit background allowance when the scheduler is busy.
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
                let plan = try await RenderPlan.make(project, media: media, profile: profile, backgroundSafe: true)
                try await Exporter.write(plan, to: url) { fraction in
                    Task { @MainActor in
                        guard self.running else { return }
                        self.updateProgress(fraction)
                    }
                }
                try Task.checkCancellation()
                updateProgress(1)
                result = url
                completed = true
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() { work?.cancel() }

    func clearResult() {
        guard !running else { return }
        result = nil
    }

    @available(iOS 26.0, *)
    private func attach(_ task: BGTask) {
        guard let continued = task as? BGContinuedProcessingTask, running, requested else {
            task.setTaskCompleted(success: false)
            return
        }
        backgroundTask = continued
        requested = false
        continued.progress.totalUnitCount = 1000
        continued.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.backgroundTask === continued else { return }
                self.error = "iOS остановила фоновый экспорт. Запустите экспорт снова."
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
        if backgroundTask == nil {
            error = "Время фонового экспорта истекло. Запустите экспорт снова."
            cancel()
        }
        endLease()
    }

    private func finish(success: Bool) {
        if requested {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
            requested = false
        }
        backgroundTask?.setTaskCompleted(success: success)
        backgroundTask = nil
        endLease()
        work = nil
        running = false
    }

    private func endLease() {
        guard lease != .invalid else { return }
        UIApplication.shared.endBackgroundTask(lease)
        lease = .invalid
    }
}

enum MotionAnalysis {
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

enum Media {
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

    static func ingest(_ url: URL, into directory: URL) async throws -> Clip {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = UUID().uuidString + "." + url.pathExtension
        let local = directory.appendingPathComponent(file)
        try FileManager.default.copyItem(at: url, to: local)
        do {
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                guard CIImage(contentsOf: local) != nil else { throw EditError.message("Формат изображения не поддерживается.") }
                return Clip(file: file, name: url.deletingPathExtension().lastPathComponent,
                            kind: .image, sourceLength: 3, sourceEnd: 3)
            }
            let asset = AVURLAsset(url: local)
            let hasVideo = !(try await asset.loadTracks(withMediaType: .video)).isEmpty
            let hasAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
            let length = try await asset.load(.duration).seconds
            guard (hasVideo || hasAudio), length.isFinite, length >= 0.04 else {
                throw EditError.message("Файл не содержит читаемого видео или звука.")
            }
            var clip = Clip(file: file, name: url.deletingPathExtension().lastPathComponent,
                            kind: hasVideo ? .video : .audio, sourceLength: length, sourceEnd: length)
            if hasVideo, let video = try await asset.loadTracks(withMediaType: .video).first {
                clip.sourceFPS = try await video.load(.nominalFrameRate)
            }
            return clip
        } catch {
            try? FileManager.default.removeItem(at: local)
            throw error
        }
    }

    static func beats(_ url: URL, for clip: Clip, limit: Double) throws -> [Marker] {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else { return [] }
        file.framePosition = min(file.length, AVAudioFramePosition(clip.sourceStart * rate))
        let end = min(file.length, AVAudioFramePosition(min(clip.sourceEnd, clip.sourceStart + limit * clip.speed) * rate))
        var baseline: Float = 0
        var previous: Float = 0
        var last = -1.0
        var markers: [Marker] = []
        while file.framePosition < end {
            try Task.checkCancellation()
            let time = (Double(file.framePosition) / rate - clip.sourceStart) / clip.speed + clip.position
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

    static func waveform(_ url: URL, clip: Clip) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 512) else { return [] }
        let count = 80
        var values: [Float] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let position = clip.sourceStart + Double(index) / Double(count) * (clip.sourceEnd - clip.sourceStart)
            file.framePosition = min(file.length, AVAudioFramePosition(position * rate))
            try file.read(into: buffer)
            guard let channel = buffer.floatChannelData?.pointee, buffer.frameLength > 0 else {
                values.append(0)
                continue
            }
            let peak = (0..<Int(buffer.frameLength)).map { abs(channel[$0]) }.max() ?? 0
            values.append(min(1, peak))
        }
        return values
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

    static func transcribe(_ url: URL, clip: Clip) async throws -> [Caption] {
        try await withAudio(from: url) { try await transcribeAudio($0, clip: clip) }
    }

    private static func transcribeAudio(_ url: URL, clip: Clip) async throws -> [Caption] {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition else {
            throw EditError.message("Локальное распознавание английской речи недоступно. Проверьте разрешение и наличие языковых ресурсов iOS.")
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
                            line.text += " " + segment.substring
                            line.end = end
                            current = line
                        } else {
                            if let current { captions.append(current) }
                            current = Caption(clipID: clip.id, text: segment.substring, start: start, end: end)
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
    static func write(_ plan: RenderPlan, to output: URL, progress: @escaping (Double) -> Void) async throws {
        let reader = try AVAssetReader(asset: plan.asset)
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
        var compression: [String: Any] = [AVVideoAverageBitRateKey: plan.bitrate]
        if plan.profile.main10 { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
        videoSettings[AVVideoCompressionPropertiesKey] = compression
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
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
        writer.startSession(atSourceTime: .zero)
        let duration = plan.asset.duration
        var ended = Set<Int>()
        var wroteVideo = false
        while ended.count < streams.count {
            try Task.checkCancellation()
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
                    wroteVideo = true
                    progress(min(0.99, sample.presentationTimeStamp.seconds / duration.seconds))
                }
            }
            if !advanced { try await Task.sleep(nanoseconds: 4_000_000) }
        }
        guard wroteVideo, reader.status != .failed else { throw reader.error ?? EditError.message("Нет кадров для экспорта.") }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? EditError.message("Не удалось завершить экспорт.") }
        succeeded = true
        progress(1)
    }

    static func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw EditError.message("Разрешите добавление видео в «Фото» в настройках iOS.") }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
