import AVKit
import CoreTransferable
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let keyframeMarkerWidth: CGFloat = 18
private let playheadWidth: CGFloat = 1
private let outputFrameRates = [24, 25, 30, 50, 60, 120]
private let accent = Color(red: 215 / 255, green: 237 / 255, blue: 159 / 255)
private let editorGraphite = Color(red: 16 / 255, green: 17 / 255, blue: 19 / 255)
private let timelineSurface = Color(red: 21 / 255, green: 22 / 255, blue: 25 / 255)
private let surface = Color(red: 23 / 255, green: 24 / 255, blue: 27 / 255)
private let transitionSurface = Color(red: 28 / 255, green: 30 / 255, blue: 34 / 255)
private let editorDivider = Color(red: 43 / 255, green: 45 / 255, blue: 50 / 255)
private let editorInk = Color(red: 240 / 255, green: 240 / 255, blue: 238 / 255)
private let editorSecondary = Color(red: 166 / 255, green: 169 / 255, blue: 179 / 255)
private let activeKeyColor = Color.green

struct PhotoAsset: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try Self.temporaryCopy(received.file)
        }
        FileRepresentation(importedContentType: .image) { received in
            try Self.temporaryCopy(received.file)
        }
    }

    private static func temporaryCopy(_ file: URL) throws -> Self {
        let output = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(file.pathExtension)
        try FileManager.default.copyItem(at: file, to: output)
        return Self(url: output)
    }
}

@main
struct RitmokadrApp: App {
    @StateObject private var library = Library()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ProjectsView(library: library)
                .environmentObject(ExportSession.shared)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    ExportSession.shared.updateScene(isActive: phase == .active, isBackground: phase == .background)
                }
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--export-smoke") {
                        await ExportSmoke.run()
                    } else if ProcessInfo.processInfo.arguments.contains("--generate-effect-previews") {
                        await ExportSmoke.generateEffectPreviews()
                    } else if ProcessInfo.processInfo.arguments.contains("--upscale-diagnostic") {
                        await ExportSmoke.runUpscaleDiagnostic()
                    }
                    #endif
                }
                .preferredColorScheme(.dark)
                .tint(accent)
                .alert("Хранилище проектов", isPresented: Binding(
                    get: { library.error != nil }, set: { if !$0 { library.error = nil } }
                )) { Button("OK") {} } message: { Text(library.error ?? "") }
        }
    }
}

struct ProjectsView: View {
    @ObservedObject var library: Library
    @State private var path: [UUID] = []
    @State private var deleting: EditProject?
    @State private var renaming: EditProject?
    @State private var name = ""
    @State private var selectingProjectMedia = false
    @State private var projectMedia: [PhotosPickerItem] = []
    @State private var importingProjectMedia = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Ритмокадр").font(.system(size: 44, weight: .black, design: .rounded))
                    Text("Проекты").font(.title2.bold()).foregroundStyle(.secondary)
                    Button {
                        selectingProjectMedia = true
                    } label: {
                        Label(importingProjectMedia ? "Импорт из медиатеки…" : "Новый проект",
                              systemImage: "plus.circle.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 55)
                            .background(accent, in: RoundedRectangle(cornerRadius: 16)).foregroundStyle(.black)
                    }
                    .buttonStyle(.plain)
                    .disabled(importingProjectMedia)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 20, leading: 20, bottom: 12, trailing: 20))
                ForEach(library.projects) { project in
                    HStack(spacing: 12) {
                        NavigationLink(value: project.id) {
                            HStack {
                                ProjectCover(project: project, directory: library.media)
                                    .frame(width: 70, height: 58).clipShape(RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(project.name).font(.headline)
                                    Text("\(stamp(project.duration)) · \(project.modified.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.foregroundStyle(.primary)
                        }.buttonStyle(.plain)
                        Menu {
                            Button("Переименовать") { name = project.name; renaming = project }
                            Button("Дублировать") { library.duplicate(project) }
                        } label: { Image(systemName: "ellipsis.circle").font(.title2).padding(6) }
                    }
                    .padding(10)
                    .background(surface, in: RoundedRectangle(cornerRadius: 16))
                    .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { deleting = project } label: { Label("Удалить", systemImage: "trash") }
                            .tint(.red)
                    }
                    .accessibilityAction(named: "Удалить проект") { deleting = project }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .photosPicker(isPresented: $selectingProjectMedia, selection: $projectMedia,
                          maxSelectionCount: 20, selectionBehavior: .ordered,
                          matching: .any(of: [.videos, .images]), preferredItemEncoding: .current)
            .onChange(of: projectMedia) { _, items in
                guard !items.isEmpty, !importingProjectMedia else { return }
                importingProjectMedia = true
                projectMedia = []
                Task { await createProject(from: items) }
            }
            #if DEBUG
            .task {
                let arguments = ProcessInfo.processInfo.arguments
                guard arguments.contains("--timeline-demo") || arguments.contains("--effect-preview-demo"),
                      path.isEmpty else { return }
                do {
                    let demo = try await ExportSmoke.timelineDemoProject(media: library.media)
                    if library.save(demo) { path.append(demo.id) }
                } catch {
                    library.error = error.localizedDescription
                }
            }
            #endif
            .navigationDestination(for: UUID.self) { id in
                if let project = library.projects.first(where: { $0.id == id }) {
                    Editor(project: project, library: library)
                }
            }
            .alert("Переименовать проект", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { project in
                TextField("Название", text: $name)
                Button("Сохранить") {
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { return }
                    var update = project
                    update.name = title
                    library.save(update)
                }
                Button("Отмена", role: .cancel) {}
            }
            .alert("Удалить проект?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { project in
                Button("Отмена", role: .cancel) {}
                Button("Удалить", role: .destructive) { library.delete(project) }
            } message: { project in
                Text("Проект «\(project.name)» будет удалён.")
            }
        }
    }

    private func createProject(from items: [PhotosPickerItem]) async {
        defer { importingProjectMedia = false }
        var project = EditProject()
        var firstError: Error?
        for item in items {
            do {
                guard let asset = try await item.loadTransferable(type: PhotoAsset.self) else {
                    throw EditError.message("Не удалось прочитать выбранный материал.")
                }
                defer { try? FileManager.default.removeItem(at: asset.url) }
                let clip = try await Media.ingest(asset.url, into: library.media)
                if clip.kind == .audio {
                    try? FileManager.default.removeItem(at: library.media.appendingPathComponent(clip.file))
                    throw EditError.message("Выберите фото или видео.")
                }
                project.addImportedVisual(clip, overlay: false)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        guard !project.primary.isEmpty else {
            library.error = firstError?.localizedDescription ?? "Не удалось импортировать материалы."
            return
        }
        guard library.save(project) else {
            for clip in project.primary {
                try? FileManager.default.removeItem(at: library.media.appendingPathComponent(clip.file))
            }
            return
        }
        path.append(project.id)
        if let firstError { library.error = "Часть материалов не импортирована. \(firstError.localizedDescription)" }
    }
}

private func stamp(_ value: Double) -> String {
    let frames = max(0, Int(value * 100))
    return String(format: "%02d:%02d.%02d", frames / 6000, frames / 100 % 60, frames % 100)
}

private struct Thumbnail: View {
    let clip: Clip?
    let directory: URL
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.white.opacity(0.08)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }
        }.task(id: clip.map { "\($0.file)-\($0.sourceStart)" }) {
            image = nil
            guard let clip else { return }
            let url = directory.appendingPathComponent(clip.file)
            if clip.kind == .image {
                image = UIImage(contentsOfFile: url.path)
            } else if clip.kind == .video {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 240, height: 160)
                if let result = try? await generator.image(at: timelineTime(clip.sourceStart)) {
                    image = UIImage(cgImage: result.image)
                }
            }
        }
    }
}

private struct ProjectCover: View {
    let project: EditProject
    let directory: URL

    var body: some View {
        GeometryReader { proxy in
            if let file = project.coverFile, let image = UIImage(contentsOfFile: directory.appendingPathComponent(file).path) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
            } else {
                Thumbnail(clip: project.primary.first, directory: directory)
            }
        }
    }
}

private struct Filmstrip: View {
    let clip: Clip
    let directory: URL
    let width: CGFloat
    let height: CGFloat
    @State private var frames: [UIImage?] = []

    private var count: Int { min(32, max(1, Int((width / 46).rounded(.up)))) }

    var body: some View {
        let tile = width / CGFloat(count)
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                ZStack {
                    Color.white.opacity(0.10)
                    if frames.indices.contains(index), let frame = frames[index] {
                        Image(uiImage: frame).resizable().scaledToFill()
                            .frame(width: tile, height: height).clipped()
                    }
                }.frame(width: tile, height: height)
            }
        }
        .task(id: "\(clip.file)-\(clip.sourceStart)-\(clip.sourceEnd)-\(count)") {
            let url = directory.appendingPathComponent(clip.file)
            let samples = count
            frames = Array(repeating: nil, count: samples)
            if clip.kind == .image {
                frames = Array(repeating: UIImage(contentsOfFile: url.path), count: samples)
                return
            }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 120, height: 100)
            generator.requestedTimeToleranceBefore = timelineTime(0.18)
            generator.requestedTimeToleranceAfter = timelineTime(0.18)
            for index in 0..<samples {
                guard !Task.isCancelled else { return }
                let position = (Double(index) + 0.30) / Double(samples)
                let seconds = clip.sourceStart + (clip.sourceEnd - clip.sourceStart) * position
                if let result = try? await generator.image(at: timelineTime(seconds)),
                   !Task.isCancelled, frames.indices.contains(index) {
                    frames[index] = UIImage(cgImage: result.image)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private enum Lane: String { case video = "Видео", overlay = "Наложение", audio = "Звук" }

private struct FileImportRequest: Identifiable {
    let id = UUID()
    let lane: Lane
    let original: Clip?

    var types: [UTType] {
        if original?.isTemplatePlaceholder == true { return [.image, .movie, .mpeg4Movie] }
        switch original?.kind {
        case .audio: return [.audio, .movie, .mpeg4Movie, .data]
        case .image: return [.image]
        case .video: return [.movie, .mpeg4Movie]
        case nil:
            if lane == .audio { return [.audio, .movie, .mpeg4Movie, .data] }
            if lane == .overlay { return [.movie, .image] }
            return [.movie, .image, .audio]
        }
    }
}

private struct FilesPicker: UIViewControllerRepresentable {
    let request: FileImportRequest
    let finish: ([URL]?) -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: ([URL]?) -> Void

        init(finish: @escaping ([URL]?) -> Void) { self.finish = finish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: request.types, asCopy: true)
        picker.allowsMultipleSelection = request.original == nil
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

private enum EditingTool: String {
    case edit = "Монтаж", audio = "Звук", text = "Текст", frame = "Кадр", color = "Цвет", quality = "Качество"
    case effects = "Эффекты", mask = "Маска", motion = "Движение", templates = "Шаблоны"

    var icon: String {
        switch self {
        case .edit: "scissors"
        case .audio: "waveform"
        case .text: "captions.bubble"
        case .frame: "crop"
        case .color: "circle.lefthalf.filled"
        case .quality: "wand.and.stars"
        case .effects: "sparkles.rectangle.stack"
        case .mask: "circle.dashed.inset.filled"
        case .motion: "viewfinder"
        case .templates: "rectangle.grid.1x2"
        }
    }
}

private enum InspectorMode { case full, trim, speed, format, transform, clipModel }

private struct InspectorRoute: Identifiable {
    let id = UUID()
    let tool: EditingTool
    let title: String
    var mode: InspectorMode = .full
}

private struct CanvasGestureChange {
    typealias Recognizer = SimultaneousGesture<DragGesture, SimultaneousGesture<MagnifyGesture, RotateGesture>>
    let translation: CGSize
    let magnification: CGFloat
    let degrees: Double
    private let rawDegrees: Double

    init(_ value: Recognizer.Value, previous: Self? = nil, resistedRotation: Bool = false) {
        translation = value.first?.translation ?? previous?.translation ?? .zero
        magnification = value.second?.first?.magnification ?? previous?.magnification ?? 1
        let raw = value.second?.second?.rotation.degrees ?? previous?.rawDegrees ?? 0
        rawDegrees = raw
        if resistedRotation {
            let magnitude = max(0, abs(raw) - 2)
            let angle = magnitude * (0.50 + 0.38 * min(1, magnitude / 60))
            degrees = raw < 0 ? -angle : angle
        } else {
            degrees = raw
        }
    }

    static func recognize(distance: CGFloat) -> Recognizer {
        SimultaneousGesture(DragGesture(minimumDistance: distance, coordinateSpace: .global),
                            SimultaneousGesture(MagnifyGesture(), RotateGesture()))
    }
}

private struct TimelineSegmentOutline: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if selected {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(accent, lineWidth: 1)
                    HStack {
                        Capsule().fill(accent).frame(width: 6, height: 24)
                        Spacer(minLength: 0)
                        Capsule().fill(accent).frame(width: 6, height: 24)
                    }.padding(.horizontal, 4)
                }.allowsHitTesting(false)
            }
        }
    }
}

private struct MaterialDraft {
    enum Target {
        case filter(UUID), clipEffect(UUID), timelineEffect(UUID), cut(UUID, UUID)
    }

    let target: Target
    var filter: ColorPreset?
    var effect: VideoEffect?
    var transition: CutTransition?
    var applyAllCuts = false
    var direction: CutDirection = .left
    var intensity = 0.65
    var start = 0.0
    var duration = 1.0
    var keys: [EffectIntensityKey]?

    var title: String {
        switch target {
        case .filter: "Фильтры"
        case .clipEffect: "Эффект клипа"
        case .timelineEffect: "Дорожка эффектов"
        case .cut: "Переход"
        }
    }

    func apply(to project: inout EditProject) {
        switch target {
        case .timelineEffect(let id):
            var effects = project.timelineEffects ?? []
            effects.removeAll { $0.id == id }
            if let effect {
                let end = min(project.duration, start + duration)
                if end > start { effects.append(TimelineVideoEffect(id: id, material: effect, intensity: intensity, start: start, end: end, keys: keys)) }
            }
            project.timelineEffects = effects.isEmpty ? nil : effects
        case .cut(let left, let right):
            guard let index = project.cutIndex(from: left, to: right) else { return }
            let indices = applyAllCuts ? Array(project.primary.indices.dropLast()) : [index]
            let previous = project
            for cut in indices {
                project.setTransition(after: cut, material: transition, duration: duration, direction: direction)
            }
            for index in project.audio.indices {
                guard let id = project.audio[index].linkedVideoID,
                      let videoIndex = project.primary.firstIndex(where: { $0.id == id }),
                      let before = previous.offset(of: id), let after = project.offset(of: id) else { continue }
                let sound = project.audio[index]
                project.audio[index].position += after - before
                if abs(sound.position - before) < project.frameStep {
                    project.audio[index].separatedFadeIn = project.crossfade(after: videoIndex - 1)
                }
                if abs(sound.position + sound.length - before - project.primary[videoIndex].length) < project.frameStep {
                    project.audio[index].separatedFadeOut = project.crossfade(after: videoIndex)
                }
            }
        case .filter(let id):
            project.updateVisualClip(id) { clip in
                clip.colorPreset = filter
                clip.colorIntensity = filter == nil ? nil : intensity
            }
        case .clipEffect(let id):
            project.updateVisualClip(id) { clip in
                clip.videoEffect = effect.map {
                    ClipVideoEffect(material: $0, intensity: intensity, sourceStart: start,
                                    sourceEnd: clip.sourceTime(at: clip.elapsed(at: start) + duration), keys: keys)
                }
            }
        }
    }
}

private struct SpeedStudioDraft {
    let clipID: UUID
    var curve: SpeedCurve?
    var editingGraph = false
    var point = 0
}

private struct SourceSlipDraft {
    let clipID: UUID
    let bounds: ClosedRange<Double>
    var delta = 0.0
}

private struct MotionStudioDraft {
    let clipID: UUID
    let pairs: [(UUID, UUID)]
    var segment = 0
    var property: MotionProperty = .position
    var changes: [MotionInterval] = []
    var editingGraph = false
    var leftID: UUID { pairs[segment].0 }
    var rightID: UUID { pairs[segment].1 }
}

private struct PreviewRequest: Equatable {
    let project: EditProject
    let comparison: Bool
    let profile: OutputProfile
    let proxies: [String: URL]
    let transitionRange: ClosedRange<Double>?
}

private struct CanvasAlignment: OptionSet {
    let rawValue: Int
    static let horizontal = Self(rawValue: 1 << 0)
    static let vertical = Self(rawValue: 1 << 1)
    static let frame = Self(rawValue: 1 << 2)
}

private struct ClipPreviewProjection {
    let base: MotionKey
    let point: CGPoint
    let zoomRatio: CGFloat
    let degrees: Double
}

private struct PreparedPreview {
    let player: AVPlayer
    let request: PreviewRequest
    let time: Double
}

struct Editor: View {
    @State private var project: EditProject
    @ObservedObject private var library: Library
    @State private var player = AVPlayer()
    @State private var time = 0.0
    @State private var observer: Any?
    @State private var preparedPreview: PreparedPreview?
    @State private var renderedPreviewURL: URL?
    @State private var renderedPreviewRange: ClosedRange<Double>?
    @State private var previewProxies: [String: URL] = [:]
    @State private var heldClipProjection: ClipPreviewProjection?
    @State private var selected: UUID?
    @State private var selectedCaption: UUID?
    @State private var selectedMarker: UUID?
    @State private var history = ProjectHistory()
    @State private var rippleRequest: RippleRequest?
    @State private var multiSelecting = false
    @State private var selectedClips: Set<UUID> = []
    @State private var photos: [PhotosPickerItem] = []
    @State private var selectingPhotos = false
    @State private var fileImport: FileImportRequest?
    @State private var pendingFileImport: FileImportRequest?
    @State private var compare = false
    @State private var pointsPerSecond = 62.0
    @State private var previousKeyContact: UUID?
    @State private var visibleTimelineCursorX: CGFloat?
    @GestureState private var magnification = 1.0
    @State private var error: String?
    @State private var busy: String?
    @EnvironmentObject private var exporter: ExportSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingExport = false
    @State private var comparingExport = false
    @State private var showingExportSettings = false
    @State private var storedCursor = 0.0
    @State private var profile: OutputProfile = .compatible
    @GestureState private var legacyTimelineMove: TimelineMove?
    @State private var nativeTimelineMove: TimelineMove?
    private var timelineMove: TimelineMove? { nativeTimelineMove ?? legacyTimelineMove }
    @State private var editorScrubStart: Double?
    @State private var tool: EditingTool?
    @State private var fullscreenPreview = false
    @GestureState private var holdingOriginalFrame = false
    @State private var originalFrameTime: Double?
    @State private var originalFrame: UIImage?
    @State private var comparingModels = false
    @State private var modelSummary: [UUID: String] = [:]
    @State private var preparingApple = false
    @State private var appleProgress = 0.0
    @State private var trackingTarget: Clip?
    @State private var analysisTask: Task<Void, Never>?
    @State private var subtitleExport: URL?
    @State private var titleStudio: TitleStudioRequest?
    @State private var showingTitleTiming = false
    @State private var deletingTitle: Caption?
    @State private var inspector: InspectorRoute?
    @State private var speedStudio: SpeedStudioDraft?
    @State private var sourceSlip: SourceSlipDraft?
    @State private var motionStudio: MotionStudioDraft?
    @State private var curveAutoplay = false
    @State private var curveLoopSeeking = false
    @State private var curveDragActive = false
    @State private var displayedSpeedClip: Clip?
    @State private var showingMaterials = false
    private enum CutCategory: String, CaseIterable {
        case all = "Все", blend = "Смешивание", movement = "Движение", reveal = "Раскрытие"
        var transitions: [CutTransition] {
            switch self {
            case .all: CutTransition.allCases
            case .blend: [.dissolve, .dip, .blur, .flash]
            case .movement: [.slide, .push, .zoom]
            case .reveal: [.wipe, .iris, .split]
            }
        }
    }

    @State private var cutCategory: CutCategory = .all
    @State private var cutAutoplay = false
    @State private var materialDraft: MaterialDraft?
    @State private var speechStrength = 0.65
    @State private var mediaTask: Task<Void, Never>?
    @State private var coverOpen = false
    @State private var coverPhoto: PhotosPickerItem?
    @State private var trimProposal: TrimProposal?
    @State private var previewHeightAdjustment: CGFloat = 0
    @State private var renamingEditorProject = false
    @State private var editorProjectName = ""
    @Environment(\.dismiss) private var dismissEditor
    @GestureState private var timelineResize = 0.0
    @GestureState private var draggedTitle: UUID?
    @GestureState private var titleGesture: CanvasGestureChange?
    @GestureState private var clipCanvasGesture: CanvasGestureChange?
    @State private var clipGestureValues: CanvasGestureChange?
    @State private var clipAlignment: CanvasAlignment?
    @GestureState private var timelineTrim: TimelineTrim?
    @State private var timelineTrimTravel = 0.0
    @State private var timelineBounds = CGRect.zero

    init(project: EditProject, library: Library) {
        _project = State(initialValue: project)
        _profile = State(initialValue: project.exportProfile ?? .compatible)
        _time = State(initialValue: min(project.timelineDuration, max(0, project.resumeTime ?? 0)))
        _storedCursor = State(initialValue: project.resumeTime ?? 0)
        self.library = library
    }

    private var clips: [Clip] { project.primary + project.overlays + project.audio }
    private var active: Clip? { clips.first { $0.id == selected } }
    private var marker: Marker? { project.markers.first { $0.id == selectedMarker } }
    private var caption: Caption? { project.captions.first { $0.id == selectedCaption } }
    private var scale: Double { min(280, max(14, pointsPerSecond * magnification)) }
    private var exporting: Bool { exporter.projectID == project.id && exporter.running }
    private var exported: URL? { exporter.projectID == project.id ? exporter.result : nil }

    private var editorContent: some View {
        GeometryReader { geometry in
            let upperWidth = max(1, geometry.size.width - 32)
            let canvas = project.canvasSize
            let editingInPanel = motionStudio != nil || materialDraft != nil || speedStudio != nil || sourceSlip != nil
            let naturalHeight = upperWidth * canvas.height / canvas.width
            let baseHeight = min(naturalHeight, geometry.size.height * (editingInPanel ? 0.26 : 0.41))
            let maximumHeight = max(baseHeight, min(naturalHeight, geometry.size.height * 0.54))
            let previewHeight = min(maximumHeight, max(min(baseHeight, 96),
                                                       baseHeight + previewHeightAdjustment + timelineResize))
            VStack(spacing: 0) {
                editorHeader
                preview.frame(height: previewHeight).padding(.horizontal, 16).padding(.top, 6)
                previewOptions.padding(.horizontal, 16).background { editorScrubArea }
                transport.padding(.horizontal, 12).padding(.bottom, 8).background { editorScrubArea }
                if project.timelineDuration > 0 && speedStudio?.editingGraph != true {
                    previewDivider
                    timelineShortcuts
                    timelineViewport
                } else {
                    Spacer(minLength: 0).background { editorScrubArea }
                }
                VStack(spacing: 0) {
                    statusPanel
                    if editingInPanel {
                        ViewThatFits(in: .vertical) {
                            editorTools
                            ScrollView { editorTools }
                        }.frame(maxHeight: geometry.size.height * 0.36)
                    } else {
                        editorTools.fixedSize(horizontal: false, vertical: true)
                    }
                }
                .background(editorGraphite.ignoresSafeArea(edges: .bottom))
                .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background { editorScrubArea.background(editorGraphite).ignoresSafeArea() }
        .toolbar(.hidden, for: .navigationBar)
        .alert("Название проекта", isPresented: $renamingEditorProject) {
            TextField("Название", text: $editorProjectName)
            Button("Отмена", role: .cancel) {}
            Button("Сохранить") {
                let name = editorProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { edit { $0.name = name } }
            }
        }
    }

    @ViewBuilder private var editorTools: some View {
        if let sourceSlip, let clip = clips.first(where: { $0.id == sourceSlip.clipID }) {
            sourceSlipPanel(sourceSlip, clip: clip)
        } else if let speedStudio, let clip = clips.first(where: { $0.id == speedStudio.clipID }) {
            speedStudioPanel(speedStudio, clip: clip)
        } else if let motionStudio {
            motionStudioPanel(motionStudio)
        } else if let materialDraft { materialPanel(materialDraft) }
        else if tool == .edit, let active, active.kind == .video { montageShelf(active) }
        else if let tool {
            if tool == .text { textShelf }
            else { contextShelf(tool) }
        } else { toolShelf }
    }

    private var editorHeader: some View {
        HStack(spacing: 8) {
            Button { dismissEditor() } label: {
                Image(systemName: "chevron.left").font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Назад к проектам")
            Menu {
                Button("Переименовать") { editorProjectName = project.name; renamingEditorProject = true }
                Button("Настройки экспорта") { showingExportSettings = true }
            } label: {
                HStack(spacing: 3) {
                    Text(project.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(editorSecondary)
                }.frame(minHeight: 44)
            }.layoutPriority(1)
            Spacer(minLength: 4)
            Button { showingExportSettings = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }.accessibilityLabel("Настройки экспорта")
            Button {
                if !exporting { export() }
                showingExport = true
            } label: {
                Label(exporting ? "Прогресс" : "Экспорт", systemImage: "square.and.arrow.up")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(minWidth: 93, minHeight: 36)
                    .foregroundStyle(editorGraphite)
                    .background(accent, in: RoundedRectangle(cornerRadius: 10))
                    .frame(minHeight: 44)
            }.disabled(project.primary.isEmpty || (exporter.running && !exporting))
        }.buttonStyle(.plain).foregroundStyle(editorInk).padding(.horizontal, 16)
    }

    private var previewOptions: some View {
        HStack {
            Menu {
                ForEach(Canvas.allCases, id: \.self) { canvas in
                    Button { edit { $0.canvas = canvas } } label: {
                        if project.canvas == canvas { Label(canvas.rawValue, systemImage: "checkmark") }
                        else { Text(canvas.rawValue) }
                    }
                }
            } label: {
                Label(project.canvas == .source ? "Исходник" : project.canvas.rawValue, systemImage: "chevron.down")
                    .font(.system(size: 10, weight: .semibold)).padding(.horizontal, 8)
                    .frame(height: 25)
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(editorDivider) }
                    .frame(minHeight: 44)
            }.accessibilityLabel("Формат проекта")
            Spacer()
            Label("До / После", systemImage: "rectangle.on.rectangle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(holdingOriginalFrame ? accent : editorSecondary)
                .frame(minHeight: 44).contentShape(Rectangle())
                .opacity(canShowOriginalFrame ? 1 : 0.35)
                .gesture(DragGesture(minimumDistance: 0).updating($holdingOriginalFrame) { _, held, _ in
                    held = true
                }, including: canShowOriginalFrame ? .all : .none)
                .accessibilityHint("Удерживайте для просмотра исходного кадра")
            Button { fullscreenPreview = true } label: {
                Image(systemName: "viewfinder").font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(project.primary.isEmpty).accessibilityLabel("Полноэкранный просмотр")
        }.buttonStyle(.plain).foregroundStyle(editorSecondary)
    }

    private var timelineViewport: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                timelineWithTrackHeaders
            }
                .onChange(of: selected) { _, selected in
                    if project.audio.contains(where: { $0.id == selected }) {
                        reader.scrollTo(Lane.audio.rawValue, anchor: .center)
                    } else if project.overlays.contains(where: { $0.id == selected }) {
                        reader.scrollTo(Lane.overlay.rawValue, anchor: .bottom)
                    }
                }
        }
            .frame(maxHeight: .infinity, alignment: .top)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { timelineBounds = $0 }
            .task(id: timelineTrim != nil || timelineMove != nil) { await autoscrollTimelineEdit() }
    }

    var body: some View {
        editorContent
        .sheet(isPresented: $showingExport) {
            exportSheet
        }
        .sheet(item: $rippleRequest) { request in
            RippleDeletionPanel(project: project, request: request) { deletion, start in
                player.pause()
                edit { $0 = deletion.result }
                selected = nil
                selectedCaption = nil
                selectedMarker = nil
                seek(start)
                rippleRequest = nil
            }
        }
        .sheet(isPresented: $showingExportSettings) {
            exportSettings
        }
        .sheet(item: $trackingTarget) { clip in
            TrackingPicker(clip: clip, url: library.media.appendingPathComponent(clip.file)) { region in
                trackingTarget = nil
                analyze(clip, region: region)
            }
        }
        .sheet(isPresented: $showingMaterials) { materialLibrary }
        .sheet(item: $titleStudio) { request in
            TitleStudio(request: request, clip: project.primary.first(where: { $0.id == request.caption.clipID }),
                        directory: library.media, delete: project.captions.contains(where: { $0.id == request.caption.id }) ? {
                            removeTitle(request.caption.id)
                            titleStudio = nil
                        } : nil, applyToSubtitles: { style in
                            edit { draft in
                                for index in draft.captions.indices where draft.captions[index].placement == nil || draft.captions[index].words != nil {
                                    draft.captions[index].copyStyle(from: style)
                                }
                            }
                            titleStudio = nil
                        }) { line in
                saveTitle(line)
                titleStudio = nil
            }
        }
        .sheet(item: $inspector, onDismiss: {
            if let pendingFileImport {
                fileImport = pendingFileImport
                self.pendingFileImport = nil
            }
        }) { route in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        toolOptions(route.tool, mode: route.mode)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }
                .navigationTitle(route.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { inspector = nil } } }
            }.presentationDetents([.medium, .large])
                .sheet(isPresented: $comparingModels) {
                    let clip = positionedClip
                    ComparisonPlayback(project: project, directory: library.media, profile: profile,
                                       time: time, clip: clip)
                }
        }
        .sheet(isPresented: $showingTitleTiming) {
            NavigationStack {
                ScrollView {
                    if let caption { VStack(alignment: .leading, spacing: 16) { captionInspector(caption) }.padding(18) }
                }.navigationTitle("Субтитры и тайминг").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Готово") { showingTitleTiming = false } }
                    }
            }.presentationDetents([.medium, .large])
        }
        .confirmationDialog("Удалить выбранный титр?", isPresented: Binding(
            get: { deletingTitle != nil }, set: { if !$0 { deletingTitle = nil } }
        ), presenting: deletingTitle) { title in
            Button("Удалить текст", role: .destructive) { removeTitle(title.id) }
            Button("Отмена", role: .cancel) {}
        }
        .sheet(isPresented: $coverOpen) { coverPanel }
        .confirmationDialog("Применить ИИ-обрезку?", isPresented: Binding(
            get: { trimProposal != nil }, set: { if !$0 { trimProposal = nil } }
        ), presenting: trimProposal) { proposal in
            Button("Применить") { acceptTrim(proposal) }
            Button("Отмена", role: .cancel) {}
        } message: { proposal in
            Text("Оставить от \(stamp(proposal.range.lowerBound)) до \(stamp(proposal.range.upperBound)) в исходном видео.")
        }
        .fullScreenCover(isPresented: $fullscreenPreview) {
            ZStack(alignment: .topTrailing) {
                previewCanvas.ignoresSafeArea().background(.black)
                Button { fullscreenPreview = false } label: {
                    Image(systemName: "xmark.circle.fill").font(.title).padding(16)
                }.accessibilityLabel("Закрыть полноэкранный просмотр")
            }
        }
        .onChange(of: holdingOriginalFrame) { _, held in
            originalFrame = nil
            if held { player.pause() }
            originalFrameTime = held ? time : nil
        }
        .task(id: originalFrameTime) {
            guard let originalFrameTime else { return }
            do {
                let frame = try await loadOriginalFrame(at: originalFrameTime)
                if !Task.isCancelled, holdingOriginalFrame { originalFrame = frame }
            } catch {
                if !Task.isCancelled, holdingOriginalFrame { self.error = error.localizedDescription }
            }
        }
        .sheet(item: $fileImport) { request in
            FilesPicker(request: request) { urls in finishFileImport(urls, request: request) }
        }
        .photosPicker(isPresented: $selectingPhotos, selection: $photos, maxSelectionCount: 20,
                      matching: .any(of: [.videos, .images]), preferredItemEncoding: .current)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            Task {
                await run("Чтение медиатеки") {
                    var loaded: [URL] = []
                    defer { for url in loaded { try? FileManager.default.removeItem(at: url) } }
                    for item in items {
                        if let imported = try await item.loadTransferable(type: PhotoAsset.self) { loaded.append(imported.url) }
                    }
                    guard !loaded.isEmpty else { throw EditError.message("Не удалось прочитать выбранные материалы.") }
                    try await importFiles(loaded, lane: .video, replacing: nil)
                }
                photos = []
            }
        }
        #if DEBUG
        .task {
            if ProcessInfo.processInfo.arguments.contains("--timeline-demo") { await recordTimelineDemo() }
            if ProcessInfo.processInfo.arguments.contains("--effect-preview-demo"), let clip = project.primary.first {
                selectCanvasClip(clip)
                openClipEffect(clip)
            }
        }
        #endif
        .task(id: previewRequest) { await refresh(previewRequest) }
        .onChange(of: selectedVisualClip.flatMap(keyUnderCursor)?.id, initial: true) { _, id in
            previousKeyContact = id
        }
        .task(id: curveLoopRange) {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled && curveAutoplay && !curveDragActive { playCurveInterval(restart: true) }
        }
        .task(id: previewProxySources) { await preparePreviewProxies() }
        .onChange(of: clipCanvasGesture == nil) { _, ended in
            if ended {
                clipGestureValues = nil
                clipAlignment = nil
            }
        }
        .onChange(of: profile) { _, value in edit { $0.exportProfile = value } }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { player.pause() }
            if phase == .background { persistCursor() }
        }
        .onChange(of: exporter.error) { _, message in
            if exporter.projectID == project.id, let message {
                error = message
                exporter.error = nil
            }
        }
        .onAppear {
            observePlayback(player)
        }
        .onDisappear {
            player.pause()
            persistCursor()
            if let observer { player.removeTimeObserver(observer); self.observer = nil }
            preparedPreview = nil
            if let renderedPreviewURL {
                player.replaceCurrentItem(with: nil)
                try? FileManager.default.removeItem(at: renderedPreviewURL)
                self.renderedPreviewURL = nil
                renderedPreviewRange = nil
            }
            heldClipProjection = nil
        }
        .alert("Ритмокадр", isPresented: Binding(get: { error != nil && !showingExport }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private var toolShelf: some View {
        ScrollView(.horizontal) {
        HStack(spacing: 5) {
            Menu {
                Button { selectingPhotos = true } label: {
                    Label("Медиатека", systemImage: "photo.on.rectangle")
                }
                fileAction("Видео или фото из «Файлов»", .video)
                fileAction("Наложение", .overlay)
                fileAction("Музыка", .audio)
            } label: { toolLabel("Добавить", icon: "plus", selected: false) }
                .disabled(busy != nil)
            ForEach([EditingTool.edit, .audio, .text, .effects, .mask, .motion, .frame, .color, .quality, .templates], id: \.self) { item in
                Button {
                    tool = tool == item ? nil : item
                } label: { toolLabel(item.rawValue, icon: item.icon, selected: tool == item) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tool == item ? .isSelected : [])
            }
        }.padding(.horizontal, 8).padding(.vertical, 7)
        }.scrollIndicators(.hidden).background(surface)
    }

    private var textShelf: some View {
        HStack(spacing: 0) {
            shelfBack
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    textAction("Добавить текст", icon: "text.badge.plus") { startTitle(tab: .style) }
                        .disabled(project.primary.isEmpty)
                    subtitleMenu(active?.kind == .audio ? active : titleTarget(videoOnly: true))
                    textAction("Шаблоны текста", icon: "rectangle.grid.2x2") { startTitle(tab: .templates) }
                        .disabled(project.primary.isEmpty)
                    if let caption {
                        textAction("Редактировать", icon: "character.cursor.ibeam") {
                            titleStudio = TitleStudioRequest(caption: caption, tab: .style)
                        }
                        textAction("Шрифт", icon: "textformat") { titleStudio = TitleStudioRequest(caption: caption, tab: .fonts) }
                        textAction("Стиль", icon: "textformat.size") { titleStudio = TitleStudioRequest(caption: caption, tab: .templates) }
                        textAction("Анимация", icon: "sparkle") { titleStudio = TitleStudioRequest(caption: caption, tab: .animation) }
                        textAction("Тайминг", icon: "clock") { showingTitleTiming = true }
                        textAction("Удалить текст", icon: "trash") { deletingTitle = caption }
                    }
                    if !project.captions.isEmpty {
                        if let subtitleExport {
                            ShareLink(item: subtitleExport) { toolLabel("Поделиться SRT", icon: "square.and.arrow.up", selected: false) }
                        } else {
                            textAction("Подготовить SRT", icon: "doc.badge.plus", action: prepareSubtitles)
                        }
                    }
                }.padding(.horizontal, 6)
            }.scrollIndicators(.hidden)
        }.padding(.vertical, 7).background(surface)
    }

    private var shelfBack: some View {
        Button { tool = nil } label: {
            Image(systemName: "chevron.left").font(.body.weight(.semibold))
                .frame(width: 40, height: 46)
        }.buttonStyle(.plain)
            .padding(.leading, 8)
            .accessibilityLabel("Вернуться к инструментам")
    }

    private func montageShelf(_ clip: Clip) -> some View {
        HStack(spacing: 0) {
            montageAction("Назад", icon: "chevron.left", color: editorSecondary) { tool = nil }
            Rectangle().fill(editorDivider).frame(width: 1, height: 45).accessibilityHidden(true)
            montageAction("Разделить", icon: "scissors", color: accent) { edit { $0.split(clip.id, at: time) } }
                .disabled(project.offset(of: clip.id) == nil)
            montageAction("Скорость", icon: "speedometer") { openSpeedStudio(clip) }
            montageAction("Громкость", icon: "speaker.wave.2") {
                inspector = InspectorRoute(tool: .audio, title: "Громкость")
            }
            montageAction("Эффекты", icon: "sparkles") { openClipEffect(clip) }
            Menu {
                contextActions(.edit)
            } label: { montageLabel("Ещё", icon: "ellipsis", color: editorInk) }
                .frame(maxWidth: .infinity)
        }.buttonStyle(.plain)
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .background(surface)
            .overlay(alignment: .top) { Rectangle().fill(editorDivider).frame(height: 1) }
    }

    private func montageAction(_ title: String, icon: String, color: Color = editorInk, action: @escaping () -> Void) -> some View {
        Button(action: action) { montageLabel(title, icon: icon, color: color) }
            .frame(maxWidth: .infinity)
    }

    private func montageLabel(_ title: String, icon: String, color: Color) -> some View {
        VStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(color)
            Text(title).font(.system(size: 10)).foregroundStyle(editorInk)
                .lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth: .infinity, minHeight: 55).contentShape(Rectangle())
    }

    private func contextShelf(_ tool: EditingTool) -> some View {
        HStack(spacing: 0) {
            shelfBack
            ScrollView(.horizontal) {
                HStack(spacing: 7) { contextActions(tool) }
                    .padding(.horizontal, 6)
            }.scrollIndicators(.hidden)
        }.padding(.vertical, 7).background(surface)
    }

    @ViewBuilder private func contextActions(_ tool: EditingTool) -> some View {
        switch tool {
        case .edit:
            if let active, project.offset(of: active.id) != nil {
                textAction("Разрезать", icon: "scissors") { edit { $0.split(active.id, at: time) } }
            }
            if let active, active.isTemplatePlaceholder == true {
                textAction("Заменить материал", icon: "arrow.trianglehead.clockwise") {
                    openFiles(.video, replacing: active)
                }
            }
            if let active, active.kind != .audio {
                textAction("Фильтры", icon: "camera.filters") { openFilter(active) }
                textAction("Эффекты", icon: "sparkles") { openClipEffect(active) }
            }
            if let active, active.kind != .audio {
                textAction(active.kind == .video ? "Удалить видео" : "Удалить фото", icon: "trash") { delete(active.id) }
            }
            textAction("Закрыть зазор", icon: "scissors") { openRippleDeletion() }
                .disabled(project.timelineDuration <= 0)
            inspectorAction("Обрезка", icon: "arrow.left.and.right", tool: tool, mode: .trim)
            if let active, active.kind == .video {
                textAction("Сдвиг исходника", icon: "arrow.left.and.right.square") { openSourceSlip(active) }
            }
            textAction("Скорость", icon: "speedometer") {
                if let active, active.kind == .video { openSpeedStudio(active) }
                else { inspector = InspectorRoute(tool: .audio, title: "Скорость", mode: .speed) }
            }.disabled(active == nil || active?.kind == .image)
            textAction("Метка монтажа", icon: "flag") { addTimelineMarker() }.disabled(project.primary.isEmpty)
            inspectorAction("Другие действия", icon: "ellipsis", tool: tool)
        case .audio:
            textAction("Добавить аудио", icon: "music.note") {
                openFiles(.audio)
            }.disabled(busy != nil)
            if let active, active.kind == .audio { subtitleMenu(active) }
            if let active, active.kind == .video {
                textAction("Отделить звук", icon: "waveform.path") { detachAudio(active) }
                    .disabled(busy != nil || active.hasSourceAudio == false || active.sourceAudioDetached == true)
            }
            inspectorAction("Звук клипа", icon: "waveform", tool: tool)
            if let active, active.kind == .audio {
                textAction("Удалить звук", icon: "trash") { delete(active.id) }
                textAction("Закрыть зазор", icon: "scissors") { openRippleDeletion() }
                textAction("Найти биты", icon: "metronome") { detectBeats(active) }.disabled(busy != nil)
            }
        case .effects:
            if let active, active.kind != .audio {
                textAction("Эффект клипа", icon: "sparkles") { openClipEffect(active) }
            }
            textAction("Дорожка эффектов", icon: "rectangle.badge.plus") { openTimelineEffect() }
                .disabled(project.primary.isEmpty)
            inspectorAction("Классические эффекты", icon: "slider.horizontal.3", tool: tool)
        case .mask:
            inspectorAction("Маска и хромакей", icon: "circle.dashed", tool: tool)
        case .motion:
            if let active, active.kind == .video {
                textAction("Стабилизировать", icon: "camera.filters") { analyze(active, region: nil) }.disabled(busy != nil)
                textAction("Трекинг", icon: "viewfinder") { trackingTarget = active }.disabled(busy != nil)
            }
            inspectorAction("Сила обработки", icon: "slider.horizontal.3", tool: tool)
        case .frame:
            inspectorAction("Формат", icon: "aspectratio", tool: tool, mode: .format)
            inspectorAction("Трансформация", icon: "crop.rotate", tool: tool, mode: .transform)
        case .color:
            if let active, active.kind != .audio { textAction("Фильтры", icon: "camera.filters") { openFilter(active) } }
            inspectorAction("Цветокоррекция", icon: "slider.horizontal.3", tool: tool)
            if let clip = selectedVisualClip {
                let key = keyUnderCursor(clip) != nil
                textAction(key ? "Удалить ключ" : "Добавить ключ", icon: key ? "diamond.fill" : "diamond") {
                    toggleMotionKey(clip)
                }.disabled(!canSetMotionKey(clip))
            }
        case .quality:
            inspectorAction("Улучшение", icon: "wand.and.stars", tool: tool)
            textAction(project.usesOpticalFlow ? "Поток включён" : "Оптический поток", icon: "film.stack") {
                inspector = InspectorRoute(tool: .quality, title: "Качество")
            }
            inspectorAction("Модель клипа", icon: "cpu", tool: tool, mode: .clipModel)
            textAction("Экспорт", icon: "square.and.arrow.up") { showingExportSettings = true }
        case .templates:
            textAction("Каталог", icon: "rectangle.grid.2x2") { showingMaterials = true }
            textAction("Мой шаблон", icon: "bookmark") { library.storeTemplate(of: project) }.disabled(project.primary.isEmpty)
        case .text:
            EmptyView()
        }
    }

    private func inspectorAction(_ title: String, icon: String, tool: EditingTool, mode: InspectorMode = .full) -> some View {
        textAction(title, icon: icon) { inspector = InspectorRoute(tool: tool, title: title, mode: mode) }
    }

    private func textAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                Text(title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }.padding(.horizontal, 8).frame(minWidth: 68, minHeight: 46)
        }.buttonStyle(.plain)
    }

    private func titleTarget(videoOnly: Bool = false) -> Clip? {
        let candidates = project.primary.filter { !videoOnly || $0.kind == .video }
        if let active, candidates.contains(where: { $0.id == active.id }) { return active }
        return candidates.last { clip in
            let start = project.offset(of: clip.id) ?? 0
            return time >= start && time <= start + clip.length
        } ?? candidates.first
    }

    private func startTitle(tab: TitleStudioTab) {
        guard let clip = titleTarget() else { return }
        addTitle(to: clip, tab: tab)
    }

    private var timelineShortcuts: some View {
        HStack(spacing: 12) {
            if multiSelecting {
                Button("Готово") { multiSelecting = false; selectedClips.removeAll() }
                Text("\(selectedClips.count)").monospacedDigit().accessibilityLabel("Выбрано клипов: \(selectedClips.count)")
                Menu("Действия") {
                    Button("Сгруппировать") { changeTimelineGroup(grouping: true) }.disabled(selectedClips.count < 2)
                    Button("Разгруппировать") { changeTimelineGroup(grouping: false) }
                        .disabled(!clips.contains { selectedClips.contains($0.id) && $0.timelineGroupID != nil })
                    Button("Переместить к курсору") {
                        if let anchor = selected ?? selectedClips.first { moveTimelineClips(anchor, to: time) }
                    }.disabled(selectedClips.isEmpty)
                }
            } else {
                Button { proposeTrim() } label: { Label("ИИ-обрезка", systemImage: "sparkles").font(.system(size: 12, weight: .semibold)) }
                    .disabled(busy != nil || !project.primary.contains(where: { $0.kind == .video }))
            }
            Spacer()
            Menu {
                Button("Обложка") { coverOpen = true }
                Button("Выбрать несколько клипов") {
                    multiSelecting = true
                    selectedClips = selected.map { project.expandedTimelineSelection([$0]) } ?? []
                }
                ForEach(RippleTrack.allCases) { track in
                    Button { toggleTrackLock(track) } label: {
                        Label(track.rawValue, systemImage: project.isLocked(track) ? "lock.fill" : "lock.open")
                    }
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 44, height: 36).contentShape(Rectangle())
            }.accessibilityLabel("Настройки таймлайна")
        }.buttonStyle(.plain).font(.caption).foregroundStyle(editorSecondary)
            .padding(.horizontal, 16).frame(height: 37)
            .overlay(alignment: .bottom) { Rectangle().fill(editorDivider).frame(height: 1) }
    }

    private func toggleTrackLock(_ track: RippleTrack) {
        edit { draft in
            var locks = Set(draft.lockedTracks ?? [])
            if locks.contains(track) { locks.remove(track) } else { locks.insert(track) }
            draft.lockedTracks = RippleTrack.allCases.filter(locks.contains)
        }
    }

    private func changeTimelineGroup(grouping: Bool) {
        do {
            var draft = project
            try draft.setTimelineGroup(selectedClips, grouping: grouping)
            try project.validateTrackLocks(in: draft)
            edit { $0 = draft }
        } catch { self.error = error.localizedDescription }
    }

    @discardableResult
    private func moveTimelineClips(_ anchor: UUID, to target: Double, before targetClip: UUID? = nil) -> Bool {
        let selection = selectedClips.contains(anchor) ? selectedClips : [anchor]
        do {
            let result = try project.movingTimelineClips(selection, anchor: anchor, to: target, before: targetClip)
            guard result != project else { return false }
            player.pause()
            edit { $0 = result }
            selected = anchor
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private var coverPanel: some View {
        NavigationStack {
            VStack(spacing: 18) {
                ProjectCover(project: project, directory: library.media)
                    .frame(width: 200, height: 134).clipShape(RoundedRectangle(cornerRadius: 16))
                Button { captureCover() } label: { Label("Кадр на \(stamp(time))", systemImage: "viewfinder") }
                    .buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(busy != nil)
                PhotosPicker(selection: $coverPhoto, matching: .images) {
                    Label("Выбрать фото", systemImage: "photo")
                }.disabled(busy != nil)
                if project.coverFile != nil {
                    Button("Сбросить обложку", role: .destructive) { edit { $0.coverFile = nil } }
                }
                if let busy { ProgressView(busy) }
            }.padding(20).navigationTitle("Обложка проекта").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { coverOpen = false } } }
        }.presentationDetents([.medium])
            .onChange(of: coverPhoto) { _, item in
                guard let item else { return }
                Task {
                    await run("Сохранение обложки") {
                        guard let imported = try await item.loadTransferable(type: PhotoAsset.self) else {
                            throw EditError.message("Не удалось открыть выбранное фото.")
                        }
                        defer { try? FileManager.default.removeItem(at: imported.url) }
                        guard let image = UIImage(contentsOfFile: imported.url.path) else {
                            throw EditError.message("Не удалось прочитать изображение.")
                        }
                        try saveCover(image)
                    }
                    coverPhoto = nil
                }
            }
    }

    private func captureCover() {
        player.pause()
        let snapshot = project
        let position = min(time, max(0, project.duration - 1 / Double(project.fps)))
        Task {
            await run("Подготовка обложки") {
                let plan = try await RenderPlan.make(snapshot, media: library.media, profile: profile, preview: true)
                let generator = AVAssetImageGenerator(asset: plan.asset)
                generator.videoComposition = plan.video
                generator.maximumSize = CGSize(width: 1024, height: 1024)
                generator.requestedTimeToleranceBefore = timelineTime(0.08)
                generator.requestedTimeToleranceAfter = timelineTime(0.08)
                let result = try await generator.image(at: timelineTime(position))
                try saveCover(UIImage(cgImage: result.image))
            }
        }
    }

    private func saveCover(_ image: UIImage) throws {
        let ratio = min(1, 1200 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = resized.jpegData(compressionQuality: 0.88) else { throw EditError.message("Не удалось записать обложку.") }
        let file = UUID().uuidString + ".jpg"
        let output = library.media.appendingPathComponent(file)
        try data.write(to: output, options: .atomic)
        edit { $0.coverFile = file }
        if project.coverFile != file { try? FileManager.default.removeItem(at: output) }
    }

    private struct TrimProposal {
        let clip: Clip
        let range: ClosedRange<Double>
    }

    private func proposeTrim() {
        let visible = project.primary.last { clip in
            let start = project.offset(of: clip.id) ?? 0
            return clip.kind == .video && time >= start && time < start + clip.length
        }
        guard let clip = active.flatMap({ $0.kind == .video ? $0 : nil })
            ?? visible ?? project.primary.first(where: { $0.kind == .video }) else { return }
        let url = library.media.appendingPathComponent(clip.file)
        Task {
            await run("ИИ-анализ клипа") {
                guard let range = try await MotionAnalysis.suggestTrim(clip, url: url) else {
                    error = "Не нашёл края, которые можно уверенно убрать. Клип сохранён целиком."
                    return
                }
                trimProposal = TrimProposal(clip: clip, range: range)
            }
        }
    }

    private func acceptTrim(_ proposal: TrimProposal) {
        guard clips.contains(proposal.clip) else { return }
        edit { draft in
            if let index = draft.primary.firstIndex(where: { $0.id == proposal.clip.id }) {
                draft.primary[index].sourceStart = proposal.range.lowerBound
                draft.primary[index].sourceEnd = proposal.range.upperBound
            } else if let index = draft.overlays.firstIndex(where: { $0.id == proposal.clip.id }) {
                draft.overlays[index].sourceStart = proposal.range.lowerBound
                draft.overlays[index].sourceEnd = proposal.range.upperBound
            }
        }
    }

    private func toolLabel(_ title: String, icon: String, selected: Bool) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold))
            Text(title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(width: 56, height: 46)
            .foregroundStyle(selected ? .black : .primary)
            .background(selected ? accent : .clear, in: RoundedRectangle(cornerRadius: 11))
    }

    @ViewBuilder private func toolOptions(_ tool: EditingTool, mode: InspectorMode = .full) -> some View {
        switch tool {
        case .edit:
            if let marker { markerInspector(marker) }
            else if let active { clipInspector(active, tool: tool, mode: mode) }
            else { Text("Выберите клип или метку на таймлайне.").foregroundStyle(.secondary) }
        case .audio:
            fileAction("Добавить аудиофайл", .audio)
            if let active { clipInspector(active, tool: tool, mode: mode) }
            if !project.audio.isEmpty && !project.captions.isEmpty {
                Toggle("Приглушать музыку во время субтитров", isOn: Binding(
                    get: { project.duckMusic == true }, set: { value in edit { $0.duckMusic = value } }
                ))
                if project.duckMusic == true {
                    control("Глубина приглушения", project.duckDepth ?? 0.7, 0...1) { value in edit { $0.duckDepth = value } }
                    control("Вход, с", project.duckAttack ?? 0.18, 0.02...2) { value in edit { $0.duckAttack = value } }
                    control("Выход, с", project.duckRelease ?? 0.18, 0.02...2) { value in edit { $0.duckRelease = value } }
                }
            }
        case .text:
            EmptyView()
        case .frame:
            if mode != .transform {
            Toggle("Предпросмотр из оригиналов", isOn: Binding(get: { project.preferOriginalPreview == true },
                set: { enabled in edit { $0.preferOriginalPreview = enabled } }))
            Picker("Формат", selection: Binding(get: { project.canvas }, set: setCanvas)) {
                ForEach(Canvas.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu)
            Picker("Кадров в секунду", selection: Binding(get: { project.fps }, set: { value in edit {
                $0.fps = value
                $0.preserveSourceFPS = false
            } })) {
                ForEach(outputFrameRates, id: \.self) { Text("\($0) кадр/с").tag($0) }
            }
            }
            if mode != .format, let active { clipInspector(active, tool: tool) }
            else if mode == .transform { Text("Выберите клип на таймлайне.").foregroundStyle(.secondary) }
        case .quality:
            if mode != .clipModel {
                opticalFlowControl
            }
            if mode == .clipModel {
                if let clip = positionedClip, clip.kind == .video { clipModelSettings(clip) }
                else { Text("Выберите видеоклип на таймлайне.").foregroundStyle(.secondary) }
            } else {
            if SuperResolution.available && !project.primary.isEmpty {
                if !profile.allowsAI {
                    Button("Переключить на 4K SDR для ИИ") { profile = .main10SDR }
                } else {
                    control("Улучшение \(profile.outputResolution) · весь проект", project.projectAI ?? 0, 0...1) { value in edit { $0.projectAI = value } }
                }
            }
            if let active { clipInspector(active, tool: tool) }
            else if !SuperResolution.available || project.primary.isEmpty {
                Text("Выберите клип, чтобы настроить улучшение.").foregroundStyle(.secondary)
            }
            }
        case .color:
            if let clip = active, clip.kind != .audio {
                control("Экспозиция", clip.exposure ?? 0, -2...2) { set(clip.id, \.exposure, Optional($0)) }
                control("Контраст", clip.contrast ?? 1, 0.65...1.5) { set(clip.id, \.contrast, Optional($0)) }
                control("Насыщенность", clip.saturation ?? 1, 0...2) { set(clip.id, \.saturation, Optional($0)) }
                control("Температура, K", clip.whiteTemperature ?? 0, -2500...2500) { set(clip.id, \.whiteTemperature, Optional($0)) }
                control("Оттенок", clip.tint ?? 0, -100...100) { set(clip.id, \.tint, Optional($0)) }
                control("Тени", clip.shadows ?? 0, 0...1) { set(clip.id, \.shadows, Optional($0)) }
                control("Светлые участки", clip.highlights ?? 1, 0...1) { set(clip.id, \.highlights, Optional($0)) }
                Button("Сбросить цвет") {
                    edit { draft in
                        draft.updateVisualClip(clip.id) {
                            $0.exposure = nil
                            $0.contrast = nil
                            $0.saturation = nil
                            $0.whiteTemperature = nil
                            $0.tint = nil
                            $0.shadows = nil
                            $0.highlights = nil
                        }
                    }
                }
            } else {
                Text("Выберите видео или фото на таймлайне.").foregroundStyle(.secondary)
            }
        case .effects:
            if let clip = active, clip.kind != .audio { effectOptions(clip) }
            else { Text("Выберите видео или фото для эффекта.").foregroundStyle(.secondary) }
        case .mask:
            if let clip = active, clip.kind != .audio { maskOptions(clip) }
            else { Text("Выберите слой, к которому нужно применить маску.").foregroundStyle(.secondary) }
        case .motion:
            if let clip = active, clip.kind == .video { motionOptions(clip) }
            else { Text("Выберите видеоклип для анализа движения.").foregroundStyle(.secondary) }
        case .templates:
            Button("Открыть каталог материалов") { showingMaterials = true }
            Button("Сохранить оформление проекта как шаблон") { library.storeTemplate(of: project) }
                .disabled(project.primary.isEmpty)
        }
    }

    private func clipModelSettings(_ clip: Clip) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(clip.name).font(.headline)
            Picker("ИИ-модель этого клипа", selection: Binding(
                get: { clip.aiModelOverride }, set: { set(clip.id, \.aiModelOverride, $0) }
            )) {
                Text("Как в проекте").tag(nil as UpscaleModel?)
                ForEach(UpscaleModel.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }
            let model = project.requestedModel(for: clip)
            Text(model.note).font(.footnote).foregroundStyle(.secondary)
            if model != .off {
                if !profile.allowsAI {
                    Button("Выбрать 4K SDR для обработки") { profile = .main10SDR }
                }
                if let summary = modelSummary[clip.id] {
                    Text(summary).font(.caption.weight(.semibold))
                }
                if model == .apple, #available(iOS 26.0, *) {
                    if preparingApple {
                        ProgressView("Подготовка модели Apple", value: appleProgress)
                    } else if modelSummary[clip.id]?.hasPrefix("Нужно загрузить") == true {
                        Button("Загрузить системную модель") { Task { await prepareAppleModel(only: clip.id) } }
                    }
                }
                control("Сила ИИ для клипа", project.upscaleStrength(for: clip), 0...1) {
                    set(clip.id, \.aiStrength, Optional($0))
                }
                Button("До / После в движении") { comparingModels = true }.disabled(!profile.allowsAI)
            }
        }
        .task(id: project) { await updateModelSummary() }
    }

    private func openFilter(_ clip: Clip) {
        materialDraft = MaterialDraft(target: .filter(clip.id), filter: clip.colorPreset, intensity: clip.colorIntensity ?? 0.65)
    }

    private func openClipEffect(_ clip: Clip) {
        let existing = clip.videoEffect
        materialDraft = MaterialDraft(target: .clipEffect(clip.id), effect: existing?.material,
                                      intensity: existing?.intensity ?? VideoEffect.defaultIntensity, start: existing?.sourceStart ?? clip.sourceStart,
                                      duration: existing.map { clip.elapsed(at: $0.sourceEnd) - clip.elapsed(at: $0.sourceStart) } ?? clip.length,
                                      keys: existing?.keys)
    }

    private func openTimelineEffect(_ effect: TimelineVideoEffect? = nil) {
        let start = effect?.start ?? min(time, max(0, project.duration - 0.1))
        materialDraft = MaterialDraft(target: .timelineEffect(effect?.id ?? UUID()), effect: effect?.material,
                                      intensity: effect?.intensity ?? VideoEffect.defaultIntensity, start: start,
                                      duration: effect.map { $0.end - $0.start } ?? min(2, project.duration - start), keys: effect?.keys)
        if let effect { seekInside(effect.start...effect.end) }
    }

    private func openTransition(_ index: Int) {
        let clip = project.primary[index]
        let limit = project.transitionLimit(after: index)
        guard limit > 0 else { return }
        guard !project.isLocked(.video) else { return }
        let saved = project.crossfade(after: index)
        cutCategory = .all
        materialDraft = MaterialDraft(target: .cut(clip.id, project.primary[index + 1].id),
                                      transition: saved > 0 ? clip.transitionMaterial ?? .dissolve : nil,
                                      direction: saved > 0 ? clip.transitionDirection ?? .left : .left,
                                      duration: min(limit, saved > 0 ? saved : 0.45))
        player.pause()
        if let range = curveLoopRange { seek(range.lowerBound) }
    }

    private func materialPanel(_ draft: MaterialDraft) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Button { closeMaterial() } label: { Image(systemName: "xmark").frame(width: 40, height: 35) }
                    .accessibilityLabel("Отменить материал")
                Text(draft.title).font(.headline)
                Spacer()
                if case .clipEffect = draft.target {
                    effectPreviewCredits
                } else if case .timelineEffect = draft.target {
                    effectPreviewCredits
                }
                Button {
                    edit { draft.apply(to: &$0) }
                    closeMaterial()
                } label: { Label("Применить", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent).foregroundStyle(.black)
            }
            if case .cut = draft.target {
                Picker("Категория переходов", selection: $cutCategory) {
                    ForEach(CutCategory.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) {
                        cutCard(nil, draft: draft)
                        ForEach(cutCategory.transitions) { cutCard($0, draft: draft) }
                    }
                }.frame(height: 64).scrollIndicators(.hidden)
            } else if case .filter = draft.target {
                ScrollView(.horizontal) {
                    materialCards(ColorPreset.allCases, selection: draft.filter, sample: MaterialThumbnail.Sample.color) {
                        materialDraft?.filter = $0
                    }.padding(.horizontal, 4)
                }.scrollIndicators(.hidden)
            } else {
                EffectPreviewStrip(selection: draft.effect) { materialDraft?.effect = $0 } clear: {
                    textAction("Без материала", icon: "minus.circle") { materialDraft?.effect = nil }
                        .background(draft.effect == nil ? accent.opacity(0.26) : .white.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 9))
                }
            }
            materialControls(draft)
        }
        .padding(8)
        .background(transitionSurface)
    }

    private var effectPreviewCredits: some View {
        Menu {
            if let motion = URL(string: "https://commons.wikimedia.org/wiki/File:Simple_step_demo.ogv"),
               let lights = URL(string: "https://commons.wikimedia.org/wiki/File:Juggling_with_swing_poi.webm") {
                Link("Simple step demo · Secarver7 · CC BY 3.0", destination: motion)
                Link("Juggling with swing poi · Visualfracto · CC0 1.0", destination: lights)
            }
        } label: {
            Image(systemName: "info.circle").frame(width: 32, height: 35)
        }.accessibilityLabel("Авторы видео для миниатюр")
    }

    private func closeMaterial() {
        if let draft = materialDraft, case .cut = draft.target { player.pause() }
        cutAutoplay = false
        materialDraft = nil
    }

    private func chooseTransition(_ value: CutTransition?) {
        let sameTransition = materialDraft?.transition == value
        player.pause()
        cutAutoplay = true
        materialDraft?.transition = value
        if value == nil { materialDraft?.applyAllCuts = false }
        if sameTransition { playCurveInterval(restart: true) }
    }

    #if DEBUG
    private func recordTimelineDemo() async {
        func seekAndSettle(_ position: Double) async {
            seek(position)
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                if let visibleTimelineCursorX, abs(visibleTimelineCursorX - time * scale) <= 0.6 { break }
            }
        }

        func checkpoint(_ name: String) async {
            try? name.write(to: URL.documentsDirectory.appendingPathComponent("Timeline-\(name).txt"),
                            atomically: true, encoding: .utf8)
            try? await Task.sleep(for: .seconds(3))
        }

        guard let clip = project.primary.first, let audio = project.audio.first else { return }
        selectCanvasClip(audio)
        guard selected == audio.id, tool == .audio else { return }
        selectCanvasClip(clip)
        guard selected == clip.id, tool == .edit else { return }
        edit { draft in
            draft.updateVisualClip(clip.id) { item in
                for (time, zoom) in [(0.25, 1.0), (1.4, 1.12)] {
                    var key = item.motion(at: time)
                    key.zoom = zoom
                    item.setMotionKey(key, at: time)
                }
            }
        }
        for _ in 0..<120 {
            if player.currentItem?.status == .readyToPlay { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard let selected = selectedVisualClip, player.currentItem?.status == .readyToPlay else { return }
        guard let first = selected.motion?.first, let last = selected.motion?.last else { return }
        clearSelection()
        selectCanvasClip(selected)
        let firstTime = keyProjectTime(first, in: selected).seconds
        let lastTime = keyProjectTime(last, in: selected).seconds
        await seekAndSettle(0.05)
        guard keyUnderCursor(selected) == nil, motionCurvePairs(selected).isEmpty else { return }
        for zoom in [62.0, 130.0] {
            pointsPerSecond = zoom
            for sign in [-1.0, 1.0] {
                await seekAndSettle(firstTime + sign * 9 / zoom)
                guard keyUnderCursor(selected)?.id == first.id, motionCurvePairs(selected).isEmpty else { return }
                await seekAndSettle(firstTime + sign * 10 / zoom)
                guard keyUnderCursor(selected) == nil else { return }
            }
        }
        pointsPerSecond = 14
        let midpoint = (firstTime + lastTime) / 2
        await seekAndSettle(midpoint + 0.04)
        guard keyUnderCursor(selected)?.id == last.id else { return }
        try? await Task.sleep(for: .milliseconds(150))
        await seekAndSettle(midpoint)
        guard keyUnderCursor(selected)?.id == last.id else { return }
        pointsPerSecond = 62
        await seekAndSettle(0.8)
        guard keyUnderCursor(selected) == nil, motionCurvePairs(selected).count == 1 else { return }
        try? await Task.sleep(for: .milliseconds(600))
        await checkpoint("BetweenKeyframes")
        await seekAndSettle(firstTime + 9 / scale)
        guard keyUnderCursor(selected)?.id == first.id else { return }
        try? await Task.sleep(for: .milliseconds(600))
        await checkpoint("Montage")
        toggleMotionKey(selected)
        guard let afterDelete = selectedVisualClip, keyUnderCursor(afterDelete) == nil else { return }
        undoEdit()
        guard selectedVisualClip?.motion?.first?.id == first.id, selectedVisualClip?.motion?.first?.sourceTime == first.sourceTime else { return }
        redoEdit()
        guard selectedVisualClip?.motion?.count == 1 else { return }
        await seekAndSettle(0.8)
        if let current = selectedVisualClip { toggleMotionKey(current) }
        guard let afterAdd = selectedVisualClip, keyUnderCursor(afterAdd) != nil else { return }
        clearSelection()
        edit { draft in
            let originals = draft.primary
            for _ in 0..<2 {
                draft.primary += originals.map { clip in
                    var copy = clip
                    copy.id = UUID()
                    return copy
                }
            }
        }
        let index = 6
        guard project.duration > 12, project.primary.indices.contains(index + 1) else { return }
        let left = project.primary[index].id
        let right = project.primary[index + 1].id
        openTransition(index)
        try? await Task.sleep(for: .seconds(2))
        chooseTransition(.wipe)
        guard let boundary = previewRequest.project.offset(of: right), boundary > 12 else { return }
        var playedAcrossCut = false
        for _ in 0..<180 {
            if player.rate > 0, time > boundary + 0.5, let renderedPreviewRange,
               renderedPreviewRange.upperBound - renderedPreviewRange.lowerBound < 3 {
                playedAcrossCut = true
                break
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard playedAcrossCut, let draft = materialDraft else { return }
        cutAutoplay = false
        player.pause()
        seek(boundary + draft.duration / 2)
        try? await Task.sleep(for: .milliseconds(500))
        await checkpoint("Transition")
        if let draft = materialDraft { edit { draft.apply(to: &$0) } }
        closeMaterial()
        guard project.cutIndex(from: left, to: right) == index, project.crossfade(after: index) > 0 else { return }
        openTransition(index)
        try? await Task.sleep(for: .seconds(2))
        guard materialDraft?.transition == .wipe else { return }
        try? "PASS\n".write(to: URL.documentsDirectory.appendingPathComponent("TimelineDemo.txt"),
                             atomically: true, encoding: .utf8)
    }
    #endif

    private func cutCard(_ value: CutTransition?, draft: MaterialDraft) -> some View {
        Button { chooseTransition(value) } label: {
            VStack(spacing: 3) {
                if let value { MaterialThumbnail(sample: .cut(value)) }
                else { Image(systemName: "slash.circle").frame(height: 30) }
                Text(value?.title ?? "Нет").font(.caption2.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.65)
            }
            .frame(width: 76, height: 60)
            .background(value == draft.transition ? accent.opacity(0.26) : .white.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
            .accessibilityAddTraits(value == draft.transition ? .isSelected : [])
    }

    private func materialCards<M: CatalogMaterial>(_ values: [M], selection: M?,
                                                    sample: @escaping (M) -> MaterialThumbnail.Sample,
                                                    choose: @escaping (M?) -> Void) -> some View {
        LazyHStack(spacing: 6) {
            textAction("Без материала", icon: "minus.circle") { choose(nil) }
                .background(selection == nil ? accent.opacity(0.26) : .white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            ForEach(values) { value in
                Button { choose(value) } label: {
                    VStack(spacing: 3) {
                        MaterialThumbnail(sample: sample(value))
                        Text(value.title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.74)
                    }.padding(4).frame(width: 92, height: 65)
                        .background(value == selection ? accent.opacity(0.26) : .white.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(value == selection ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private func materialControls(_ draft: MaterialDraft) -> some View {
        switch draft.target {
        case .filter:
            if draft.filter != nil { materialIntensity(draft) }
        case .clipEffect(let id):
            if draft.effect != nil, let clip = clips.first(where: { $0.id == id }) {
                let clipOffset = project.offset(of: clip.id) ?? clip.position
                let sourceTime = clip.sourceTime(at: time - clipOffset)
                let end = clip.sourceTime(at: clip.elapsed(at: draft.start) + draft.duration)
                effectKeyControls(draft, keyTime: sourceTime, enabled: time >= clipOffset && sourceTime >= draft.start && sourceTime < end)
                let limit = max(0.04, clip.length - clip.elapsed(at: draft.start))
                control("Длительность эффекта, с", draft.duration, min(0.04, limit)...limit) { materialDraft?.duration = $0 }
            }
        case .timelineEffect:
            if draft.effect != nil {
                effectKeyControls(draft, keyTime: time, enabled: time >= draft.start && time < draft.start + draft.duration)
                let limit = max(0.04, project.duration - draft.start)
                control("Длительность на дорожке, с", draft.duration, min(0.04, limit)...limit) { materialDraft?.duration = $0 }
            }
        case .cut(let left, let right):
            if draft.transition != nil, let index = project.cutIndex(from: left, to: right) {
                let limit = project.transitionLimit(after: index)
                if limit > 0 {
                    control("Длительность, с (до \(limit.formatted(.number.precision(.fractionLength(2)))))",
                            draft.duration, min(limit, 1 / Double(project.fps))...limit) { value in
                        materialDraft?.duration = value
                        cutAutoplay = true
                    }
                }
                if draft.transition?.directional == true {
                    Picker("Направление", selection: Binding(get: { draft.direction }, set: { materialDraft?.direction = $0; cutAutoplay = true })) {
                        ForEach(CutDirection.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                }
            }
            Toggle("Применить ко всем", isOn: Binding(get: { draft.applyAllCuts }, set: { materialDraft?.applyAllCuts = $0 }))
                .font(.subheadline).disabled(draft.transition == nil)
            if draft.applyAllCuts && draft.transition != nil {
                let notices = project.primary.indices.dropLast().compactMap { index -> String? in
                    let limit = project.transitionLimit(after: index)
                    let label = "\(index + 1)–\(index + 2)"
                    if limit == 0 { return label + " пропуск" }
                    if limit + 0.0001 < draft.duration {
                        return label + " до " + limit.formatted(.number.precision(.fractionLength(2))) + " с"
                    }
                    return nil
                }
                if !notices.isEmpty {
                    Text(notices.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func effectKeyControls(_ draft: MaterialDraft, keyTime: Double, enabled: Bool) -> some View {
        let keys = draft.keys ?? []
        let current = keys.first { abs($0.time - keyTime) < 0.0005 }
        let value = EffectIntensityKey.value(at: keyTime, keys: keys, fallback: draft.intensity)
        return VStack(alignment: .leading, spacing: 4) {
            control("Интенсивность", value, 0...1) { intensity in
                if keys.isEmpty {
                    materialDraft?.intensity = intensity
                } else if enabled {
                    materialDraft?.keys = EffectIntensityKey.setting(intensity, at: keyTime, in: keys)
                }
            }.disabled(!keys.isEmpty && !enabled)
            HStack {
                Button {
                    if let current {
                        let remaining = keys.filter { $0.id != current.id }
                        if remaining.isEmpty { materialDraft?.intensity = current.intensity }
                        materialDraft?.keys = remaining.isEmpty ? nil : remaining
                    } else {
                        materialDraft?.keys = EffectIntensityKey.setting(value, at: keyTime, in: keys)
                    }
                } label: {
                    Label(current == nil ? "Добавить ключ" : "Удалить ключ",
                          systemImage: current == nil ? "diamond" : "diamond.fill")
                }.buttonStyle(.bordered).disabled(!enabled)
                Text("Ключей: \(keys.count)").font(.caption).foregroundStyle(.secondary)
                if !keys.isEmpty {
                    Spacer()
                    Button("Сбросить ключи") {
                        materialDraft?.keys = nil
                        materialDraft?.intensity = value
                    }.font(.caption)
                }
            }
        }
    }

    private func materialIntensity(_ draft: MaterialDraft) -> some View {
        control("Интенсивность", draft.intensity, 0...1) { materialDraft?.intensity = $0 }
    }

    private var materialLibrary: some View {
        NavigationStack {
            List {
                Section("Шаблоны «Ритмокадра»") {
                    ForEach(EditTemplate.allCases, id: \.self) { template in
                        Button {
                            edit { draft in template.apply(to: &draft) }
                            showingMaterials = false
                        } label: { Label(template.rawValue, systemImage: "rectangle.grid.1x2") }
                            .disabled(project.primary.isEmpty)
                    }
                }
                Section("Мои шаблоны") {
                    Button("Сохранить оформление проекта") { library.storeTemplate(of: project) }
                        .disabled(project.primary.isEmpty)
                    ForEach(library.templates) { template in
                        Button {
                            edit { draft in template.apply(to: &draft) }
                            showingMaterials = false
                        } label: { Label(template.name, systemImage: "bookmark") }
                            .disabled(project.primary.isEmpty)
                            .swipeActions { Button("Удалить", role: .destructive) { library.removeTemplate(template.id) } }
                    }
                }
                Section("Эффекты для выбранного клипа") {
                    ForEach(ClipLook.allCases, id: \.self) { effect in
                        Button(effect.rawValue) {
                            guard let active else { return }
                            set(active.id, \.look, Optional(effect))
                            showingMaterials = false
                            tool = .effects
                        }.disabled(active == nil || active?.kind == .audio)
                    }
                }
                Section("Стили выбранного титра") {
                    ForEach(CaptionPreset.allCases, id: \.self) { preset in
                        Button(preset.title) {
                            guard let caption else { return }
                            edit { project in
                                guard let index = project.captions.firstIndex(where: { $0.id == caption.id }) else { return }
                                preset.apply(to: &project.captions[index])
                            }
                            showingMaterials = false
                        }.disabled(caption == nil)
                    }
                }
            }.navigationTitle("Материалы").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { showingMaterials = false } } }
        }
    }

    private func effectOptions(_ clip: Clip) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Эффект", selection: Binding(get: { clip.look ?? .original }, set: { set(clip.id, \.look, Optional($0)) })) {
                ForEach(ClipLook.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if clip.look != nil && clip.look != .original {
                control("Сила эффекта", clip.lookStrength ?? 0.65, 0...1) { set(clip.id, \.lookStrength, Optional($0)) }
            }
            if project.overlays.contains(where: { $0.id == clip.id }) {
                Picker("Смешивание", selection: Binding(get: { clip.blend ?? .normal }, set: { set(clip.id, \.blend, Optional($0)) })) {
                    ForEach(LayerBlend.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
        }
    }

    @ViewBuilder private func maskOptions(_ clip: Clip) -> some View {
        Picker("Форма", selection: Binding(get: { clip.mask?.shape }, set: { shape in
            if let shape { changeMask(clip) { $0.shape = shape } }
            else { set(clip.id, \.mask, nil) }
        })) {
            Text("Без маски").tag(nil as MaskShape?)
            ForEach(MaskShape.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }
        if let mask = clip.mask {
            if mask.shape != .split {
                control("Ширина", mask.width, 0.05...1.5) { value in changeMask(clip) { $0.width = value } }
                control("Высота", mask.height, 0.05...1.5) { value in changeMask(clip) { $0.height = value } }
                control("Сдвиг по X", mask.x, -0.5...0.5) { value in changeMask(clip) { $0.x = value } }
            }
            control("Сдвиг по Y", mask.y, -0.5...0.5) { value in changeMask(clip) { $0.y = value } }
            control("Угол маски, °", mask.angle ?? 0, -180...180) { value in changeMask(clip) { $0.angle = value } }
            control("Растушёвка", mask.feather, 0...0.2) { value in changeMask(clip) { $0.feather = value } }
            Toggle("Инверсия", isOn: Binding(get: { mask.inverted }, set: { value in changeMask(clip) { $0.inverted = value } }))
            Toggle("Размывать область маски", isOn: Binding(get: { mask.blurAmount != nil }, set: { enabled in
                changeMask(clip) { $0.blurAmount = enabled ? 0.5 : nil }
            }))
            if let amount = mask.blurAmount {
                control("Размытие", amount, 0...1) { value in changeMask(clip) { $0.blurAmount = value } }
            }
        }
        Picker("Хромакей", selection: Binding(get: { clip.chromaColor }, set: { set(clip.id, \.chromaColor, $0) })) {
            Text("Выкл.").tag(nil as ChromaColor?)
            ForEach(ChromaColor.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }
        if clip.chromaColor != nil {
            control("Чувствительность", clip.chromaStrength ?? 0.5, 0...1) { set(clip.id, \.chromaStrength, Optional($0)) }
        }
        if clip.kind == .video {
            Toggle("Оставить человека", isOn: Binding(get: { clip.isolatePerson == true }, set: {
                set(clip.id, \.isolatePerson, Optional($0))
            }))
        }
    }

    private func changeMask(_ clip: Clip, _ modify: (inout ClipMask) -> Void) {
        var mask = active?.id == clip.id ? active?.mask ?? ClipMask() : clip.mask ?? ClipMask()
        modify(&mask)
        set(clip.id, \.mask, Optional(mask))
    }

    @ViewBuilder private func motionOptions(_ clip: Clip) -> some View {
        Button("Стабилизировать") { analyze(clip, region: nil) }.disabled(busy != nil)
        if clip.stabilization != nil {
            control("Сила стабилизации", clip.stabilizationStrength ?? 0.7, 0...1) { set(clip.id, \.stabilizationStrength, Optional($0)) }
        }
        Button("Выбрать объект для трекинга") { trackingTarget = clip }.disabled(busy != nil)
        if clip.tracking != nil {
            control("Сила автокадрирования", clip.trackingStrength ?? 0.65, 0...1) { set(clip.id, \.trackingStrength, Optional($0)) }
        }
        if analysisTask != nil {
            Button("Отменить анализ", role: .cancel) { analysisTask?.cancel() }
        }
    }

    private func analyze(_ clip: Clip, region: CGRect?) {
        guard busy == nil else { return }
        let url = library.media.appendingPathComponent(clip.file)
        busy = region == nil ? "Анализ стабилизации" : "Трекинг объекта"
        analysisTask = Task {
            defer { analysisTask = nil; busy = nil }
            do {
                let samples: [MotionSample]
                if let region { samples = try await MotionAnalysis.track(clip, url: url, region: region) }
                else { samples = try await MotionAnalysis.stabilize(clip, url: url) }
                try Task.checkCancellation()
                guard clips.contains(where: { $0.id == clip.id && $0.file == clip.file }) else { return }
                let sampleKey: WritableKeyPath<Clip, [MotionSample]?> = region == nil ? \.stabilization : \.tracking
                let strengthKey: WritableKeyPath<Clip, Double?> = region == nil ? \.stabilizationStrength : \.trackingStrength
                edit { project in
                    if let index = project.primary.firstIndex(where: { $0.id == clip.id }) {
                        project.primary[index][keyPath: sampleKey] = samples
                        project.primary[index][keyPath: strengthKey] = 0.65
                    }
                    if let index = project.overlays.firstIndex(where: { $0.id == clip.id }) {
                        project.overlays[index][keyPath: sampleKey] = samples
                        project.overlays[index][keyPath: strengthKey] = 0.65
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var statusPanel: some View {
        if let busy { ProgressView(busy).font(.caption).padding(6) }
        if mediaTask != nil {
            Button("Отменить обработку", role: .cancel) { mediaTask?.cancel() }.font(.caption).padding(.bottom, 5)
        }
        if exported != nil && !showingExport {
            Button { showingExport = true } label: { Label("Готовое видео", systemImage: "checkmark.circle") }
                .font(.caption.weight(.semibold)).padding(6)
        }
    }

    private var exportSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if exporting || exported != nil {
                        exportProgress
                    } else {
                        Button { export() } label: {
                            Label("Запустить экспорт снова", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity, minHeight: 40)
                        }.buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(exporter.running)
                    }
                }.frame(maxWidth: 520).padding(22).frame(maxWidth: .infinity)
            }
            .background {
                LinearGradient(colors: [Color(red: 0.12, green: 0.17, blue: 0.15), surface, .black],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
            }
            .navigationTitle("Экспорт видео").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Закрыть") { showingExport = false }
                }
            }
            .alert("Экспорт", isPresented: Binding(get: { error != nil && showingExport }, set: { if !$0 { error = nil } })) {
                Button("OK") {}
            } message: { Text(error ?? "") }
            .fullScreenCover(isPresented: $comparingExport) {
                if let exported, let snapshot = exporter.sourceProject {
                    ComparisonPlayback(project: snapshot, directory: library.media, profile: exporter.profile,
                                       time: 0, renderedExport: exported)
                }
            }
        }
    }

    private var opticalFlowControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Оптический поток", isOn: Binding(
                get: { project.usesOpticalFlow },
                set: { enabled in edit { $0.opticalFlow = enabled } }
            ))
            Text("Достраивает промежуточные кадры при повышении FPS или замедлении видео.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var exportSettings: some View {
        let recommendedBitrate = profile.suggestedBitrate(for: project)
        let bitrate = project.exportBitrate ?? recommendedBitrate
        return NavigationStack {
            Form {
                Section("Обработка изображения") {
                    control("Резкость", project.exportSharpness ?? 0, 0...1) { value in
                        edit { $0.exportSharpness = value > 0 ? value : nil }
                    }
                }
                Section("Видео") {
                    Picker("Разрешение", selection: Binding(get: { profile.outputResolution }, set: { resolution in
                        if let choice = OutputProfile.allCases.first(where: {
                            $0.outputResolution == resolution && $0.convertsSDRToHDR == profile.convertsSDRToHDR
                        }) { profile = choice }
                    })) {
                        ForEach(["480p", "720p", "1080p", "2K", "4K"], id: \.self) { Text($0).tag($0) }
                    }
                    let size = profile.dimensions(canvas: project.canvasSize)
                    Text("\(Int(size.width)) × \(Int(size.height))").font(.caption).foregroundStyle(.secondary)
                    if profile.convertsSDRToHDR {
                        LabeledContent("Кодек и цвет", value: "HEVC Main10 · HDR HLG")
                    } else {
                        Picker("Кодек и цвет", selection: $profile) {
                            ForEach(OutputProfile.allCases.filter {
                                $0.outputResolution == profile.outputResolution && !$0.convertsSDRToHDR
                            }, id: \.self) {
                                Text($0.main10 ? ($0.hdr ? "HEVC Main10 · HDR" : "HEVC Main10 · SDR") : "H.264 · SDR").tag($0)
                            }
                        }
                    }
                    Toggle("Преобразовать SDR в HDR", isOn: Binding(
                        get: { profile.convertsSDRToHDR },
                        set: { enabled in
                            let choices = OutputProfile.allCases.filter { $0.outputResolution == profile.outputResolution }
                            if let choice = choices.first(where: { $0.convertsSDRToHDR == enabled && $0.main10 && ($0.hdr == enabled) })
                                ?? choices.first(where: { $0.convertsSDRToHDR == enabled }) {
                                profile = choice
                            }
                        }
                    ))
                    Picker("Частота кадров", selection: Binding(
                        get: { project.followsSourceFrameRate ? 0 : project.fps },
                        set: { fps in edit {
                            $0.preserveSourceFPS = fps == 0
                            if fps != 0 { $0.fps = fps }
                        } }
                    )) {
                        Text("Как в первом клипе").tag(0)
                        ForEach(outputFrameRates, id: \.self) { Text("\($0) кадр/с").tag($0) }
                    }
                    opticalFlowControl
                    Menu("Качество кодирования") {
                        Button("Компактное") { changeBitrate(recommendedBitrate * 0.65) }
                        Button("Сбалансированное") { edit { $0.exportBitrate = nil } }
                        Button("Высокое") { changeBitrate(recommendedBitrate * 1.5) }
                    }
                    control("Битрейт, Мбит/с", bitrate, 3...100) {
                        value in edit { $0.exportBitrate = value }
                    }
                    if project.exportBitrate != nil {
                        Button("Рекомендованный битрейт") { edit { $0.exportBitrate = nil } }
                    }
                    let estimated = project.duration * (bitrate + 0.192) / 8
                    Text("Примерный размер: \(estimated.formatted(.number.precision(.fractionLength(1)))) МБ")
                        .font(.footnote).foregroundStyle(.secondary)
                    if profile.convertsSDRToHDR {
                        Text("Усиливает светлые участки SDR и экспортирует видео в 10-битный HDR HLG.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if profile.hdr {
                        Text("Сохраняет HDR из источника. Для ИИ выберите 4K SDR.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                modelSettings
                Button("Экспортировать проект") {
                    export()
                    showingExportSettings = false
                }.disabled(exporter.running || project.primary.isEmpty || preparingApple)
                if let active, active.kind == .video, profile.ultra || profile == .qhd {
                    Button("Экспорт выбранного клипа в \(profile.outputResolution)") {
                        export(clip: active)
                        showingExportSettings = false
                    }.disabled(exporter.running || preparingApple)
                }
            }
            .navigationTitle("Качество экспорта").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { showingExportSettings = false } } }
        }
        .presentationDetents([.medium])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .task(id: project) { await updateModelSummary() }
        .onChange(of: profile) { _, _ in Task { await updateModelSummary() } }
        .sheet(isPresented: $comparingModels) {
            ComparisonPlayback(project: project, directory: library.media, profile: profile, time: time)
        }
        .onDisappear { if exporting { showingExport = true } }
    }

    private func changeBitrate(_ bitrate: Double) {
        edit { $0.exportBitrate = min(100, max(3, bitrate.rounded())) }
    }

    @ViewBuilder private var modelSettings: some View {
        Section("ИИ по умолчанию для проекта") {
            Picker("Модель проекта", selection: Binding(get: { project.requestedModel }, set: { model in
                edit {
                    $0.aiModel = model
                    if model != .off && ($0.projectAI ?? 0) <= 0 { $0.projectAI = 0.65 }
                }
            })) {
                ForEach(UpscaleModel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            let model = project.requestedModel
            Text([model.status, model.note].filter { !$0.isEmpty }.joined(separator: "\n"))
                .font(.footnote).foregroundStyle(.secondary)
            if model != .off || clips.contains(where: project.appliesAI) {
                if !profile.allowsAI {
                    Text("Ручная модель требует 2K или 4K SDR. Для обычного экспорта без ИИ выключите выбранную модель.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(profile.hdr ? "Перейти на 4K SDR с ИИ" : "Перейти на 4K с ИИ") { profile = .main10SDR }
                }
                Toggle("Только выбранные клипы", isOn: Binding(get: { project.aiSelectedOnly == true },
                                                              set: { value in edit { $0.aiSelectedOnly = value } }))
                ForEach(clips.filter { $0.kind == .video }) { clip in
                    if project.aiSelectedOnly == true && clip.aiModelOverride == nil {
                        Toggle(clip.name, isOn: Binding(get: { project.aiSelectedClips?.contains(clip.id) == true }, set: { value in
                            edit {
                                var chosen = Set($0.aiSelectedClips ?? [])
                                if value { chosen.insert(clip.id) } else { chosen.remove(clip.id) }
                                $0.aiSelectedClips = chosen.sorted { $0.uuidString < $1.uuidString }
                            }
                        }))
                    }
                    if project.appliesAI(to: clip) {
                        let summary = modelSummary[clip.id] ?? "Проверка исходника…"
                        Text("\(clip.name) · \(summary)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle("В режиме «Авто» оставлять несовместимые клипы без ИИ", isOn: Binding(get: { project.aiSkipIncompatible == true },
                    set: { value in edit { $0.aiSkipIncompatible = value } }))
                Toggle("Ускоренная ИИ-обработка", isOn: Binding(get: { project.aiFastProcessing == true },
                    set: { value in edit { $0.aiFastProcessing = value } }))
                Text("Локальная модель анализирует уменьшенный кадр и добавляет улучшенные детали к исходнику. Для обработки модели в полном разрешении выключите ускорение.")
                    .font(.footnote).foregroundStyle(.secondary)
                if clips.contains(where: { project.requestedModel(for: $0) == .apple }), #available(iOS 26.0, *) {
                    if preparingApple {
                        ProgressView("Подготовка модели Apple", value: appleProgress)
                    } else if modelSummary.values.contains(where: { $0.hasPrefix("Нужно загрузить") }) {
                        Button("Загрузить системную модель") { Task { await prepareAppleModel() } }
                    }
                }
                control("Сила ИИ", project.projectAI ?? 0.65, 0...1) { value in edit { $0.projectAI = value } }
                Button("До / После в движении") { comparingModels = true }
                    .disabled(project.primary.isEmpty || !profile.allowsAI)
            }
        }
    }

    private func updateModelSummary() async {
        let snapshot = project
        let mode = profile
        var result: [UUID: String] = [:]
        for clip in clips where snapshot.appliesAI(to: clip) {
            let asset = AVURLAsset(url: library.media.appendingPathComponent(clip.file))
            do {
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    result[clip.id] = "Нет видеодорожки"
                    continue
                }
                let size = try await RenderPlan.sourceSize(track, rotation: clip.rotation)
                let url = library.media.appendingPathComponent(clip.file)
                let quality = await RenderPlan.sourceQuality(snapshot, clip: clip, profile: mode, url: url, size: size)
                guard !Task.isCancelled else { return }
                let decision = RenderPlan.upscaleDecision(snapshot, clip: clip, profile: mode, size: size, quality: quality)
                let reason = quality.map { " · \($0.description)" } ?? ""
                result[clip.id] = decision.model.map { "\($0.rawValue) · \(Int(size.width))×\(Int(size.height))" + reason }
                    ?? decision.error ?? decision.note
            } catch { result[clip.id] = "Не удалось проверить исходник" }
        }
        if !Task.isCancelled && snapshot == project && mode == profile { modelSummary = result }
    }

    @available(iOS 26.0, *)
    private func prepareAppleModel(only clipID: UUID? = nil) async {
        #if !targetEnvironment(simulator)
        guard !preparingApple else { return }
        preparingApple = true
        appleProgress = 0
        defer { preparingApple = false }
        do {
            let candidates = clips.filter { project.requestedModel(for: $0) == .apple && (clipID == nil || $0.id == clipID) }
            for (index, clip) in candidates.enumerated() {
                let asset = AVURLAsset(url: library.media.appendingPathComponent(clip.file))
                guard let track = try await asset.loadTracks(withMediaType: .video).first else { continue }
                let size = try await RenderPlan.sourceSize(track, rotation: clip.rotation)
                guard let setup = AppleVideoUpscale.configuration(width: Int(size.width), height: Int(size.height)),
                      setup.configurationModelStatus == .downloadRequired else { continue }
                let polling = Task {
                    while !Task.isCancelled {
                        appleProgress = (Double(index) + Double(setup.configurationModelPercentageAvailable)) / Double(candidates.count)
                        try? await Task.sleep(nanoseconds: 300_000_000)
                    }
                }
                defer { polling.cancel() }
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    setup.downloadConfigurationModel { error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume() }
                    }
                }
            }
            appleProgress = 1
        } catch { self.error = error.localizedDescription }
        await updateModelSummary()
        #endif
    }

    private var exportProgress: some View {
        let fraction = exported == nil ? exporter.progress : 1
        return VStack(spacing: 20) {
            ZStack {
                Circle().fill(accent.opacity(0.06))
                Circle().strokeBorder(.white.opacity(0.12), lineWidth: 7)
                Circle().trim(from: 0, to: fraction)
                    .stroke(AngularGradient(colors: [accent.opacity(0.55), accent], center: .center),
                            style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(4)
                    .animation(.easeOut(duration: 0.22), value: fraction)
                if exported != nil {
                    Image(systemName: "checkmark").font(.system(size: 42, weight: .semibold)).foregroundStyle(accent)
                } else {
                    VStack(spacing: 9) {
                        if !exporter.wroteFrame || exporter.cancelling { ProgressView().tint(accent) }
                        Text(fraction.formatted(.percent.precision(.fractionLength(fraction < 0.01 ? 1 : 0))))
                            .font(.system(size: 35, weight: .semibold, design: .rounded).monospacedDigit())
                            .contentTransition(.numericText())
                    }
                }
            }.frame(width: 162, height: 162).padding(.top, 26)
            Text(exportStatus).font(.title2.bold()).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 12) {
                Label(project.name, systemImage: "film").font(.headline).lineLimit(1)
                HStack {
                    Text(exporter.profile.rawValue)
                    Spacer()
                    if exporting {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(stamp(max(0, context.date.timeIntervalSince(exporter.startedAt))))
                                .monospacedDigit()
                        }
                    }
                }.font(.caption).foregroundStyle(.secondary)
                if let snapshot = exporter.sourceProject {
                    let fps = 1 / RenderPlan.frameDuration(snapshot).seconds
                    Text("\(fps.formatted(.number.precision(.fractionLength(0...2)))) кадр/с")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.padding(16).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 18))
            if let exported {
                Button("До / После · готовый файл") { comparingExport = true }
                    .buttonStyle(.bordered)
                Button(exporter.saved ? "Сохранено в «Фото»" : "Сохранить в «Фото»") {
                    Task { await run("Сохранение") { try await Exporter.saveToPhotos(exported); exporter.saved = true } }
                }.buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(exporter.saved || busy != nil)
                HStack(spacing: 20) {
                    ShareLink(item: exported) {
                        Label("Поделиться MP4", systemImage: "square.and.arrow.up")
                    }
                    Button("Готово") { showingExport = false }
                }
            } else {
                Button(exporter.cancelling ? "Отменяем…" : "Отменить экспорт", role: .cancel) { exporter.cancel() }
                    .buttonStyle(.bordered).disabled(exporter.cancelling)
            }
        }.frame(maxWidth: .infinity)
    }

    private var exportStatus: String {
        if exported != nil { return "Видео готово" }
        if exporter.cancelling { return "Отменяем экспорт" }
        if exporter.waitingForForeground { return "Экспорт продолжится после возврата в приложение" }
        if !exporter.rendering { return "Подготовка видео" }
        if !exporter.wroteFrame { return "Обработка первого кадра" }
        return "Экспортируем видео"
    }

    private var preview: some View {
        let visible = speedStudio == nil ? project : previewRequest.project
        return ZStack(alignment: .top) {
            if project.primary.isEmpty {
                ContentUnavailableView("Добавьте видео или фото", systemImage: "film",
                                       description: Text("Выберите материалы в нижней панели."))
            } else if time >= visible.duration && visible.timelineDuration > visible.duration {
                Color.black.accessibilityLabel("В этой части таймлайна есть только звук")
            } else {
                previewCanvas
                if holdingOriginalFrame, let originalFrame {
                    Image(uiImage: originalFrame).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                        .accessibilityLabel("Исходный кадр")
                } else if compare {
                    HStack { Text("До"); Spacer(); Text("После") }
                        .font(.caption.bold()).padding(10).background(.black.opacity(0.45))
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                editorScrubArea
            }
            .accessibilityAction(named: "Снять выделение") { clearSelection() }
    }

    private var canShowOriginalFrame: Bool {
        !project.primary.isEmpty && (time < project.duration || project.timelineDuration <= project.duration)
    }

    private func loadOriginalFrame(at time: Double) async throws -> UIImage {
        let position = max(0, min(time, project.duration - project.frameStep))
        guard let clip = project.primary.last(where: { (project.offset(of: $0.id) ?? 0) <= position }) else {
            throw EditError.message("В этой точке таймлайна нет видео или фото.")
        }
        let url = library.media.appendingPathComponent(clip.file)
        if clip.kind == .image {
            guard let photo = UIImage(contentsOfFile: url.path) else {
                throw EditError.message("Не удалось открыть исходное фото.")
            }
            return photo
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let start = project.offset(of: clip.id) ?? 0
        let seconds = clip.sourceTime(at: position - start)
        return UIImage(cgImage: try await generator.image(at: timelineTime(seconds)).image)
    }

    private var previewDivider: some View {
        Capsule().fill(.white.opacity(0.35)).frame(width: 42, height: 4)
            .frame(maxWidth: .infinity, minHeight: 14)
            .background { selectionDismissArea }
            .contentShape(Rectangle())
            .gesture(DragGesture().updating($timelineResize) { value, state, _ in
                state = value.translation.height
            }.onEnded { value in
                previewHeightAdjustment = min(120, max(-240, previewHeightAdjustment + value.translation.height))
            })
            .accessibilityLabel("Высота предпросмотра")
            .accessibilityAdjustableAction { direction in
                if direction == .increment { previewHeightAdjustment = min(120, previewHeightAdjustment + 22) }
                if direction == .decrement { previewHeightAdjustment = max(-240, previewHeightAdjustment - 22) }
            }
    }

    private var previewCanvas: some View {
        GeometryReader { proxy in
            let output = project.canvasSize
            let zoom = min(proxy.size.width / output.width, proxy.size.height / output.height)
            let width = output.width * zoom
            let height = output.height * zoom
            let actualWidth = width
            let clip = positionedClip
            let position = clip.map { $0.motion(at: cursorSourceTime($0)) } ?? MotionKey(sourceTime: 0, x: 0, y: 0, zoom: 1, opacity: 1)
            let target = clipCanvasGesture.map {
                clipPosition(for: $0, base: position, width: actualWidth, height: height)
            }
            let pickedClip = clip != nil && selected == clip?.id
            let projection = clipCanvasGesture.flatMap { change in
                target.map { point in
                    ClipPreviewProjection(base: position, point: point,
                                          zoomRatio: clipZoom(position.zoom * change.magnification, snapping: change.magnification != 1) / position.zoom,
                                          degrees: change.degrees)
                }
            } ?? heldClipProjection
            let fitsFrame = (clipCanvasGesture?.magnification ?? 1) != 1 && clipAlignment?.contains(.frame) == true
            ZStack {
                ZStack {
                    Color.black
                    previewPlayers(projection: projection, width: width, canvasWidth: actualWidth, height: height)
                }.frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    .contentShape(Rectangle())
                    .gesture(clipTransformGesture(clip, base: position, width: actualWidth, height: height))
                    .highPriorityGesture(editorScrubGesture, including: pickedClip ? .subviews : .all)
                    .highPriorityGesture(heldEditorScrubGesture, including: pickedClip ? .all : .subviews)
                    .simultaneousGesture(TapGesture().onEnded { clearSelection() })
                let canvas = CGRect(x: (width - actualWidth) / 2, y: 0, width: actualWidth, height: height)
                let titleTime = min(time, max(0, project.duration - 1 / Double(max(1, project.fps))))
                let front = project.primary.last { item in
                    let start = project.offset(of: item.id) ?? 0
                    return titleTime >= start && titleTime < start + item.length
                }
                let titleProject = sourceSlipProject ?? project
                ForEach(titleProject.captions) { line in
                    if (line.placement != nil || line.clipID == front?.id || project.audio.contains(where: { $0.id == line.clipID })),
                       let cue = titleProject.titleCue(line), titleTime >= cue.range.lowerBound, titleTime < cue.range.upperBound {
                        previewTitle(line, canvas: canvas, elapsed: titleTime - cue.range.lowerBound,
                                     duration: cue.range.upperBound - cue.range.lowerBound, word: cue.word(at: titleTime))
                    }
                }
                if let target {
                    centerGuides(canvas: canvas, x: target.x + 0.5, y: 0.5 - target.y)
                }
            }
                .frame(width: width, height: height)
                .clipped()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .overlay {
                    RoundedRectangle(cornerRadius: 11).strokeBorder(pickedClip || fitsFrame ? accent : .clear,
                                             lineWidth: fitsFrame ? 3 : pickedClip ? 2 : 1)
                        .frame(width: min(width, proxy.size.width), height: min(height, proxy.size.height))
                        .allowsHitTesting(false)
                }
        }
    }

    private func previewPlayers(projection: ClipPreviewProjection?, width: CGFloat,
                                canvasWidth: CGFloat, height: CGFloat) -> some View {
        let players = [player] + [preparedPreview?.player].compactMap { $0 }
        let baseX = CGFloat(projection?.base.x ?? 0)
        let baseY = CGFloat(projection?.base.y ?? 0)
        let pivot = UnitPoint(x: 0.5 + baseX * canvasWidth / max(1, width), y: 0.5 - baseY)
        return ForEach(players, id: \.self) { source in
            let current = source === player
            PlayerSurface(player: source, ready: { activatePreview(source) })
                .scaleEffect(current ? (projection?.zoomRatio ?? 1) : 1, anchor: pivot)
                .rotationEffect(.degrees(current ? (projection?.degrees ?? 0) : 0), anchor: pivot)
                .offset(x: current ? ((projection?.point.x ?? baseX) - baseX) * canvasWidth : 0,
                        y: current ? (baseY - (projection?.point.y ?? baseY)) * height : 0)
                .opacity(current ? 1 : 0.001)
                .allowsHitTesting(false)
        }
    }

    private func centerGuides(canvas: CGRect, x: CGFloat, y: CGFloat) -> some View {
        let centeredX = abs(x - 0.5) * canvas.width < 1
        let centeredY = abs(y - 0.5) * canvas.height < 1
        return ZStack {
            Rectangle().fill(centeredX ? accent : .white.opacity(0.65))
                .frame(width: centeredX ? 2 : 1, height: canvas.height)
            Rectangle().fill(centeredY ? accent : .white.opacity(0.65))
                .frame(width: canvas.width, height: centeredY ? 2 : 1)
        }
        .position(x: canvas.midX, y: canvas.midY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func previewTitle(_ line: Caption, canvas: CGRect, elapsed: Double, duration: Double, word: CaptionWord?) -> some View {
        let motion = line.appearance(elapsed: elapsed, duration: duration)
        let bitmap = TitleArtwork.image(line, canvas: project.canvasSize, word: word)
        let artwork = TitleArtwork.animated(bitmap, motion: motion)
        let ratio = canvas.width / project.canvasSize.width
        let size = CGSize(width: artwork.size.width * ratio, height: artwork.size.height * ratio)
        let base = TitleArtwork.frame(line, artwork: size, canvas: canvas.size)
        let change = draggedTitle == line.id ? titleGesture : nil
        let position = change.map { titlePosition(base, translation: $0.translation, canvas: canvas.size) }
        let scale = titleScale((line.canvasScale ?? 1) * (change?.magnification ?? 1))
        let rotation = (line.canvasRotation ?? 0) + (change?.degrees ?? 0)
        let rect = TitleArtwork.frame(line, artwork: size, canvas: canvas.size, position: position)
        let selected = selectedCaption == line.id
        let motionOffset = motion.offset * canvas.height
        let image = Image(uiImage: artwork)
            .resizable()
            .frame(width: rect.width * scale, height: rect.height * scale)
            .mask(alignment: .leading) { Rectangle().frame(width: rect.width * scale * motion.reveal) }
            .opacity(motion.opacity * (line.titleOpacity ?? 1))
            .scaleEffect(motion.scale)
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 4).strokeBorder(accent, lineWidth: 1) }
            }
            .padding(8)
            .contentShape(Rectangle())
            .rotationEffect(.degrees(rotation + motion.degrees))
            .onTapGesture {
                if selected { titleStudio = TitleStudioRequest(caption: line, tab: .style) }
                else { selectPreviewTitle(line) }
            }
            .gesture(titleTransformGesture(line, base: base, canvas: canvas.size))
            .accessibilityLabel(line.text)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: "Редактировать текст") { titleStudio = TitleStudioRequest(caption: line, tab: .style) }
            .position(x: canvas.minX + rect.midX + motion.x * canvas.width,
                      y: canvas.minY + rect.midY - motionOffset)
        return ZStack {
            image
            if change != nil {
                centerGuides(canvas: canvas, x: rect.midX / max(1, canvas.width),
                             y: (rect.midY - motionOffset) / max(1, canvas.height))
            }
        }
    }

    private func titleScale(_ value: Double) -> Double { min(4, max(0.25, value)) }

    private func titleTransformGesture(_ line: Caption, base: CGRect, canvas: CGSize) -> some Gesture {
        CanvasGestureChange.recognize(distance: 4)
            .updating($draggedTitle) { _, state, _ in state = line.id }
            .updating($titleGesture) { value, state, _ in state = CanvasGestureChange(value) }
            .onChanged { _ in
                if player.rate != 0 { player.pause() }
                if selectedCaption != line.id { selectPreviewTitle(line) }
            }
            .onEnded { value in
                let change = CanvasGestureChange(value)
                edit { draft in
                    guard let index = draft.captions.firstIndex(where: { $0.id == line.id }) else { return }
                    if change.translation != .zero {
                        draft.captions[index].canvasPosition = titlePosition(base, translation: change.translation, canvas: canvas)
                    }
                    if change.magnification != 1 {
                        draft.captions[index].canvasScale = titleScale((line.canvasScale ?? 1) * change.magnification)
                    }
                    if change.degrees != 0 {
                        draft.captions[index].canvasRotation = ((line.canvasRotation ?? 0) + change.degrees)
                            .truncatingRemainder(dividingBy: 360)
                    }
                }
            }
    }

    private func titlePosition(_ base: CGRect, translation: CGSize, canvas: CGSize) -> TitleCanvasPosition {
        let x = snapToCenter(base.midX + translation.width, center: canvas.width / 2)
        let y = snapToCenter(base.midY + translation.height, center: canvas.height / 2)
        let clampedX = min(canvas.width - base.width / 2, max(base.width / 2, x))
        let clampedY = min(canvas.height - base.height / 2, max(base.height / 2, y))
        return TitleCanvasPosition(x: clampedX / max(1, canvas.width), y: clampedY / max(1, canvas.height))
    }

    private func selectPreviewTitle(_ line: Caption) {
        player.pause()
        selectedCaption = line.id
        selected = nil
        selectedMarker = nil
        tool = .text
    }

    private var positionedClip: Clip? {
        if let active, active.kind != .audio {
            let start = project.offset(of: active.id) ?? active.position
            if time >= start && time < start + active.length { return active }
        }
        return project.primary.last { clip in
            let start = project.offset(of: clip.id) ?? 0
            return time >= start && time < start + clip.length
        } ?? project.primary.last
    }

    private func clipZoom(_ value: Double, snapping: Bool) -> Double {
        if snapping && abs(value - 1) < 0.035 { return 1 }
        return min(3, max(0.4, value))
    }

    private func alignmentFeedback(_ change: CanvasGestureChange, base: MotionKey, width: CGFloat, height: CGFloat) {
        let point = clipPosition(for: change, base: base, width: width, height: height)
        let zoom = clipZoom(base.zoom * change.magnification, snapping: change.magnification != 1)
        var targets: CanvasAlignment = []
        if point.x == 0 { targets.insert(.horizontal) }
        if point.y == 0 { targets.insert(.vertical) }
        if zoom == 1 { targets.insert(.frame) }
        var initial: CanvasAlignment = []
        if base.x == 0 { initial.insert(.horizontal) }
        if base.y == 0 { initial.insert(.vertical) }
        if base.zoom == 1 { initial.insert(.frame) }
        if !targets.subtracting(clipAlignment ?? initial).isEmpty {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        clipAlignment = targets
    }

    private func clipTransformGesture(_ clip: Clip?, base: MotionKey, width: CGFloat, height: CGFloat) -> some Gesture {
        CanvasGestureChange.recognize(distance: 5)
        .updating($clipCanvasGesture) { value, state, _ in
            if clip != nil && heldClipProjection == nil { state = CanvasGestureChange(value, previous: clipGestureValues, resistedRotation: true) }
        }
        .onChanged { value in
            guard let clip, heldClipProjection == nil else { return }
            let change = CanvasGestureChange(value, previous: clipGestureValues, resistedRotation: true)
            clipGestureValues = change
            alignmentFeedback(change, base: base, width: width, height: height)
            if player.rate != 0 { player.pause() }
            if selected != clip.id { selectCanvasClip(clip) }
        }
        .onEnded { value in
            guard let clip, heldClipProjection == nil else { return }
            let change = CanvasGestureChange(value, previous: clipGestureValues, resistedRotation: true)
            clipGestureValues = nil
            clipAlignment = nil
            let point = clipPosition(for: change, base: base, width: width, height: height)
            let zoom = clipZoom(base.zoom * change.magnification, snapping: change.magnification != 1)
            let before = project
            updateCanvasTransform(clip, point: point, zoom: zoom, rotation: change.degrees)
            if before != project {
                heldClipProjection = ClipPreviewProjection(base: base, point: point, zoomRatio: zoom / base.zoom,
                                                          degrees: change.degrees)
            }
        }
    }

    private func clearSelection() {
        guard selected != nil || selectedCaption != nil || selectedMarker != nil || !selectedClips.isEmpty else { return }
        selected = nil
        selectedCaption = nil
        selectedMarker = nil
        selectedClips.removeAll()
        tool = nil
    }

    private var selectionDismissArea: some View {
        Color.clear.contentShape(Rectangle()).onTapGesture(perform: clearSelection)
            .accessibilityHidden(true)
    }

    private var editorScrubArea: some View {
        selectionDismissArea.simultaneousGesture(editorScrubGesture)
    }

    private var editorScrubGesture: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { scrubTimeline($0.translation) }
            .onEnded { _ in editorScrubStart = nil }
    }

    private var heldEditorScrubGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.25, maximumDistance: 8)
            .sequenced(before: DragGesture(minimumDistance: 10, coordinateSpace: .global))
            .onChanged { phase in
                if case .second(true, let drag?) = phase { scrubTimeline(drag.translation) }
            }
            .onEnded { _ in editorScrubStart = nil }
    }

    private func scrubTimeline(_ translation: CGSize) {
        guard project.timelineDuration > 0 else { return }
        if editorScrubStart == nil {
            guard abs(translation.width) > abs(translation.height) else { return }
            editorScrubStart = time
            player.pause()
        }
        if let editorScrubStart { seek(editorScrubStart - Double(translation.width) / scale) }
    }

    private func selectCanvasClip(_ clip: Clip) {
        let changedClip = selected != clip.id
        selected = clip.id
        selectedCaption = nil
        selectedMarker = nil
        if tool == nil || tool == .text || (tool == .audio && changedClip) || clip.kind == .audio {
            tool = clip.kind == .audio ? .audio : .edit
        }
    }

    private func snapToCenter(_ value: CGFloat, center: CGFloat) -> CGFloat {
        abs(value - center) < 7 ? center : value
    }

    private func clipPosition(for change: CanvasGestureChange, base: MotionKey, width: CGFloat, height: CGFloat) -> CGPoint {
        guard change.translation != .zero else { return CGPoint(x: base.x, y: base.y) }
        let x = snapToCenter(base.x * width + change.translation.width, center: 0) / max(1, width)
        let y = snapToCenter(base.y * height - change.translation.height, center: 0) / max(1, height)
        return CGPoint(x: min(1, max(-1, x)), y: min(1, max(-1, y)))
    }

    private func updateCanvasTransform(_ clip: Clip, point: CGPoint, zoom: Double, rotation: Double) {
        let sourceTime = cursorSourceTime(clip)
        edit { draft in
            draft.updateVisualClip(clip.id) { target in
                var key = target.motion(at: sourceTime)
                key.x = point.x
                key.y = point.y
                key.zoom = zoom
                if rotation != 0 {
                    key.rotation = ((key.rotation ?? target.freeRotation ?? 0) - rotation).remainder(dividingBy: 360)
                }
                if target.motion?.isEmpty == false {
                    target.setMotionKey(key, at: sourceTime)
                } else {
                    target.x = key.x
                    target.y = key.y
                    target.zoom = key.zoom
                    target.freeRotation = key.rotation
                }
            }
        }
    }

    private var transport: some View {
        let duration = speedStudio == nil ? project.timelineDuration : previewRequest.project.timelineDuration
        return GeometryReader { geometry in
            let side = min(31.0, max(20.0, (geometry.size.width - 48) / 10))
            ZStack {
                HStack(spacing: 3) {
                    Text(stamp(time)).foregroundStyle(editorInk)
                    Text("/ " + stamp(duration)).foregroundStyle(editorSecondary)
                }.font(.system(size: 10, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.63)
                    .frame(width: max(45, geometry.size.width / 2 - 25 - side), alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 1) {
                    transportIcon("backward.end", label: "Кадр назад", width: side) { stepFrame(-1) }
                    playbackButton(duration: duration)
                    transportIcon("forward.end", label: "Кадр вперёд", width: side) { stepFrame(1) }
                }
                HStack(spacing: 0) {
                    curveButton.frame(width: side, height: 44)
                    keyframeButton.frame(width: side, height: 44)
                    transportIcon("arrow.uturn.backward", label: "Отменить", width: side, action: undoEdit)
                        .disabled(history.undo.isEmpty)
                    transportIcon("arrow.uturn.forward", label: "Повторить", width: side, action: redoEdit)
                        .disabled(history.redo.isEmpty)
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.frame(height: 48)
    }

    private func transportIcon(_ icon: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .frame(width: width, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(editorSecondary).accessibilityLabel(label)
    }

    @ViewBuilder private var curveButton: some View {
        if let clip = selectedVisualClip, keyUnderCursor(clip) == nil,
           !motionCurvePairs(clip).isEmpty, motionStudio == nil {
            Button {
                let pairs = motionCurvePairs(clip)
                guard let pair = pairs.first,
                      let left = clip.motion?.first(where: { $0.id == pair.0 }),
                      let right = clip.motion?.first(where: { $0.id == pair.1 }) else { return }
                let property: MotionProperty
                if left.x != right.x || left.y != right.y { property = .position }
                else if left.zoom != right.zoom { property = .scale }
                else if (left.rotation ?? clip.freeRotation ?? 0) != (right.rotation ?? clip.freeRotation ?? 0) { property = .rotation }
                else if left.opacity != right.opacity { property = .opacity }
                else { property = .position }
                motionStudio = MotionStudioDraft(clipID: clip.id, pairs: pairs, property: property)
                curveAutoplay = true
                playCurveInterval(restart: true)
            } label: {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Кривая между ключевыми кадрами")
        }
    }

    private func playbackButton(duration: Double) -> some View {
            Button {
                if let draft = materialDraft, case .cut = draft.target {
                    cutAutoplay.toggle()
                    if cutAutoplay { playCurveInterval(restart: true) }
                    else { player.pause() }
                } else if speedStudio != nil || motionStudio != nil {
                    if curveAutoplay {
                        curveAutoplay = false
                        player.pause()
                    } else {
                        curveAutoplay = true
                        playCurveInterval(restart: true)
                    }
                } else if player.rate != 0 { player.pause() }
                else {
                    if time >= duration - 0.02 { seek(0) }
                    do { try EditorAudioPlayback.play(player) }
                    catch { self.error = "Не удалось включить воспроизведение: \(error.localizedDescription)" }
                }
            } label: {
                let playing = speedStudio != nil || motionStudio != nil ? curveAutoplay : player.rate != 0
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .frame(width: 42, height: 42).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(editorGraphite)
            .frame(width: 42, height: 42)
            .background(editorInk, in: RoundedRectangle(cornerRadius: 13))
            .accessibilityLabel("Воспроизведение")
    }

    private var selectedVisualClip: Clip? {
        guard !multiSelecting, let active, active.kind != .audio else { return nil }
        let track: RippleTrack = project.primary.contains(where: { $0.id == active.id }) ? .video : .overlay
        guard !project.isLocked(track) else { return nil }
        return active
    }

    private func canSetMotionKey(_ clip: Clip) -> Bool {
        let start = project.offset(of: clip.id) ?? clip.position
        let cursor = timelineTime(time)
        return cursor >= timelineTime(start) && cursor <= timelineTime(min(project.timelineDuration, start + clip.length))
    }

    private func keyProjectTime(_ key: MotionKey, in clip: Clip) -> CMTime {
        timelineTime((project.offset(of: clip.id) ?? clip.position) + clip.elapsed(at: key.sourceTime))
    }

    private func visibleMotionKeys(_ clip: Clip) -> [MotionKey] {
        (clip.motion ?? []).filter {
            $0.sourceTime >= clip.sourceStart && $0.sourceTime <= clip.sourceEnd &&
                keyProjectTime($0, in: clip) <= timelineTime(project.timelineDuration)
        }
    }

    private func keyUnderCursor(_ clip: Clip) -> MotionKey? {
        guard selectedVisualClip?.id == clip.id, timelineTrim?.id != clip.id else { return nil }
        let cursorX = visibleTimelineCursorX.map { Double($0) } ?? time * scale
        func distance(_ key: MotionKey) -> Double {
            abs(keyProjectTime(key, in: clip).seconds * scale - cursorX)
        }
        let nearest = visibleMotionKeys(clip).min { first, second in
            let a = distance(first)
            let b = distance(second)
            return abs(a - b) < 0.0001 ? first.id == previousKeyContact && second.id != previousKeyContact : a < b
        }
        let contactWidth = Double(keyframeMarkerWidth + playheadWidth) / 2
        guard let nearest, distance(nearest) <= contactWidth else { return nil }
        return nearest
    }

    private func motionCurvePairs(_ clip: Clip) -> [(UUID, UUID)] {
        guard canSetMotionKey(clip), let allKeys = clip.motion else { return [] }
        let keys = allKeys.filter { $0.sourceTime >= clip.sourceStart && $0.sourceTime <= clip.sourceEnd }
        guard keys.count > 1 else { return [] }
        let cursor = cursorSourceTime(clip)
        guard keyUnderCursor(clip) == nil,
              let right = keys.firstIndex(where: { $0.sourceTime > cursor }), right > 0 else { return [] }
        return [(keys[right - 1].id, keys[right].id)]
    }

    private var keyframeButton: some View {
        let clip = selectedVisualClip
        let onKey = clip.flatMap(keyUnderCursor) != nil
        let enabled = onKey || (clip.map(canSetMotionKey) ?? false)
        return Button {
            if let clip { toggleMotionKey(clip) }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: onKey ? "minus" : "plus").font(.system(size: 7, weight: .bold))
                Image(systemName: "diamond").font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(onKey ? activeKeyColor : editorInk)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .accessibilityLabel(onKey ? "Удалить ключевой кадр" : "Добавить ключевой кадр")
    }

    private func addTimelineMarker() {
        let marker = Marker(time: time)
        edit { $0.markers.append(marker) }
        selectedMarker = marker.id
        selectedCaption = nil
        selected = nil
        tool = .edit
    }

    private var timelineWithTrackHeaders: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 37)
                if !project.primary.isEmpty {
                    trackHeader("film", height: 82, label: "Видео")
                }
                if !project.overlays.isEmpty { trackHeader("square.on.square", height: 82, label: "Наложения") }
                if !project.primary.isEmpty, !(project.timelineEffects ?? []).isEmpty {
                    trackHeader("sparkles", height: 28, label: "Эффекты")
                }
                trackHeader("music.note", height: 60, label: "Звук")
                if project.titleLanes.isEmpty {
                    trackHeader("textformat", height: 53, label: "Текст")
                } else {
                    ForEach(project.titleLanes.indices, id: \.self) { _ in
                        trackHeader("textformat", height: 53, label: "Текст")
                    }
                }
            }.frame(width: 42)
                .overlay(alignment: .trailing) { Rectangle().fill(editorDivider).frame(width: 1) }
            timeline
        }
    }

    private func trackHeader(_ icon: String, height: CGFloat, label: String) -> some View {
        Image(systemName: icon).font(.system(size: 16, weight: .medium))
            .foregroundStyle(editorSecondary)
            .frame(width: 42, height: height)
            .overlay(alignment: .bottom) { Rectangle().fill(editorDivider).frame(height: 1) }
            .accessibilityLabel(label)
    }

    private var timeline: some View {
        Group {
            if #available(iOS 18.0, *) {
                CenteredTimeline(time: time, duration: project.timelineDuration, scale: scale,
                                 trimming: timelineTrim != nil || timelineMove != nil, cursorX: $visibleTimelineCursorX) { position, finished in
                    player.pause()
                    seek(position, snap: finished)
                } content: {
                    timelineTracks(centered: true)
                }
            } else {
                ScrollView(.horizontal) { timelineTracks(centered: false).padding(.horizontal, 12) }
                    .scrollDisabled(timelineTrim != nil || timelineMove != nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .simultaneousGesture(MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
            .onEnded { pointsPerSecond = min(280, max(14, pointsPerSecond * $0.magnification)) })
    }

    private func timelineTracks(centered: Bool) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                timeRuler
                if !project.primary.isEmpty {
                    clipLane(project.primary, track: .video, color: .indigo)
                }
                if !project.overlays.isEmpty {
                    clipLane(project.overlays, track: .overlay, color: .purple).id(Lane.overlay.rawValue)
                }
                if !project.primary.isEmpty, !(project.timelineEffects ?? []).isEmpty { effectsLane }
                if !project.audio.isEmpty { clipLane(project.audio, track: .audio, color: Color(red: 0.22, green: 0.39, blue: 0.35)).id(Lane.audio.rawValue) }
                else {
                    quickLane("Добавить аудио", icon: "plus", height: 60) {
                        openFiles(.audio)
                    }
                }
                let lanes = project.titleLanes
                if !lanes.isEmpty {
                    ForEach(lanes.indices, id: \.self) { index in titleLane(lanes[index]) }
                } else {
                    quickLane("Добавить текст", icon: "plus", height: 53) {
                        let clip = project.primary.last(where: { (project.offset(of: $0.id) ?? 0) <= time })
                        if let clip { addTitle(to: clip) }
                    }
                }
                ZStack(alignment: .leading) {
                    Color.clear
                    ForEach(project.markers) { marker in
                        Button {
                            selectedMarker = marker.id; selectedCaption = nil; selected = nil; tool = .edit; seek(marker.time)
                        } label: {
                            Image(systemName: marker.detected ? "waveform" : "flag.fill").font(.caption2)
                                .foregroundStyle(marker.detected ? accent : .orange)
                        }.buttonStyle(.plain).offset(x: marker.time * scale)
                            .accessibilityLabel(marker.name ?? (marker.detected ? "Метка ритма" : "Метка монтажа"))
                    }
                }.frame(height: 16)
            }
            .frame(width: max(110, project.timelineDuration * scale + 14))
            .overlay(alignment: .leading) {
                if !centered {
                    Rectangle().fill(editorInk).frame(width: playheadWidth).offset(x: time * scale - playheadWidth / 2).allowsHitTesting(false)
                }
            }
    }

    private var cutLane: some View {
        ZStack(alignment: .leading) {
            Color.clear.allowsHitTesting(false)
            ForEach(project.primary.indices.dropLast(), id: \.self) { index in
                let clip = project.primary[index]
                let overlap = project.crossfade(after: index)
                let position = (project.offset(of: clip.id) ?? 0) + clip.length - overlap / 2
                Button { openTransition(index) } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6).fill(overlap > 0 ? accent : editorInk)
                            .frame(width: 24, height: 23)
                            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(timelineSurface) }
                        if overlap > 0 {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
                        } else {
                            Rectangle().fill(.black).frame(width: 1, height: 11)
                        }
                    }.frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: position * scale - 22)
                .accessibilityLabel("Переход между клипами \(index + 1) и \(index + 2)")
            }
        }.frame(height: 44)
    }

    private var effectsLane: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.07)).allowsHitTesting(false)
            ForEach(project.timelineEffects ?? []) { effect in
                let range = effect.start...effect.end
                Button { openTimelineEffect(effect) } label: {
                    Text(effect.material.title).font(.caption2.weight(.semibold)).lineLimit(1)
                        .padding(.horizontal, 6)
                        .frame(width: segmentWidth(range, selected: false), height: 28, alignment: .leading)
                        .background(.purple.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).offset(x: effect.start * scale)
            }
        }.frame(height: 28).accessibilityLabel("Дорожка эффектов")
    }

    private struct TimelineTrim {
        let id: UUID
        let leading: Bool
        let translation: CGFloat
        let fingerX: CGFloat
    }

    private struct TimelineMove {
        let id: UUID
        let translation: CGFloat
        let fingerX: CGFloat?
    }

    private func timelineMoveGesture(_ id: UUID, enabled: Bool, commit: @escaping (Double) -> Void) -> some Gesture {
        LongPressGesture(minimumDuration: 0.25, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .updating($legacyTimelineMove) { phase, state, _ in
                guard enabled, case .second(true, let drag?) = phase else { return }
                state = TimelineMove(id: id, translation: drag.translation.width, fingerX: drag.location.x)
            }
            .onChanged { phase in
                if enabled, case .second(true, _) = phase, player.rate != 0 { player.pause() }
            }
            .onEnded { phase in
                guard enabled, case .second(true, let drag?) = phase,
                      abs(drag.translation.width) >= 3 else { return }
                commit(Double(drag.translation.width) / scale + timelineTrimTravel)
            }
    }

    private func movePreviewOffset(_ id: UUID, start: Double) -> CGFloat {
        guard let timelineMove, timelineMove.id == id else { return 0 }
        return max(-CGFloat(start * scale), timelineMove.translation + CGFloat(timelineTrimTravel * scale))
    }

    private func updateNativeTimelineMove(_ state: UIGestureRecognizer.State, fingerX: CGFloat,
                                          id: UUID, commit: (Double) -> Void) {
        switch state {
        case .began:
            player.pause()
            nativeTimelineMove = TimelineMove(id: id, translation: 0, fingerX: fingerX)
        case .changed, .ended:
            guard let move = nativeTimelineMove, move.id == id, let previousX = move.fingerX else { return }
            let translation = move.translation + fingerX - previousX
            if state == .ended {
                let delta = Double(translation) / scale + timelineTrimTravel
                nativeTimelineMove = nil
                if abs(translation) >= 3 { commit(delta) }
            } else {
                nativeTimelineMove = TimelineMove(id: id, translation: translation, fingerX: fingerX)
            }
        case .cancelled, .failed:
            if nativeTimelineMove?.id == id { nativeTimelineMove = nil }
        default: break
        }
    }

    private func titleLane(_ spans: [EditProject.TitleSpan]) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.055)).allowsHitTesting(false)
            ForEach(spans, id: \.caption.id) { span in
                let selected = selectedCaption == span.caption.id
                let select = {
                    if selected {
                        titleStudio = TitleStudioRequest(caption: span.caption, tab: .style)
                    } else {
                        selectPreviewTitle(span.caption)
                        seekInside(span.range)
                    }
                }
                let range = titleRangeWhileDragging(span)
                let width = segmentWidth(range, selected: selected)
                let color = Color(red: 0.39, green: 0.25, blue: 0.55)
                Button(action: select) {
                    Text(span.caption.text).font(.caption2.weight(.semibold)).lineLimit(1)
                        .padding(.horizontal, selected ? 13 : 4)
                        .frame(width: width, height: 30, alignment: .leading)
                        .background(color, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(timelineMoveGesture(span.caption.id, enabled: !project.isLocked(.titles)) { delta in
                    player.pause()
                    edit { $0.moveTitle(span.caption.id, to: span.range.lowerBound + delta) }
                    selectPreviewTitle(span.caption)
                }, including: project.isLocked(.titles) ? .subviews : .all)
                .modifier(TimelineSegmentOutline(selected: selected))
                .offset(x: range.lowerBound * scale + movePreviewOffset(span.caption.id, start: range.lowerBound))
                .zIndex(timelineMove?.id == span.caption.id ? 4 : selected ? 1 : 0)
                if selected && timelineMove?.id != span.caption.id {
                    timelineHandles(id: span.caption.id, range: span.range, height: 30,
                                    label: "текста", tap: select) { leading, delta in
                        var boundary = (leading ? span.range.lowerBound : span.range.upperBound) + delta
                        if abs(boundary - project.duration) < 8 / scale { boundary = project.duration }
                        if abs(boundary) < 8 / scale { boundary = 0 }
                        edit { $0.trimTitle(span.caption.id, leading: leading, to: boundary) }
                    }
                }
            }
        }.frame(height: 53)
            .overlay(alignment: .bottom) { Rectangle().fill(editorDivider).frame(height: 1).allowsHitTesting(false) }
    }

    private func seekInside(_ range: ClosedRange<Double>) {
        if time < range.lowerBound || time >= range.upperBound {
            player.pause()
            let step = min((range.upperBound - range.lowerBound) / 2, 1 / Double(max(1, project.fps)))
            seek(range.lowerBound + step)
        }
    }

    private func segmentWidth(_ range: ClosedRange<Double>, selected: Bool) -> CGFloat {
        max(selected ? 24 : 6, (range.upperBound - range.lowerBound) * scale)
    }

    private func titleRangeWhileDragging(_ span: EditProject.TitleSpan) -> ClosedRange<Double> {
        guard let trim = timelineTrim, trim.id == span.caption.id else { return span.range }
        let edge = trim.leading ? span.range.lowerBound : span.range.upperBound
        var boundary = edge + trim.translation / scale + timelineTrimTravel
        if abs(boundary - project.duration) < 8 / scale { boundary = project.duration }
        if abs(boundary) < 8 / scale { boundary = 0 }
        return project.constrainedTitleRange(span.range, leading: trim.leading, to: boundary)
    }

    private func timelineHandles(id: UUID, range: ClosedRange<Double>, height: CGFloat, label: String,
                                 tap: @escaping () -> Void,
                                 trim: @escaping (Bool, Double) -> Void) -> some View {
        let width = segmentWidth(range, selected: true)
        let handleWidth = min(22, (width - 8) / 2)
        return HStack(spacing: 0) {
            timelineHandle(id: id, width: handleWidth, height: height, leading: true,
                           label: "Начало " + label, tap: tap, trim: trim)
            Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            timelineHandle(id: id, width: handleWidth, height: height, leading: false,
                           label: "Конец " + label, tap: tap, trim: trim)
        }
        .frame(width: width, height: height)
        .offset(x: range.lowerBound * scale)
        .zIndex(2)
    }

    private func timelineHandle(id: UUID, width: CGFloat, height: CGFloat, leading: Bool, label: String,
                                tap: @escaping () -> Void,
                                trim: @escaping (Bool, Double) -> Void) -> some View {
        let drag = DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($timelineTrim) { value, state, _ in
                state = TimelineTrim(id: id, leading: leading, translation: value.translation.width, fingerX: value.location.x)
            }
            .onChanged { _ in
                if player.rate != 0 { player.pause() }
            }
            .onEnded { value in trim(leading, value.translation.width / scale + timelineTrimTravel) }
        return Rectangle().fill(.white.opacity(0.001))
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .highPriorityGesture(drag.exclusively(before: TapGesture().onEnded { _ in tap() }))
            .accessibilityLabel(label)
            .accessibilityAdjustableAction { direction in
                let step = 1 / Double(max(1, project.fps))
                if direction == .increment { trim(leading, step) }
                if direction == .decrement { trim(leading, -step) }
            }
    }

    @MainActor private func autoscrollTimelineEdit() async {
        if timelineTrim == nil && timelineMove == nil {
            timelineTrimTravel = 0
            return
        }
        guard #available(iOS 18.0, *) else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(32))
            guard !Task.isCancelled, timelineTrim != nil || timelineMove != nil else { return }
            guard let fingerX = timelineTrim?.fingerX ?? timelineMove?.fingerX else { continue }
            let margin = min(58, timelineBounds.width / 4)
            guard margin > 0 else { continue }
            let left = max(0, timelineBounds.minX + margin - fingerX)
            let right = max(0, fingerX - (timelineBounds.maxX - margin))
            let velocity = min(1, max(-1, (right - left) / margin))
            guard velocity != 0 else { continue }
            let next = min(project.timelineDuration, max(0, time + velocity * 14 / scale))
            guard next != time else { continue }
            timelineTrimTravel += next - time
            seek(next)
        }
    }

    private func quickLane(_ title: String, icon: String, height: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12)).foregroundStyle(editorSecondary)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(editorSecondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                .frame(height: height)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .overlay(alignment: .bottom) { Rectangle().fill(editorDivider).frame(height: 1).allowsHitTesting(false) }
    }

    private var timeRuler: some View {
        let step = max(1, Int((62 / scale).rounded(.up)))
        return ZStack(alignment: .leading) {
            Color.clear
            let ticks = min(24_000, Int(project.timelineDuration / Double(step) * 4))
            SwiftUI.Canvas { context, size in
                for index in 0...ticks {
                    let x = Double(index) * Double(step) * scale / 4
                    guard x <= size.width else { break }
                    let major = index.isMultiple(of: 4)
                    let tick = CGRect(x: x, y: size.height - (major ? 9 : 5), width: 1, height: major ? 9 : 5)
                    context.fill(Path(tick), with: .color(editorSecondary.opacity(major ? 0.62 : 0.33)))
                    if major {
                        let time = index / 4 * step
                        let label = Text(String(format: "%02d:%02d", time / 60, time % 60))
                            .font(.system(size: 9, design: .monospaced)).foregroundStyle(editorSecondary)
                        context.draw(label, at: CGPoint(x: x + 3, y: 13), anchor: .leading)
                    }
                }
            }.allowsHitTesting(false)
        }.frame(height: 37)
            .overlay(alignment: .bottom) { Rectangle().fill(editorDivider).frame(height: 1).allowsHitTesting(false) }
            .contentShape(Rectangle())
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                player.pause()
                seek(tap.location.x / scale, snap: true)
            })
            .accessibilityLabel("Курсор таймлайна")
            .accessibilityValue(stamp(time))
            .accessibilityAdjustableAction { direction in
                let frame = 1 / Double(project.fps)
                if direction == .increment { seek(time + frame) }
                if direction == .decrement { seek(time - frame) }
            }
    }

    private func clipLane(_ clips: [Clip], track: RippleTrack, color: Color) -> some View {
        let sequential = track == .video
        let cardHeight: CGFloat = track == .audio ? 43 : 63
        let laneHeight: CGFloat = track == .audio ? 60 : 82
        let locked = project.isLocked(track)
        return ZStack(alignment: .leading) {
            Color.clear
            if sequential && timelineTrim == nil && !multiSelecting {
                cutLane.zIndex(0.5)
            }
            ForEach(clips) { clip in
                let position = sequential ? project.offset(of: clip.id) ?? 0 : clip.position
                if position < project.timelineDuration {
                    let visibleRange = position...min(project.timelineDuration, position + clip.length)
                    let groupSelected = multiSelecting && selectedClips.contains(clip.id)
                    let selected = !multiSelecting && self.selected == clip.id && !locked
                    let range = mediaRangeWhileDragging(clip, range: visibleRange, position: position, sequential: sequential)
                    let width = segmentWidth(range, selected: selected)
                    let select = {
                        if multiSelecting {
                            let unit = project.expandedTimelineSelection([clip.id])
                            if selectedClips.isSuperset(of: unit) { selectedClips.subtract(unit) }
                            else { selectedClips.formUnion(unit) }
                            self.selected = selectedClips.contains(clip.id) ? clip.id : selectedClips.first
                            return
                        }
                        selectCanvasClip(clip)
                        if clip.kind != .audio { seekInside(visibleRange) }
                    }
                    let shownClip = clip.kind == .audio ? mediaTrimPreview(clip, position: position, sequential: false)?.clip ?? clip : clip
                    let commitMove: (Double) -> Void = { delta in
                        let requested = max(0, position + delta)
                        let target = track == .overlay ? project.overlayStart(at: requested) : requested
                        moveTimelineClips(clip.id, to: target)
                    }
                    Button(action: select) {
                        mediaSegment(shownClip, width: width, height: cardHeight, color: color)
                            .overlay(alignment: .bottomTrailing) {
                                if locked || clip.timelineGroupID != nil || groupSelected {
                                    Image(systemName: locked ? "lock.fill" : groupSelected ? "checkmark.circle.fill" : "link")
                                        .font(.caption2).padding(5).background(.black.opacity(0.65), in: Capsule())
                                        .padding(3).allowsHitTesting(false)
                                }
                            }
                    }.buttonStyle(.plain)
                        .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                            guard !multiSelecting, !locked, clip.kind != .audio, (clip.motion?.count ?? 0) >= 2 else { return }
                            player.pause()
                            selectCanvasClip(clip)
                            seek(min(visibleRange.upperBound, max(visibleRange.lowerBound, range.lowerBound + tap.location.x / scale)))
                        })
                        .modifier(TimelineClipMoveModifier(
                            enabled: !locked, legacy: timelineMoveGesture(clip.id, enabled: !locked, commit: commitMove)
                        ) { state, fingerX in
                            updateNativeTimelineMove(state, fingerX: fingerX, id: clip.id, commit: commitMove)
                        })
                        .modifier(TimelineSegmentOutline(selected: selected))
                        .overlay {
                            if groupSelected {
                                RoundedRectangle(cornerRadius: 5).strokeBorder(accent, lineWidth: 2).allowsHitTesting(false)
                            }
                        }
                        .offset(x: range.lowerBound * scale + movePreviewOffset(clip.id, start: range.lowerBound))
                        .zIndex(timelineMove?.id == clip.id ? 4 : selected ? 1 : 0)
                        .onChange(of: movingClipReachedStart(clip.id, position: position)) { _, reachedStart in
                            if reachedStart { UISelectionFeedbackGenerator().selectionChanged() }
                        }
                    if clip.kind != .audio && timelineTrim?.id != clip.id && timelineMove?.id != clip.id {
                        clipKeyframes(clip, range: visibleRange, selected: selected)
                    }
                    if selected && timelineMove?.id != clip.id {
                        timelineHandles(id: clip.id, range: visibleRange, height: cardHeight,
                                        label: clip.kind == .audio ? "звука" : "клипа", tap: select) { leading, delta in
                            let limit = sequential || clip.kind == .audio || project.primary.isEmpty ? nil : project.duration
                            let updated = clip.trimming(leading: leading, by: delta, position: position,
                                                        sequential: sequential, visibleEnd: limit).clip
                            edit { draft in
                                for index in draft.primary.indices where draft.primary[index].id == clip.id { draft.primary[index] = updated }
                                for index in draft.overlays.indices where draft.overlays[index].id == clip.id { draft.overlays[index] = updated }
                                for index in draft.audio.indices where draft.audio[index].id == clip.id { draft.audio[index] = updated }
                            }
                        }
                    }
                }
            }
        }.frame(height: laneHeight)
            .overlay(alignment: .bottom) { Rectangle().fill(editorDivider).frame(height: 1).allowsHitTesting(false) }
            .contentShape(Rectangle())
            .accessibilityLabel(locked ? "\(track.rawValue), заблокирована" : track.rawValue)
    }

    private func movingClipReachedStart(_ id: UUID, position: Double) -> Bool {
        guard let timelineMove, timelineMove.id == id else { return false }
        let delta = Double(timelineMove.translation) / scale + timelineTrimTravel
        return delta < 0 && position + delta <= 0
    }

    private func clipKeyframes(_ clip: Clip, range: ClosedRange<Double>, selected: Bool) -> some View {
        let width = segmentWidth(range, selected: selected)
        let keys = (clip.motion ?? []).filter { key in
            key.sourceTime >= clip.sourceStart && key.sourceTime <= clip.sourceEnd &&
                range.lowerBound + clip.elapsed(at: key.sourceTime) <= range.upperBound + 0.001
        }
        return ZStack(alignment: .leading) {
            Color.clear.allowsHitTesting(false)
            if let draft = motionStudio, draft.clipID == clip.id,
               let left = keys.first(where: { $0.id == draft.leftID }),
               let right = keys.first(where: { $0.id == draft.rightID }) {
                let start = clip.elapsed(at: left.sourceTime) * scale
                let end = clip.elapsed(at: right.sourceTime) * scale
                RoundedRectangle(cornerRadius: 3).fill(accent.opacity(0.35))
                    .frame(width: max(1, end - start), height: 24).offset(x: start)
                    .allowsHitTesting(false)
            }
            ForEach(Array(keys.enumerated()), id: \.element.id) { index, key in
                let time = keyProjectTime(key, in: clip).seconds
                let x = (time - range.lowerBound) * scale
                let previous = index > 0 ? (keyProjectTime(keys[index - 1], in: clip).seconds - range.lowerBound) * scale : x - 44
                let next = index + 1 < keys.count ? (keyProjectTime(keys[index + 1], in: clip).seconds - range.lowerBound) * scale : x + 44
                let left = min(22, (x - previous) / 2)
                let right = min(22, (next - x) / 2)
                let atKey = selected && keyUnderCursor(clip)?.id == key.id
                Button {
                    player.pause()
                    selectCanvasClip(clip)
                    seek(time)
                } label: {
                    Rectangle()
                        .fill(atKey ? activeKeyColor : editorInk)
                        .overlay {
                            Rectangle().strokeBorder(atKey ? editorInk : editorDivider, lineWidth: 1.2)
                        }
                        .frame(width: keyframeMarkerWidth / sqrt(2), height: keyframeMarkerWidth / sqrt(2))
                        .rotationEffect(.degrees(45))
                        .shadow(color: .black.opacity(0.65), radius: 2)
                        .offset(x: (left - right) / 2)
                        .frame(width: max(1, left + right), height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.25).sequenced(before: DragGesture(coordinateSpace: .global))
                    .onEnded { value in
                        guard case .second(true, let drag?) = value else { return }
                        player.pause()
                        selectCanvasClip(clip)
                        let requested = clip.sourceTime(at: time - range.lowerBound + drag.translation.width / scale)
                        edit { draft in
                            draft.updateVisualClip(clip.id) { $0.moveMotionKey(key.id, to: requested) }
                        }
                        if let updated = clips.first(where: { $0.id == clip.id }),
                           let moved = updated.motion?.first(where: { $0.id == key.id }) {
                            seek(range.lowerBound + updated.elapsed(at: moved.sourceTime))
                        }
                    })
                .offset(x: x - left)
                .accessibilityLabel("Ключевой кадр \(stamp(time))")
            }
        }
        .frame(width: width, height: 63, alignment: .leading)
        .offset(x: range.lowerBound * scale)
        .zIndex(selected ? 3 : 1)
    }

    private func mediaSegment(_ clip: Clip, width: CGFloat, height: CGFloat, color: Color) -> some View {
        ZStack(alignment: .leading) {
            color.opacity(clip.kind == .audio ? 0.82 : 0.55)
            if clip.kind == .audio {
                Waveform(clip: clip, directory: library.media).padding(.top, 16).padding(.bottom, 3)
            } else {
                Filmstrip(clip: clip, directory: library.media, width: width, height: height)
            }
            Text(clip.name.replacingOccurrences(of: "Звук · ", with: ""))
                .font(.system(size: 10, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(.black.opacity(0.65), in: Capsule())
                .frame(maxHeight: .infinity, alignment: clip.kind == .audio ? .topLeading : .bottomLeading)
                .padding(5)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.2)).allowsHitTesting(false) }
        .contentShape(Rectangle())
    }

    private func mediaTrimPreview(_ clip: Clip, position: Double, sequential: Bool) -> (clip: Clip, range: ClosedRange<Double>)? {
        guard let trim = timelineTrim, trim.id == clip.id else { return nil }
        let limit = sequential || clip.kind == .audio || project.primary.isEmpty ? nil : project.duration
        return clip.trimming(leading: trim.leading, by: trim.translation / scale + timelineTrimTravel,
                             position: position, sequential: sequential, visibleEnd: limit)
    }

    private func mediaRangeWhileDragging(_ clip: Clip, range: ClosedRange<Double>,
                                         position: Double, sequential: Bool) -> ClosedRange<Double> {
        guard let trim = timelineTrim, let preview = mediaTrimPreview(clip, position: position, sequential: sequential) else { return range }
        if sequential && trim.leading {
            return preview.range.lowerBound...(preview.range.lowerBound + preview.clip.length)
        }
        let end = sequential || clip.kind == .audio || project.primary.isEmpty ? preview.range.upperBound : min(project.duration, preview.range.upperBound)
        return min(preview.range.lowerBound, end)...end
    }

    @ViewBuilder private func clipInspector(_ clip: Clip, tool: EditingTool, mode: InspectorMode = .full) -> some View {
        let isMain = project.offset(of: clip.id) != nil
        if mode == .full {
        ScrollView(.horizontal) {
            HStack {
                if isMain && tool == .edit {
                    Button("Разрезать") { edit { $0.split(clip.id, at: time) } }
                    if clip.kind == .video {
                        Button("Стоп-кадр") { freezeFrame(clip) }.disabled(busy != nil)
                    }
                }
                if clip.kind == .video && tool == .edit {
                    Button(clip.isReversed == true ? "Реверс ещё раз" : "Реверс · SDR") { reverse(clip) }
                        .disabled(busy != nil)
                }
                if isMain && tool == .text {
                    subtitleMenu(clip.kind == .image ? nil : clip)
                    Button("Добавить титр") {
                        addTitle(to: clip)
                    }
                }
                if clip.kind == .video && tool == .audio {
                    Button("Отделить звук") { detachAudio(clip) }
                        .disabled(busy != nil || clip.hasSourceAudio == false || clip.sourceAudioDetached == true)
                    if clip.hasSourceAudio == false { Text("В исходнике нет звуковой дорожки.").foregroundStyle(.secondary) }
                    else if clip.sourceAudioDetached == true { Text("Звук отделён на таймлайн.").foregroundStyle(.secondary) }
                }
                if clip.kind == .audio && tool == .audio {
                    Button("Найти биты") { detectBeats(clip) }.disabled(busy != nil)
                    Button("Удалить звук", role: .destructive) { delete(clip.id); inspector = nil }
                }
                if tool == .edit {
                    Button("Дублировать") { duplicate(clip) }
                    Button("Заменить исходник") { openFiles(clip.kind == .audio ? .audio : .video, replacing: clip) }.disabled(busy != nil)
                    Button("Удалить", role: .destructive) { delete(clip.id) }
                }
            }.buttonStyle(.bordered)
        }
        }
        if tool == .edit && mode != .speed {
            control("Начало источника", clip.sourceStart, 0...max(0.001, clip.sourceEnd - 0.04)) { set(clip.id, \.sourceStart, $0) }
            control("Конец источника", clip.sourceEnd, (clip.sourceStart + 0.04)...max(clip.sourceStart + 0.041, clip.sourceLength)) { set(clip.id, \.sourceEnd, $0) }
            if !isMain && project.duration > 0 {
                let isOverlay = project.overlays.contains(where: { $0.id == clip.id })
                let last = isOverlay ? project.lastOverlayStart : max(0, project.duration - 0.04)
                control("Позиция", clip.position, 0...max(0.001, last)) { value in
                    let position = isOverlay ? project.overlayStart(at: value) : min(last, max(0, snapped(value, includeCursor: true)))
                    moveTimelineClips(clip.id, to: position)
                }
            }
        }
        if (tool == .edit && mode != .trim) || (tool == .audio && mode == .speed) {
            control("Скорость", clip.speed, 0.25...4) { set(clip.id, \.speed, $0) }
            if clip.kind == .audio || (clip.kind == .video && clip.sourceAudioDetached != true && clip.hasSourceAudio != false) {
                Toggle("Сохранять высоту голоса", isOn: Binding(get: { clip.preservePitch != false },
                    set: { set(clip.id, \.preservePitch, Optional($0)) }))
            }
            if clip.kind == .video {
                Button("Кривые скорости") {
                    inspector = nil
                    openSpeedStudio(clip)
                }
            }
        }
        if tool == .audio && clip.kind != .image {
            if clip.kind == .audio && mode != .speed {
                Button("Скорость и высота голоса") {
                    inspector = InspectorRoute(tool: .audio, title: "Скорость звука", mode: .speed)
                }
            }
            control("Громкость", clip.gain, 0...1) { set(clip.id, \.gain, $0) }
            control("Сила очистки речи", speechStrength, 0.1...1) { speechStrength = $0 }
            Button(clip.cleanAudioFile == nil ? "Очистить речь" : "Применить очистку снова") { cleanSpeech(clip) }
                .disabled(busy != nil)
            if clip.cleanAudioFile != nil {
                Button("Вернуть исходный звук") { set(clip.id, \.cleanAudioFile, nil) }
            }
        }
        if (tool == .edit && mode == .full) || (tool == .audio && clip.kind == .audio) {
            control("Плавные края, с", clip.fade, 0...max(0.001, clip.length / 2)) { set(clip.id, \.fade, $0) }
        }
        if clip.kind != .audio && tool == .frame {
            let sourceTime = cursorSourceTime(clip)
            let motion = clip.motion(at: sourceTime)
            control("Масштаб", motion.zoom, 0.4...3) { changeMotion(clip, \.zoom, \.zoom, $0) }
            control("Положение X", motion.x, -1...1) { changeMotion(clip, \.x, \.x, $0) }
            control("Положение Y", motion.y, -1...1) { changeMotion(clip, \.y, \.y, $0) }
            let rotation = (clip.rotation + (motion.rotation ?? clip.freeRotation ?? 0)).remainder(dividingBy: 360)
            control("Поворот", rotation, -180...180) {
                changeRotation(clip, $0 - clip.rotation)
            }
            control("Прозрачность", motion.opacity, 0...1) { changeMotion(clip, \.opacity, \.opacity, $0) }
            HStack {
                let atKey = keyUnderCursor(clip) != nil
                Button(atKey ? "Удалить ключ" : "Добавить ключ") { toggleMotionKey(clip) }.disabled(!atKey && !canSetMotionKey(clip))

            }.buttonStyle(.bordered)
        }
        if clip.kind != .audio && tool == .quality {
            control("Улучшить качество · Быстро", clip.enhancement, 0...1) { set(clip.id, \.enhancement, $0) }
            if clip.kind == .video && SuperResolution.available && profile.allowsAI {
                control("Улучшение \(profile.outputResolution) · клип", clip.aiStrength ?? project.projectAI ?? 0, 0...1) {
                    set(clip.id, \.aiStrength, Optional($0))
                }
                if clip.aiStrength != nil {
                    Button("Использовать силу проекта") { set(clip.id, \.aiStrength, nil) }
                }
            }
            if isMain { Toggle("До / После", isOn: $compare) }
        }
    }

    private func markerInspector(_ marker: Marker) -> some View {
        VStack(alignment: .leading) {
            MarkerNameField(original: marker.name ?? "") { name in
                edit { draft in
                    guard let index = draft.markers.firstIndex(where: { $0.id == marker.id }) else { return }
                    draft.markers[index].name = name.isEmpty ? nil : name
                }
            }.id(marker.id)
            control("Положение метки", marker.time, 0...max(0.001, project.duration)) { position in
                edit { draft in
                    guard let index = draft.markers.firstIndex(where: { $0.id == marker.id }) else { return }
                    draft.markers[index].time = position
                    draft.markers[index].detected = false
                }
                seek(position)
            }
            Button("Удалить метку", role: .destructive) {
                edit { $0.markers.removeAll { $0.id == marker.id } }
                selectedMarker = nil
            }
        }
    }

    private func addTitle(to clip: Clip, tab: TitleStudioTab = .style) {
        let offset = project.offset(of: clip.id) ?? 0
        let latest = max(0, project.duration - 0.04)
        let start = min(latest, max(offset, time))
        let end = min(start + 2, project.duration)
        var line = Caption(clipID: clip.id, text: "", start: 0, end: 0)
        line.placement = TitlePlacement(start: start, end: end)
        let alreadyVisible = project.captions.filter { caption in
            project.titleRange(caption)?.contains(start) == true
        }.count
        line.height = min(0.78, 0.18 + Double(alreadyVisible) * 0.12)
        titleStudio = TitleStudioRequest(caption: line, tab: tab)
        tool = .text
    }

    private func saveTitle(_ line: Caption) {
        var line = line
        if let original = project.captions.first(where: { $0.id == line.id }), original.text != line.text { line.words = nil }
        edit { draft in
            guard line.placement != nil || draft.titleSource(line.clipID) != nil else { return }
            if let index = draft.captions.firstIndex(where: { $0.id == line.id }) { draft.captions[index] = line }
            else { draft.captions.append(line) }
        }
        selected = nil
        selectedMarker = nil
        selectedCaption = line.id
        tool = .text
    }

    private func removeTitle(_ id: UUID) {
        edit { $0.captions.removeAll { $0.id == id } }
        if selectedCaption == id { selectedCaption = nil }
        deletingTitle = nil
    }

    private func prepareSubtitles() {
        let content = project.subtitleFile()
        guard !content.isEmpty else { error = "На видимом отрезке нет субтитров."; return }
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent("Ritmokadr.srt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
            subtitleExport = url
        } catch { self.error = error.localizedDescription }
    }

    private func voiceover(_ caption: Caption) {
        guard let position = project.titleRange(caption)?.lowerBound else { return }
        Task {
            await run("Синтез речи") {
                let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
                defer { try? FileManager.default.removeItem(at: url) }
                try await Media.voiceover(caption.text, to: url)
                var speech = try await Media.ingest(url, into: library.media)
                speech.name = String(caption.text.prefix(42))
                speech.position = position
                speech.isDialogue = true
                edit { $0.audio.append(speech) }
                selected = speech.id
                selectedCaption = nil
                tool = .audio
            }
        }
    }

    private func openSpeedStudio(_ clip: Clip) {
        player.pause()
        motionStudio = nil
        displayedSpeedClip = clip
        speedStudio = SpeedStudioDraft(clipID: clip.id, curve: clip.speedCurve)
        curveAutoplay = true
        playCurveInterval(restart: true)
    }

    private var sourceSlipProject: EditProject? {
        guard let sourceSlip else { return nil }
        return try? project.slippingSource(of: sourceSlip.clipID, by: sourceSlip.delta)
    }

    private func openSourceSlip(_ clip: Clip) {
        do {
            let bounds = try project.sourceSlipBounds(for: clip.id)
            guard bounds.upperBound - bounds.lowerBound > 0.00001 else {
                throw EditError.message("Обрежьте клип, чтобы появился запас исходника для сдвига.")
            }
            player.pause()
            let start = project.offset(of: clip.id) ?? clip.position
            seekInside(start...(start + clip.length))
            sourceSlip = SourceSlipDraft(clipID: clip.id, bounds: bounds)
        } catch { self.error = error.localizedDescription }
    }

    private func sourceSlipPanel(_ draft: SourceSlipDraft, clip: Clip) -> some View {
        let proposal = Result { try project.slippingSource(of: clip.id, by: draft.delta) }
        let offset = project.offset(of: clip.id) ?? clip.position
        let sourceRate = Double(clip.sourceFPS ?? Float(project.fps))
        let frame = sourceRate.isFinite && sourceRate > 0 ? 1 / sourceRate : project.frameStep
        return VStack(spacing: 8) {
            HStack {
                Button("Отмена") { player.pause(); sourceSlip = nil }
                Spacer()
                Text("Сдвиг исходника").font(.headline)
                Spacer()
                Button("Применить") {
                    if case .success(let update) = proposal {
                        player.pause()
                        sourceSlip = nil
                        edit { $0 = update }
                    }
                }.fontWeight(.semibold).disabled(abs(draft.delta) < 0.000001 || (try? proposal.get()) == nil)
            }
            Text("Исходник \(stamp(clip.sourceStart + draft.delta)) – \(stamp(clip.sourceEnd + draft.delta))")
                .font(.subheadline.monospacedDigit())
            Text("На таймлайне \(stamp(offset)) · длительность \(stamp(clip.length))")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack {
                Button {
                    sourceSlip?.delta = max(draft.bounds.lowerBound, draft.delta - frame)
                } label: { Image(systemName: "backward.frame.fill") }.accessibilityLabel("Сдвинуть исходник на кадр назад")
                Slider(value: Binding(get: { draft.delta }, set: { sourceSlip?.delta = $0 }), in: draft.bounds)
                    .accessibilityLabel("Сдвиг внутри исходника")
                Button {
                    sourceSlip?.delta = min(draft.bounds.upperBound, draft.delta + frame)
                } label: { Image(systemName: "forward.frame.fill") }.accessibilityLabel("Сдвинуть исходник на кадр вперёд")
            }
            if case .failure(let issue) = proposal {
                Text(issue.localizedDescription).font(.caption).foregroundStyle(.orange)
            }
        }.padding(12).background(surface)
    }

    private func applyMotionStudio(_ draft: MotionStudioDraft, to project: inout EditProject) {
        project.updateVisualClip(draft.clipID) { clip in
            for change in draft.changes {
                clip.setMotionInterval(change)
            }
        }
    }

    private func motionStudioPanel(_ draft: MotionStudioDraft) -> some View {
        let clip = clips.first { $0.id == draft.clipID }
        let left = clip?.motion?.first { $0.id == draft.leftID }
        let right = clip?.motion?.first { $0.id == draft.rightID }
        let saved = left.flatMap { start in right.flatMap { end in clip?.motionInterval(start, end, draft.property) } }
        let interval = draft.changes.last {
            $0.left == draft.leftID && $0.right == draft.rightID && $0.property == draft.property
        } ?? saved ?? MotionInterval(left: draft.leftID, right: draft.rightID, property: draft.property, curve: .linear)
        let current = interval.points == nil ? interval.curve : nil
        return VStack(spacing: 10) {
            HStack {
                Button("Отмена") { closeCurveStudio() }
                Spacer()
                Text("Кривые движения").font(.headline)
                Spacer()
                Button("Применить") {
                    closeCurveStudio()
                    edit { applyMotionStudio(draft, to: &$0) }
                }.fontWeight(.semibold)
            }
            Picker("Свойство", selection: Binding(get: { draft.property }, set: { motionStudio?.property = $0 })) {
                ForEach(MotionProperty.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            if draft.pairs.count == 2 {
                Picker("Участок", selection: Binding(get: { draft.segment }, set: { motionStudio?.segment = $0 })) {
                    Text("Слева от точки").tag(0)
                    Text("Справа от точки").tag(1)
                }.pickerStyle(.segmented)
            }
            if draft.editingGraph {
                MotionCustomGraph(points: editableMotionPoints(interval)) { points in
                    var edited = MotionInterval(left: draft.leftID, right: draft.rightID, property: draft.property, curve: .linear)
                    edited.points = points
                    stageMotionInterval(edited)
                    if !curveAutoplay {
                        curveAutoplay = true
                        playCurveInterval(restart: true)
                    }
                }.id("\(draft.leftID)-\(draft.rightID)-\(draft.property.rawValue)")
                HStack {
                    Button("Шаблоны") { motionStudio?.editingGraph = false }
                    Spacer()
                    Button("Сбросить график") {
                        stageMotionInterval(MotionInterval(left: draft.leftID, right: draft.rightID,
                                                           property: draft.property, curve: .linear))
                    }
                }.font(.caption)
            } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Сброс").font(.caption2).foregroundStyle(.secondary)
                        motionPreset(.linear, current: current, draft: draft)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Редактор").font(.caption2).foregroundStyle(.secondary)
                        Button { motionStudio?.editingGraph = true } label: {
                            customCurveCard(selected: interval.points != nil)
                        }.buttonStyle(.plain)
                    }
                    ForEach(Array(MotionCurve.groups.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(group.0).font(.caption2).foregroundStyle(.secondary)
                            HStack(alignment: .top, spacing: 6) {
                                ForEach(group.1) { motionPreset($0, current: current, draft: draft) }
                            }
                        }
                    }
                    if let current, current == .smooth || current == .strong {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Сохранённая").font(.caption2).foregroundStyle(.secondary)
                            MotionCurveCard(curve: current, selected: true)
                        }
                    }
                }
            }.scrollIndicators(.hidden)
            }
        }.padding(12).background(surface)
    }

    private func editableMotionPoints(_ interval: MotionInterval) -> [MotionCurvePoint] {
        if let points = interval.points, interval.domainStart == 0, interval.domainEnd == 1 { return points }
        return (0...4).map { index in
            let time = Double(index) / 4
            return MotionCurvePoint(time: time, progress: interval.progress(time))
        }
    }

    private func stageMotionInterval(_ interval: MotionInterval) {
        motionStudio?.changes.removeAll {
            $0.left == interval.left && $0.right == interval.right && $0.property == interval.property
        }
        motionStudio?.changes.append(interval)
    }

    private func motionPreset(_ curve: MotionCurve, current: MotionCurve?, draft: MotionStudioDraft) -> some View {
        Button {
            stageMotionInterval(MotionInterval(left: draft.leftID, right: draft.rightID, property: draft.property, curve: curve))
            curveAutoplay = true
            playCurveInterval(restart: true)
        } label: { MotionCurveCard(curve: curve, selected: curve == current) }
        .buttonStyle(.plain)
        .accessibilityAddTraits(curve == current ? .isSelected : [])
    }

    private func closeCurveStudio() {
        curveAutoplay = false
        curveDragActive = false
        player.pause()
        speedStudio = nil
        motionStudio = nil
    }

    private func studioCurve(_ rates: [Double], for clip: Clip) -> SpeedCurve {
        var curve = SpeedCurve.custom(rates)
        let offset = clip.speedCurveSourceOffset ?? 0
        curve.sourceWindow = [clip.sourceStart - offset, clip.sourceEnd - offset]
        return curve
    }

    private func speedStudioPanel(_ draft: SpeedStudioDraft, clip: Clip) -> some View {
        let candidate = previewRequest.project.primary.first(where: { $0.id == clip.id })
            ?? previewRequest.project.overlays.first(where: { $0.id == clip.id }) ?? clip
        let originalDuration = clip.length.formatted(.number.precision(.fractionLength(2)))
        let newDuration = candidate.length.formatted(.number.precision(.fractionLength(2)))
        let presets: [(String, [Double])] = [
            ("Разгон", [0.6, 0.7, 1, 1.65, 2.4]),
            ("Импульс", [0.8, 1, 2.8, 1, 0.8]),
            ("Пауза", [1.8, 1.35, 0.4, 1.35, 1.8]),
            ("Затухание", [2.4, 1.65, 1, 0.7, 0.6])
        ]
        return VStack(spacing: 10) {
            HStack {
                Button("Отмена") { closeCurveStudio() }
                Spacer()
                Text(draft.editingGraph ? "График скорости" : "Кривые скорости").font(.headline)
                Spacer()
                Button("Готово") {
                    closeCurveStudio()
                    edit { $0.updateVisualClip(clip.id) { $0.speedCurve = draft.curve } }
                    seek(time)
                }.fontWeight(.semibold)
            }
            if draft.editingGraph, let curve = draft.curve {
                HStack {
                    Text("\(originalDuration) с → \(newDuration) с").monospacedDigit()
                    Spacer()
                    Button("Сброс") {
                        speedStudio?.curve = studioCurve([1, 1, 1, 1, 1], for: clip)
                        speedStudio?.point = 0
                    }
                }.font(.caption)
                SpeedCurveGraph(curve: curve, selected: draft.point, finish: {
                    curveDragActive = false
                    curveAutoplay = true
                    playCurveInterval(restart: true)
                }) { points, selection in
                    curveDragActive = true
                    var edited = curve
                    edited.customPoints = points
                    speedStudio?.curve = edited
                    speedStudio?.point = selection
                    seekSpeedPoint(points[selection].time, curve: edited, clip: clip)
                }
                HStack {
                    Button("Шаблоны") { speedStudio?.editingGraph = false }
                    Spacer()
                    Button("Добавить точку") {
                        var points = curve.points
                        let index = min(draft.point, points.count - 2)
                        let time = (points[index].time + points[index + 1].time) / 2
                        points.insert(SpeedCurvePoint(time: time, rate: curve.multiplier(at: time)), at: index + 1)
                        var edited = curve
                        edited.customPoints = points
                        speedStudio?.curve = edited
                        speedStudio?.point = index + 1
                        seekSpeedPoint(time, curve: edited, clip: clip)
                    }.disabled(curve.points.count >= 16)
                    Button("Удалить", systemImage: "minus.circle") {
                        var points = curve.points
                        points.remove(at: draft.point)
                        var edited = curve
                        edited.customPoints = points
                        speedStudio?.curve = edited
                        speedStudio?.point = min(draft.point, points.count - 1)
                    }.disabled(draft.point == 0 || draft.point >= curve.points.count - 1)
                }.font(.caption)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        Button { speedStudio?.curve = nil } label: {
                            CurvePresetCard(title: "Без кривой", selected: draft.curve == nil) {
                                Image(systemName: "minus").foregroundStyle(accent)
                            }
                        }
                        Button {
                            if let existing = draft.curve, existing.customPoints != nil {
                                speedStudio?.curve = existing
                            } else if let existing = draft.curve {
                                speedStudio?.curve = studioCurve((0...4).map { existing.multiplier(at: Double($0) / 4) }, for: clip)
                            } else {
                                speedStudio?.curve = studioCurve([1, 1, 1, 1, 1], for: clip)
                            }
                            speedStudio?.point = 0
                            speedStudio?.editingGraph = true
                        } label: {
                            customCurveCard(selected: draft.curve?.customPoints != nil &&
                                            !presets.contains { studioCurve($0.1, for: clip) == draft.curve })
                        }
                        ForEach(Array(presets.enumerated()), id: \.offset) { _, preset in
                            speedPreset(preset.0, preset.1, clip: clip)
                        }
                    }.buttonStyle(.plain)
                }.scrollIndicators(.hidden)
                Button("Обычная скорость", systemImage: "speedometer") {
                    closeCurveStudio()
                    inspector = InspectorRoute(tool: .edit, title: "Скорость", mode: .speed)
                }.font(.caption)
            }
        }.padding(12).background(surface)
    }

    private func speedPreset(_ name: String, _ rates: [Double], clip: Clip) -> some View {
        let curve = studioCurve(rates, for: clip)
        return Button {
            speedStudio?.curve = curve
            speedStudio?.point = 0
        } label: {
            CurvePresetCard(title: name, selected: speedStudio?.curve == curve) {
                Path { path in
                    let samples = (0...32).map { index in
                        let time = Double(index) / 32
                        return CGPoint(x: time * 54, y: 25 - curve.multiplier(at: time) * 7)
                    }
                    path.addLines(samples)
                }.stroke(accent, lineWidth: 2)
                    .frame(width: 54, height: 28)
            }
        }
    }

    private func customCurveCard(selected: Bool) -> some View {
        CurvePresetCard(title: "Своя кривая", selected: selected) {
            Image(systemName: "slider.horizontal.3").foregroundStyle(accent)
        }
    }

    private func seekSpeedPoint(_ fraction: Double, curve: SpeedCurve, clip: Clip) {
        player.pause()
        var candidate = clip
        candidate.speedCurve = curve
        let referenceOffset = clip.speedCurveSourceOffset ?? 0
        let start = curve.sourceWindow?.first.map { $0 + referenceOffset } ?? clip.sourceStart
        let end = curve.sourceWindow?.last.map { $0 + referenceOffset } ?? clip.sourceEnd
        let source = min(clip.sourceEnd, max(clip.sourceStart, start + (end - start) * fraction))
        let offset = project.offset(of: clip.id) ?? clip.position
        let installed = displayedSpeedClip ?? clip
        let frame = player.currentItem?.videoComposition?.frameDuration.seconds ?? project.frameStep
        time = min(offset + max(0, candidate.length - frame), offset + candidate.elapsed(at: source))
        let visible = min(offset + max(0, installed.length - frame), offset + installed.elapsed(at: source))
        player.seek(to: timelineTime(visible), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func cleanSpeech(_ clip: Clip) {
        let strength = speechStrength
        let source = library.media.appendingPathComponent(clip.file)
        let file = UUID().uuidString + ".caf"
        let output = library.media.appendingPathComponent(file)
        startMediaProcessing("Очистка речи", output: output) {
            try await Media.cleanSpeech(from: source, to: output, strength: strength)
            try Task.checkCancellation()
            guard clips.first(where: { $0.id == clip.id })?.file == clip.file else { throw CancellationError() }
            set(clip.id, \.cleanAudioFile, Optional(file))
            return clips.first(where: { $0.id == clip.id })?.cleanAudioFile == file
        }
    }

    private func reverse(_ clip: Clip) {
        let source = library.media.appendingPathComponent(clip.file)
        let file = UUID().uuidString + ".mov"
        let output = library.media.appendingPathComponent(file)
        startMediaProcessing("Подготовка реверса", output: output) {
            let duration = try await Media.reverseVideo(from: source, to: output)
            try Task.checkCancellation()
            guard clips.contains(clip) else { throw CancellationError() }
            func mapped(_ time: Double) -> Double {
                max(0, min(duration, duration * (1 - time / clip.sourceLength)))
            }
            var reversed = clip
            reversed.file = file
            reversed.sourceLength = duration
            reversed.sourceStart = mapped(clip.sourceEnd)
            reversed.sourceEnd = mapped(clip.sourceStart)
            reversed.speedCurve = clip.speedCurve?.reversed(sourceLength: clip.sourceLength)
            reversed.speedCurveSourceOffset = clip.speedCurveSourceOffset.map { -$0 }
            reversed.isReversed = clip.isReversed != true
            reversed.cleanAudioFile = nil
            if var effect = reversed.videoEffect {
                let start = mapped(effect.sourceEnd)
                effect.sourceEnd = mapped(effect.sourceStart)
                effect.sourceStart = start
                effect.keys = effect.keys?.reversed().map { key in
                    var key = key
                    key.time = mapped(key.time)
                    return key
                }
                reversed.videoEffect = effect
            }
            reversed.motion = clip.motion?.enumerated().reversed().map { index, value in
                var key = value
                key.sourceTime = mapped(key.sourceTime)
                key.outgoingCurve = index > 0 ? clip.motion?[index - 1].outgoingCurve?.reversed : nil
                return key
            }
            reversed.motionIntervals = clip.reversedMotionIntervals()
            reversed.stabilization = clip.stabilization?.reversed().map {
                MotionSample(time: mapped($0.time), x: $0.x, y: $0.y)
            }
            reversed.tracking = clip.tracking?.reversed().map {
                MotionSample(time: mapped($0.time), x: $0.x, y: $0.y)
            }
            edit { project in
                if let index = project.primary.firstIndex(where: { $0.id == clip.id }) { project.primary[index] = reversed }
                if let index = project.overlays.firstIndex(where: { $0.id == clip.id }) { project.overlays[index] = reversed }
                for index in project.captions.indices where project.captions[index].clipID == clip.id && project.captions[index].placement == nil {
                    let start = project.captions[index].start
                    project.captions[index].start = mapped(project.captions[index].end)
                    project.captions[index].end = mapped(start)
                    project.captions[index].words = project.captions[index].words?.map { word in
                        var updated = word
                        updated.start = mapped(word.end)
                        updated.end = mapped(word.start)
                        return updated
                    }
                }
            }
            return clips.first(where: { $0.id == clip.id })?.file == file
        }
    }

    private func startMediaProcessing(_ title: String, output: URL, action: @escaping () async throws -> Bool) {
        guard busy == nil else { return }
        busy = title
        mediaTask = Task {
            var kept = false
            defer {
                if !kept { try? FileManager.default.removeItem(at: output) }
                busy = nil
                mediaTask = nil
            }
            do { kept = try await action() }
            catch {
                if !Task.isCancelled && !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }

    private func freezeFrame(_ clip: Clip) {
        guard let offset = project.offset(of: clip.id) else { return }
        let sourceTime = min(clip.sourceEnd - 0.02, cursorSourceTime(clip))
        let insertAt = min(offset + clip.length, max(offset, time))
        let source = library.media.appendingPathComponent(clip.file)
        Task {
            await run("Создание стоп-кадра") {
                let frame = try await MotionAnalysis.image(clip, url: source, at: sourceTime, fullResolution: true)
                guard let png = UIImage(cgImage: frame).pngData() else { throw EditError.message("Не удалось сохранить кадр.") }
                let name = UUID().uuidString + ".png"
                try png.write(to: library.media.appendingPathComponent(name), options: .atomic)
                var still = clip
                still.id = UUID()
                still.file = name
                still.name = "Стоп-кадр"
                still.kind = .image
                still.sourceLength = 2
                still.sourceStart = 0
                still.sourceEnd = 2
                still.speed = 1
                still.speedCurve = nil
                still.cleanAudioFile = nil
                still.motion = nil
                still.motionIntervals = nil
                still.stabilization = nil
                still.stabilizationStrength = nil
                still.tracking = nil
                still.trackingStrength = nil
                edit { project in
                    guard let index = project.primary.firstIndex(where: { $0.id == clip.id }) else { return }
                    if insertAt - offset < 0.04 {
                        project.primary.insert(still, at: index)
                    } else {
                        project.split(clip.id, at: insertAt)
                        project.primary.insert(still, at: index + 1)
                    }
                }
                selected = still.id
            }
        }
    }

    @ViewBuilder private func captionInspector(_ line: Caption) -> some View {
        if let range = project.titleRange(line) {
            Text(line.text).font(.headline).lineLimit(3)
            control("Начало на шкале", range.lowerBound, 0...max(0.001, range.upperBound - 0.04)) { value in
                edit { $0.trimTitle(line.id, leading: true, to: value) }
            }
            control("Конец на шкале", range.upperBound, (range.lowerBound + 0.04)...max(range.lowerBound + 0.041, project.duration)) { value in
                edit { $0.trimTitle(line.id, leading: false, to: value) }
            }
            Button("Озвучить текст") { voiceover(line) }
                .disabled(busy != nil || line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            HStack {
                Button("Разделить") { splitCaption(line) }
                Button("Объединить со следующим") { mergeCaption(line) }
                Button("Удалить", role: .destructive) {
                    removeTitle(line.id)
                    showingTitleTiming = false
                }
            }.buttonStyle(.bordered).font(.caption)
        }
    }

    private func control(_ title: String, _ value: Double, _ range: ClosedRange<Double>, action: @escaping (Double) -> Void) -> some View {
        ValueSlider(title: title, value: value, range: range, action: action)
    }

    private func fileAction(_ title: String, _ target: Lane) -> some View {
        Button(title) { openFiles(target) }.disabled(busy != nil)
    }

    private func seek(_ value: Double, snap: Bool = false) {
        let duration = speedStudio == nil ? project.timelineDuration : previewRequest.project.timelineDuration
        time = min(duration, max(0, snap ? snapped(value) : value))
        let frame = player.currentItem?.videoComposition?.frameDuration.seconds ?? 0
        let displayedTime = min(time, max(0, duration - frame))
        player.seek(to: previewItemTime(displayedTime), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func stepFrame(_ direction: Int32) {
        player.pause()
        let frame = player.currentItem?.videoComposition?.frameDuration ?? timelineTime(project.frameStep)
        guard frame.isNumeric, frame.seconds > 0 else { return }
        let index = (time / frame.seconds).rounded(.toNearestOrAwayFromZero)
        seek((index + Double(direction)) * frame.seconds)
    }

    private func snapped(_ value: Double, includeCursor: Bool = false) -> Double {
        let edges = project.primary.compactMap { project.offset(of: $0.id) } + [project.duration]
        let keys = includeCursor ? [] : selectedVisualClip.map { clip in
            visibleMotionKeys(clip).map { keyProjectTime($0, in: clip).seconds }
        } ?? []
        let candidates = project.markers.map(\.time) + keys + (includeCursor ? edges + [time] : [])
        if let nearest = candidates.min(by: { abs($0 - value) < abs($1 - value) }), abs(nearest - value) < max(0.025, 9 / scale) {
            return nearest
        }
        return value
    }

    private var previewRequest: PreviewRequest {
        var video = sourceSlipProject ?? project
        materialDraft?.apply(to: &video)
        if let motionStudio { applyMotionStudio(motionStudio, to: &video) }
        if let speedStudio {
            video.updateVisualClip(speedStudio.clipID) { $0.speedCurve = speedStudio.curve }
        }
        video.captions = video.duckMusic == true ? project.captions.compactMap { line in
            guard line.placement == nil else { return nil }
            return Caption(id: line.id, clipID: line.clipID, text: "", start: line.start, end: line.end)
        } : []
        video.subtitleLanguage = nil
        video.markers = []
        video.resumeTime = nil
        video.coverFile = nil
        video.exportBitrate = nil
        return PreviewRequest(project: video, comparison: compare, profile: profile,
                              proxies: compare || profile.hdr || project.preferOriginalPreview == true ? [:] : previewProxies,
                              transitionRange: transitionPreviewRange(in: video))
    }

    private var previewProxySources: [String] {
        guard project.preferOriginalPreview != true else { return [] }
        return Array(Set((project.primary + project.overlays).filter { $0.kind == .video }.map(\.file))).sorted()
    }

    private func preparePreviewProxies() async {
        let files = previewProxySources
        previewProxies = previewProxies.filter { files.contains($0.key) }
        // Let the first preview load before starting a background video conversion.
        try? await Task.sleep(for: .milliseconds(500))
        for file in files where previewProxies[file] == nil {
            guard !Task.isCancelled else { return }
            if let proxy = await PreviewProxyCache.shared.proxy(for: library.media.appendingPathComponent(file)),
               !Task.isCancelled, previewProxySources.contains(file) {
                previewProxies[file] = proxy
            }
        }
    }

    private func observePlayback(_ source: AVPlayer) {
        observer = source.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { value in
            let position = value.seconds + (renderedPreviewRange?.lowerBound ?? 0)
            if (curveAutoplay || cutAutoplay), !curveDragActive, let range = curveLoopRange,
               position >= range.upperBound - min(project.frameStep, (range.upperBound - range.lowerBound) / 3) {
                playCurveInterval(restart: true)
                return
            }
            if source.rate != 0, position.isFinite { time = position }
        }
    }

    private func transitionPreviewRange(in video: EditProject) -> ClosedRange<Double>? {
        guard let draft = materialDraft, case .cut(let left, let right) = draft.target,
              let index = video.cutIndex(from: left, to: right), let start = video.offset(of: right),
              let leftStart = video.offset(of: left) else { return nil }
        return max(0, start - 0.5)...min(video.duration, leftStart + video.primary[index].length + 0.5)
    }

    private func previewItemTime(_ position: Double) -> CMTime {
        guard let range = renderedPreviewRange else { return timelineTime(position) }
        return timelineTime(max(0, min(position, range.upperBound - project.frameStep) - range.lowerBound))
    }

    private var curveLoopRange: ClosedRange<Double>? {
        if let range = previewRequest.transitionRange { return range }
        guard let id = motionStudio?.clipID ?? speedStudio?.clipID else { return nil }
        guard var clip = clips.first(where: { $0.id == id }) else { return nil }
        let offset = project.offset(of: id) ?? clip.position
        let left: Double
        let right: Double
        if let motionStudio,
           let first = clip.motion?.first(where: { $0.id == motionStudio.leftID }),
           let second = clip.motion?.first(where: { $0.id == motionStudio.rightID }) {
            left = first.sourceTime
            right = second.sourceTime
        } else if let speedStudio {
            clip.speedCurve = speedStudio.curve
            guard speedStudio.editingGraph, let curve = speedStudio.curve else {
                return offset...(offset + clip.length)
            }
            let points = curve.points
            guard points.count > 1 else { return nil }
            let index = min(speedStudio.point, points.count - 2)
            let referenceOffset = clip.speedCurveSourceOffset ?? 0
            let start = curve.sourceWindow?.first.map { $0 + referenceOffset }
                ?? (curve.customPoints == nil ? referenceOffset : clip.sourceStart)
            let end = curve.sourceWindow?.last.map { $0 + referenceOffset }
                ?? (curve.customPoints == nil ? clip.sourceLength + referenceOffset : clip.sourceEnd)
            let segment = (0..<(points.count - 1)).min { a, b in
                func distance(_ i: Int) -> Int {
                    let lower = start + (end - start) * points[i].time
                    let upper = start + (end - start) * points[i + 1].time
                    return lower < clip.sourceEnd && upper > clip.sourceStart ? abs(i - index) : Int.max
                }
                return distance(a) < distance(b)
            } ?? index
            left = max(clip.sourceStart, start + (end - start) * points[segment].time)
            right = min(clip.sourceEnd, start + (end - start) * points[segment + 1].time)
        } else {
            return nil
        }
        let start = max(0, offset + clip.elapsed(at: left))
        let end = offset + clip.elapsed(at: right)
        guard end > start else { return nil }
        return start...end
    }

    private func playCurveInterval(restart: Bool) {
        guard curveAutoplay || cutAutoplay, !curveDragActive, !curveLoopSeeking, let range = curveLoopRange else { return }
        let source = player
        if !restart, range.contains(source.currentTime().seconds + (renderedPreviewRange?.lowerBound ?? 0)) {
            source.play()
            return
        }
        curveLoopSeeking = true
        time = range.lowerBound
        source.seek(to: previewItemTime(range.lowerBound), toleranceBefore: .zero, toleranceAfter: .zero) { reached in
            DispatchQueue.main.async {
                curveLoopSeeking = false
                guard reached, source === player, curveAutoplay || cutAutoplay, !curveDragActive else { return }
                do { try EditorAudioPlayback.play(source) }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    private func makeRenderedPreview(_ request: PreviewRequest) async throws -> AVPlayerItem {
        let url = URL.temporaryDirectory.appendingPathComponent("editor-preview-\(UUID().uuidString).mp4")
        var installed = false
        defer { if !installed { try? FileManager.default.removeItem(at: url) } }
        let plan = try await RenderPlan.make(request.project, media: library.media, comparison: request.comparison,
                                             profile: request.profile, preview: true, interactiveTitles: true,
                                             previewProxies: request.proxies, previewScaleLimit: 2.0 / 3)
        let window = request.transitionRange.map { window in
            let frame = plan.video.frameDuration.seconds
            let start = timelineTime(floor(window.lowerBound / frame) * frame)
            let end = min(plan.asset.duration, timelineTime(ceil(window.upperBound / frame) * frame))
            return CMTimeRange(start: start, end: end)
        }
        try await Exporter.write(plan, to: url, timeRange: window) { _ in }
        guard !Task.isCancelled, request == previewRequest else { throw CancellationError() }
        let item = AVPlayerItem(url: url)
        replacePreviewItem(item, renderedAt: url, range: window.map { $0.start.seconds...$0.end.seconds })
        installed = true
        return item
    }

    private func replacePreviewItem(_ item: AVPlayerItem, renderedAt url: URL? = nil, range: ClosedRange<Double>? = nil) {
        let previous = renderedPreviewURL
        player.pause()
        if observer == nil { observePlayback(player) }
        player.replaceCurrentItem(with: item)
        renderedPreviewURL = url
        renderedPreviewRange = range
        if let previous { try? FileManager.default.removeItem(at: previous) }
    }

    private func waitForPreviewItem(_ item: AVPlayerItem) async throws -> Bool {
        for _ in 0..<20 {
            try Task.checkCancellation()
            if item.status == .readyToPlay { return true }
            if item.status == .failed { return false }
            try await Task.sleep(for: .milliseconds(100))
        }
        return item.status == .readyToPlay
    }

    private func refresh(_ request: PreviewRequest) async {
        if speedStudio?.editingGraph == true || sourceSlip != nil {
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, request == previewRequest else { return }
        }
        preparedPreview = nil
        guard request.project.timelineDuration > 0 else {
            player.replaceCurrentItem(with: nil)
            heldClipProjection = nil
            return
        }
        do {
            let audioOnly = request.project.primary.isEmpty
            let plan: RenderPlan
            do {
                plan = try await RenderPlan.make(request.project, media: library.media, comparison: !audioOnly && request.comparison,
                                                 profile: audioOnly ? .compatible : request.profile, preview: true,
                                                 interactiveTitles: true, previewProxies: request.proxies)
            } catch {
                guard !request.proxies.isEmpty, !Task.isCancelled else { throw error }
                plan = try await RenderPlan.make(request.project, media: library.media, profile: request.profile,
                                                 preview: true, interactiveTitles: true)
            }
            guard !Task.isCancelled, request == previewRequest else { return }
            let frame = plan.video.frameDuration.seconds
            let requestedTime = time
            let position = min(requestedTime, max(0, request.project.timelineDuration - frame))
            let shortVisual = !audioOnly && request.project.timelineDuration <= 12
            let cutPanel: Bool
            if let draft = materialDraft, case .cut = draft.target { cutPanel = true }
            else { cutPanel = false }
            if player.currentItem == nil || cutPanel || motionStudio != nil || speedStudio != nil || renderedPreviewURL != nil {
                let item = plan.playerItem()
                #if targetEnvironment(simulator)
                let renderFirst = (shortVisual || request.transitionRange != nil) && !request.comparison
                #else
                let renderFirst = false
                #endif
                if renderFirst {
                    _ = try await makeRenderedPreview(request)
                } else {
                    replacePreviewItem(item)
                    if shortVisual || request.transitionRange != nil, try await waitForPreviewItem(item) == false {
                        _ = try await makeRenderedPreview(request)
                    }
                }
                guard !Task.isCancelled, request == previewRequest else { return }
                if let speedStudio {
                    displayedSpeedClip = (request.project.primary + request.project.overlays)
                        .first { $0.id == speedStudio.clipID }
                }
                let latestPosition = min(time, max(0, request.project.timelineDuration - frame))
                if (curveAutoplay || cutAutoplay) && !curveDragActive {
                    curveLoopSeeking = false
                    playCurveInterval(restart: true)
                } else {
                    player.seek(to: previewItemTime(latestPosition), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
                }
                return
            }
            let candidate = AVPlayer(playerItem: plan.playerItem())
            let reached = await candidate.seek(to: timelineTime(position), toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, request == previewRequest else { return }
            if reached {
                preparedPreview = PreparedPreview(player: candidate, request: request, time: requestedTime)
                if request.project.primary.isEmpty { activatePreview(candidate) }
            } else {
                heldClipProjection = nil
                self.error = "Не удалось обновить кадр предпросмотра."
            }
        } catch {
            if !Task.isCancelled && request == previewRequest {
                heldClipProjection = nil
                self.error = error.localizedDescription
            }
        }
    }

    private func activatePreview(_ source: AVPlayer) {
        guard let preparedPreview, preparedPreview.player === source, preparedPreview.request == previewRequest else { return }
        let playing = player.rate != 0
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        player = source
        if let speedStudio {
            let rendered = preparedPreview.request.project
            displayedSpeedClip = (rendered.primary + rendered.overlays).first { $0.id == speedStudio.clipID }
        } else {
            displayedSpeedClip = nil
        }
        observePlayback(source)
        heldClipProjection = nil
        self.preparedPreview = nil
        if abs(time - preparedPreview.time) > 0.001 { seek(time) }
        else { time = min(time, preparedPreview.request.project.timelineDuration) }
        if (curveAutoplay || cutAutoplay) && !curveDragActive {
            curveLoopSeeking = false
            playCurveInterval(restart: motionStudio?.editingGraph != true)
        } else if playing && speedStudio == nil && motionStudio == nil {
            source.play()
        }
    }

    private func edit(_ modify: (inout EditProject) -> Void) {
        var update = project
        update.bindLegacyTransitions()
        modify(&update)
        guard update != project else { return }
        do { try project.validateTrackLocks(in: update) }
        catch { self.error = error.localizedDescription; return }
        update.resumeTime = time
        guard library.save(update) else { return }
        if update.captions != project.captions { subtitleExport = nil }
        storedCursor = time
        history.record(project)
        project = update
    }

    private func persistCursor() {
        guard abs(storedCursor - time) > 0.005 else { return }
        var savedProject = project
        savedProject.resumeTime = time
        if library.save(savedProject) { storedCursor = time }
    }

    private func undoEdit() {
        guard let last = history.stepBack(from: project, save: library.save) else { return }
        project = last
        profile = last.exportProfile ?? .compatible
        seek(last.resumeTime ?? time)
    }

    private func redoEdit() {
        guard let last = history.stepForward(from: project, save: library.save) else { return }
        project = last
        profile = last.exportProfile ?? .compatible
        seek(last.resumeTime ?? time)
    }

    private func set<T>(_ id: UUID, _ key: WritableKeyPath<Clip, T>, _ value: T) {
        edit { draft in
            if let i = draft.primary.firstIndex(where: { $0.id == id }) { draft.primary[i][keyPath: key] = value }
            if let i = draft.audio.firstIndex(where: { $0.id == id }) { draft.audio[i][keyPath: key] = value }
            if let i = draft.overlays.firstIndex(where: { $0.id == id }) { draft.overlays[i][keyPath: key] = value }
        }
    }

    private func captionEdit<T>(_ id: UUID, _ key: WritableKeyPath<Caption, T>, _ value: T) {
        edit { draft in
            if let i = draft.captions.firstIndex(where: { $0.id == id }) { draft.captions[i][keyPath: key] = value }
        }
    }

    private func cursorSourceTime(_ clip: Clip) -> Double {
        let position = project.offset(of: clip.id) ?? clip.position
        return clip.sourceTime(at: time - position)
    }

    private func storeMotion(_ clip: Clip, _ value: MotionKey) {
        let sourceTime = cursorSourceTime(clip)
        edit { $0.updateVisualClip(clip.id) { $0.setMotionKey(value, at: sourceTime) } }
    }

    private func toggleMotionKey(_ clip: Clip) {
        let currentKey = keyUnderCursor(clip)
        guard currentKey != nil || canSetMotionKey(clip) else { return }
        let sourceTime = cursorSourceTime(clip)
        player.pause()
        if let key = currentKey {
            edit { draft in
                draft.updateVisualClip(clip.id) { $0.removeMotionKey(key) }
            }
        } else {
            let value = clip.motion(at: sourceTime)
            edit { $0.updateVisualClip(clip.id) { $0.setMotionKey(value, at: sourceTime, exact: true) } }
            if let updated = selectedVisualClip,
               let key = updated.motion?.first(where: { $0.sourceTime == sourceTime }) {
                seek(keyProjectTime(key, in: updated).seconds)
            }
        }
    }

    private func changeRotation(_ clip: Clip, _ value: Double) {
        if clip.motion?.isEmpty != false {
            set(clip.id, \.freeRotation, Optional(value))
        } else {
            var key = clip.motion(at: cursorSourceTime(clip))
            key.rotation = value
            storeMotion(clip, key)
        }
    }

    private func changeMotion(_ clip: Clip, _ base: WritableKeyPath<Clip, Double>,
                              _ animated: WritableKeyPath<MotionKey, Double>, _ value: Double) {
        if clip.motion?.isEmpty != false {
            set(clip.id, base, value)
        } else {
            var key = clip.motion(at: cursorSourceTime(clip))
            key[keyPath: animated] = value
            storeMotion(clip, key)
        }
    }

    private func splitCaption(_ line: Caption) {
        let words = line.text.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2 else { return }
        let split = words.count / 2
        let textRange = NSRange(line.text.startIndex..<words[split].startIndex, in: line.text)
        let rightLocation = NSMaxRange(textRange)
        let leftWords = line.words?.filter { NSMaxRange($0.range) <= rightLocation }
        let rightWords = line.words?.filter { $0.location >= rightLocation }
        let start = line.placement?.start ?? line.start
        let end = line.placement?.end ?? line.end
        let aligned = rightWords?.first.map { word in
            line.placement.map { $0.start + word.start - line.start } ?? word.start
        }
        let midpoint = aligned.flatMap { $0 > start + 0.01 && $0 < end - 0.01 ? $0 : nil } ?? ((start + end) / 2)
        var right = line
        right.id = UUID()
        if let position = line.placement { right.placement = TitlePlacement(start: midpoint, end: position.end) }
        else { right.start = midpoint }
        right.text = String(line.text[words[split].startIndex...])
        right.words = rightWords?.map { word in
            var moved = word
            moved.location -= rightLocation
            if line.placement != nil {
                moved.start -= midpoint - start
                moved.end -= midpoint - start
            }
            return moved
        }
        edit { draft in
            guard let index = draft.captions.firstIndex(where: { $0.id == line.id }) else { return }
            if var position = draft.captions[index].placement {
                position.end = midpoint
                draft.captions[index].placement = position
            } else { draft.captions[index].end = midpoint }
            draft.captions[index].text = String(line.text[..<words[split - 1].endIndex])
            draft.captions[index].words = leftWords
            draft.captions.append(right)
        }
    }

    private func mergeCaption(_ line: Caption) {
        let next: Caption?
        if let position = line.placement {
            next = project.captions.filter { ($0.placement?.start ?? -.infinity) > position.start }
                .min { ($0.placement?.start ?? 0) < ($1.placement?.start ?? 0) }
        } else {
            next = project.captions.filter { $0.placement == nil && $0.clipID == line.clipID && $0.start > line.start }
                .min { $0.start < $1.start }
        }
        guard let next else { return }
        edit { draft in
            guard let index = draft.captions.firstIndex(where: { $0.id == line.id }) else { return }
            let location = draft.captions[index].text.utf16.count + 1
            draft.captions[index].text += " " + next.text
            if line.placement == nil, let leftWords = line.words, let rightWords = next.words {
                draft.captions[index].words = leftWords + rightWords.map { word in
                    var word = word
                    word.location += location
                    return word
                }
            } else {
                draft.captions[index].words = nil
            }
            if var position = line.placement, let following = next.placement {
                position.end = max(position.end, following.end)
                draft.captions[index].placement = position
            } else { draft.captions[index].end = max(line.end, next.end) }
            draft.captions.removeAll { $0.id == next.id }
        }
    }

    private func duplicate(_ clip: Clip) {
        var copy = clip
        copy.id = UUID()
        edit { draft in
            if let index = draft.primary.firstIndex(where: { $0.id == clip.id }) {
                draft.primary.insert(copy, at: index + 1)
            } else if clip.kind == .audio {
                draft.audio.append(copy)
            } else {
                draft.overlays.append(copy)
            }
            if clip.kind == .video || clip.kind == .audio {
                let originals = draft.captions.filter { $0.clipID == clip.id && $0.placement == nil }
                draft.captions += originals.map { original in
                    var line = original
                    line.id = UUID()
                    line.clipID = copy.id
                    return line
                }
            }
        }
        selected = copy.id
    }

    private func delete(_ id: UUID) {
        edit { $0.removeClip(id) }
        selected = nil
        if time > project.timelineDuration { seek(project.timelineDuration) }
    }

    private func openRippleDeletion() {
        player.pause()
        let duration = project.timelineDuration
        guard duration > 0 else { return }
        let track: RippleTrack? = active.map { clip in
            if clip.kind == .audio { return .audio }
            return project.offset(of: clip.id) == nil ? .overlay : .video
        }
        let start = active.map { project.offset(of: $0.id) ?? $0.position }
            ?? max(0, min(time, duration - min(1, duration)))
        let end = min(duration, start + (active?.length ?? 1))
        rippleRequest = RippleRequest(track: track, start: start, end: end)
    }

    private func setCanvas(_ format: Canvas) {
        if format != .source {
            edit { $0.canvas = format }
            return
        }
        guard let clip = positionedClip ?? project.primary.first else {
            edit { $0.canvas = .source }
            return
        }
        if let size = clip.sourceFrameSize {
            edit {
                $0.canvas = .source
                $0.sourceCanvasSize = size
            }
            return
        }
        Task {
            await run("Проверка формата исходника") {
                let url = library.media.appendingPathComponent(clip.file)
                let size: CGSize
                if clip.kind == .image, let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
                    size = image.extent.size
                } else {
                    let asset = AVURLAsset(url: url)
                    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                        throw EditError.message("Не удалось определить пропорции исходника.")
                    }
                    size = try await RenderPlan.sourceSize(track, rotation: 0)
                }
                guard clips.contains(where: { $0.id == clip.id && $0.file == clip.file }) else { return }
                edit { draft in
                    draft.canvas = .source
                    draft.sourceCanvasSize = size
                    draft.updateVisualClip(clip.id) { $0.sourceFrameSize = size }
                }
            }
        }
    }

    private func openFiles(_ lane: Lane, replacing original: Clip? = nil) {
        guard busy == nil else {
            error = "Дождитесь завершения текущей операции перед импортом."
            return
        }
        let request = FileImportRequest(lane: lane, original: original)
        if inspector != nil {
            pendingFileImport = request
            inspector = nil
        } else {
            fileImport = request
        }
    }

    private func finishFileImport(_ urls: [URL]?, request: FileImportRequest) {
        fileImport = nil
        guard let urls else { return }
        guard !urls.isEmpty else { error = "Приложение «Файлы» не передало выбранные материалы."; return }
        Task {
            guard busy == nil else { error = "Импорт не начался: в редакторе выполняется другая операция."; return }
            await run(request.lane == .audio ? "Добавление звука" : "Импорт") {
                try await importFiles(urls, lane: request.lane, replacing: request.original?.id)
            }
        }
    }

    private func importFiles(_ urls: [URL], lane: Lane, replacing target: UUID?) async throws {
        var firstError: Error?
        for url in urls {
            do {
                let old = target.flatMap { id in clips.first(where: { $0.id == id }) }
                let audioOnly = old.map { $0.kind == .audio } ?? (lane == .audio)
                let clip = try await Media.ingest(url, into: library.media, audioOnly: audioOnly)
                if let target, let old {
                    if old.isTemplatePlaceholder == true && clip.kind != .audio {
                        edit { draft in
                            draft.updateVisualClip(target) { slot in
                                slot.file = clip.file
                                slot.name = clip.name
                                slot.kind = clip.kind
                                slot.sourceFPS = clip.sourceFPS
                                slot.sourceFrameSize = clip.sourceFrameSize
                                slot.hasSourceAudio = clip.hasSourceAudio
                                slot.sourceAudioDetached = nil
                                slot.sourceStart = 0
                                slot.sourceLength = clip.kind == .image ? max(clip.sourceLength, old.length) : clip.sourceLength
                                slot.sourceEnd = min(slot.sourceLength, old.length)
                                slot.isTemplatePlaceholder = nil
                            }
                            if clip.kind == .video && clip.hasSourceAudio == true { draft.detachSourceAudio(of: target) }
                        }
                        continue
                    }
                    guard clip.kind == old.kind, clip.sourceLength >= old.sourceEnd else {
                        try? FileManager.default.removeItem(at: library.media.appendingPathComponent(clip.file))
                        throw EditError.message("Выберите исходник того же типа и достаточной длительности.")
                    }
                    edit { draft in
                        draft.updateVisualClip(target) { visual in
                            visual.file = clip.file
                            visual.sourceFrameSize = clip.sourceFrameSize
                            visual.hasSourceAudio = clip.hasSourceAudio
                            visual.sourceAudioDetached = nil
                            visual.cleanAudioFile = nil
                        }
                        if let index = draft.audio.firstIndex(where: { $0.id == target }) {
                            draft.audio[index].file = clip.file
                            draft.audio[index].cleanAudioFile = nil
                        }
                    }
                } else {
                    var placed = clip
                    if clip.kind == .audio {
                        placed.position = time < project.timelineDuration - 0.04 ? time : 0
                    } else if lane == .overlay {
                        placed.position = project.overlayStart(at: time)
                        placed.zoom = 0.55
                    }
                    if (lane == .audio && clip.kind != .audio) || (lane == .overlay && clip.kind == .audio) {
                        try? FileManager.default.removeItem(at: library.media.appendingPathComponent(clip.file))
                        throw EditError.message("Тип файла не подходит выбранной дорожке.")
                    }
                    edit {
                        if clip.kind == .audio { $0.audio.append(placed) }
                        else { $0.addImportedVisual(placed, overlay: lane == .overlay) }
                    }
                    guard clips.contains(where: { $0.id == placed.id }) else {
                        try? FileManager.default.removeItem(at: library.media.appendingPathComponent(placed.file))
                        throw EditError.message("Материал скопирован, но не удалось сохранить дорожку в проекте.")
                    }
                    if clip.kind == .audio || lane == .overlay {
                        selectCanvasClip(placed)
                        if time != placed.position { seek(placed.position) }
                    } else {
                        selected = placed.id
                        selectedMarker = nil
                        selectedCaption = nil
                    }
                }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }

    private func detachAudio(_ clip: Clip) {
        Task {
            await run("Отделение звука") {
                let url = library.media.appendingPathComponent(clip.cleanAudioFile ?? clip.file)
                guard try await Media.hasAudio(at: url) else {
                    edit { $0.updateVisualClip(clip.id) { $0.hasSourceAudio = false } }
                    throw EditError.message("В исходном ролике нет звуковой дорожки.")
                }
                guard let current = clips.first(where: { $0.id == clip.id }), current.file == clip.file,
                      current.cleanAudioFile == clip.cleanAudioFile else { return }
                var audioID: UUID?
                edit { draft in audioID = draft.detachSourceAudio(of: clip.id) }
                if let audio = project.audio.first(where: { $0.id == audioID }) {
                    player.pause()
                    selectCanvasClip(audio)
                }
                inspector = nil
            }
        }
    }

    private func subtitleMenu(_ clip: Clip?) -> some View {
        Menu {
            let current = project.subtitleLanguage ?? .english
            ForEach(SubtitleLanguage.allCases) { language in
                Button {
                    if let clip { transcribe(clip, language: language) }
                } label: {
                    if current == language { Label(language.title, systemImage: "checkmark") }
                    else { Text(language.title) }
                }
            }
        } label: {
            toolLabel("Автосубтитры", icon: "captions.bubble", selected: false)
        }.disabled(busy != nil || clip == nil)
    }

    private func transcribe(_ clip: Clip, language: SubtitleLanguage) {
        Task {
            await run("Распознавание речи · \(language.title)") {
                let file = clip.cleanAudioFile ?? clip.file
                let lines = try await Media.transcribe(library.media.appendingPathComponent(file), clip: clip, language: language)
                guard !lines.isEmpty else { throw EditError.message("Реплики для языка «\(language.title)» не найдены.") }
                guard let current = project.titleSource(clip.id)?.clip,
                      current.file == clip.file, current.cleanAudioFile == clip.cleanAudioFile else {
                    throw EditError.message("Исходник изменился во время распознавания. Запустите распознавание повторно.")
                }
                edit { draft in
                    draft.subtitleLanguage = language
                    draft.captions.removeAll { $0.clipID == clip.id && $0.placement == nil }
                    draft.captions += lines
                    if let index = draft.audio.firstIndex(where: { $0.id == clip.id }) { draft.audio[index].isDialogue = true }
                }
            }
        }
    }

    private func detectBeats(_ clip: Clip) {
        let url = library.media.appendingPathComponent(clip.file)
        let limit = max(0, project.duration - clip.position)
        Task {
            await run("Анализ музыки") {
                let markers = try await Task.detached(priority: .userInitiated) {
                    try await Media.withAudio(from: url) { audio in
                        try Media.beats(audio, for: clip, limit: limit)
                    }
                }.value
                guard project.audio.contains(clip) else { return }
                edit { $0.markers.removeAll { $0.detected }; $0.markers += markers }
            }
        }
    }

    private func export(clip: Clip? = nil) {
        var snapshot = project
        if let clip {
            snapshot.primary = [clip]
            snapshot.overlays = []
            snapshot.audio = []
            snapshot.captions = project.captions.filter { $0.clipID == clip.id }
        }
        player.pause()
        exporter.start(project: snapshot, media: library.media, profile: profile)
    }

    private func run(_ title: String, action: () async throws -> Void) async {
        guard busy == nil else { return }
        busy = title
        defer { busy = nil }
        do { try await action() } catch { self.error = error.localizedDescription }
    }
}

private struct MotionCustomGraph: View {
    let points: [MotionCurvePoint]
    let update: ([MotionCurvePoint]) -> Void
    @State private var selected = 1
    @State private var dragging: Int?

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { proxy in
                let area = CGRect(x: 24, y: 10, width: max(1, proxy.size.width - 42), height: max(1, proxy.size.height - 20))
                let markers = points.map { location($0, in: area) }
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.06))
                    guides(in: area)
                    Path { path in
                        let samples = (0...96).map { index in
                            let time = Double(index) / 96
                            let progress = MotionInterval.customProgress(time, points: points)
                            return location(MotionCurvePoint(time: time, progress: progress), in: area)
                        }
                        path.addLines(samples)
                    }.stroke(accent, lineWidth: 2)
                    ForEach(markers.indices, id: \.self) { index in
                        Circle().fill(index == selected ? accent : surface)
                            .overlay { Circle().strokeBorder(accent, lineWidth: 2) }
                            .frame(width: 16, height: 16).position(markers[index])
                    }
                }.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                        if dragging == nil {
                            dragging = markers.indices.min {
                                distance(markers[$0], gesture.startLocation) < distance(markers[$1], gesture.startLocation)
                            }
                        }
                        guard let index = dragging, points.indices.contains(index) else { return }
                        selected = index
                        guard index > 0, index < points.count - 1,
                              distance(gesture.startLocation, gesture.location) > 2 else { return }
                        var edited = points
                        let low = points[index - 1].time
                        let high = points[index + 1].time
                        let gap = min(0.015, (high - low) / 4)
                        let time = Double((gesture.location.x - area.minX) / area.width)
                        let progress = 1.3 - 1.6 * Double((gesture.location.y - area.minY) / area.height)
                        edited[index] = MotionCurvePoint(time: min(high - gap, max(low + gap, time)),
                                                         progress: min(1.3, max(-0.3, progress)))
                        update(edited)
                    }.onEnded { _ in dragging = nil })
            }.frame(height: 140).accessibilityLabel("График движения")
            HStack {
                Button("Добавить точку") {
                    let index = min(selected, points.count - 2)
                    let time = (points[index].time + points[index + 1].time) / 2
                    var edited = points
                    let progress = MotionInterval.customProgress(time, points: points)
                    edited.insert(MotionCurvePoint(time: time, progress: progress), at: index + 1)
                    selected = index + 1
                    update(edited)
                }.disabled(points.count >= 16)
                Spacer()
                Button("Удалить точку") {
                    var edited = points
                    edited.remove(at: selected)
                    selected = min(selected, edited.count - 1)
                    update(edited)
                }.disabled(selected == 0 || selected >= points.count - 1)
            }.font(.caption)
        }
    }

    private func guides(in area: CGRect) -> some View {
        ForEach([0.0, 1.0], id: \.self) { progress in
            let y = location(MotionCurvePoint(time: 0, progress: progress), in: area).y
            Path { path in
                path.move(to: CGPoint(x: area.minX, y: y))
                path.addLine(to: CGPoint(x: area.maxX, y: y))
            }.stroke(.white.opacity(0.3), style: StrokeStyle(dash: [4, 4]))
            Text(progress.formatted(.percent)).font(.caption2).foregroundStyle(.secondary)
                .position(x: area.minX, y: y - 9)
        }
    }

    private func location(_ point: MotionCurvePoint, in area: CGRect) -> CGPoint {
        CGPoint(x: area.minX + area.width * point.time, y: area.minY + area.height * (1.3 - point.progress) / 1.6)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}

private struct CurvePresetCard<Icon: View>: View {
    let title: String
    let selected: Bool
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        VStack(spacing: 5) {
            icon()
                .frame(width: 62, height: 36)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? accent : .clear) }
            Text(title).font(.caption2).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true)
        }.frame(width: 75).contentShape(Rectangle())
    }
}

private struct MotionCurveCard: View {
    let curve: MotionCurve
    let selected: Bool

    var body: some View {
        CurvePresetCard(title: curve.title, selected: selected) {
            TimelineView(.animation(minimumInterval: 1.0 / 24)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                let point = CGPoint(x: 6 + 49 * phase, y: 29 - 19 * curve.progress(phase))
                ZStack(alignment: .topLeading) {
                    Color.clear
                    Path { path in
                        let points = (0...32).map { index -> CGPoint in
                            let t = Double(index) / 32
                            return CGPoint(x: 6 + 49 * t, y: 29 - 19 * curve.progress(t))
                        }
                        path.addLines(points)
                    }.stroke(accent, lineWidth: 1.5)
                    Circle().fill(accent).frame(width: 6, height: 6).position(point)
                }
            }
        }
    }
}

private struct SpeedCurveGraph: View {
    let curve: SpeedCurve
    let selected: Int
    let finish: () -> Void
    let update: ([SpeedCurvePoint], Int) -> Void
    @State private var handle: Int?

    var body: some View {
        GeometryReader { proxy in
            let size = CGSize(width: max(1, proxy.size.width - 44), height: max(1, proxy.size.height - 30))
            let points = curve.points.map { coordinate($0, size: size) }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.06))
                ForEach([8.0, 1, 0.125], id: \.self) { rate in
                    let y = coordinate(SpeedCurvePoint(time: 0, rate: rate), size: size).y
                    Path { path in
                        path.move(to: CGPoint(x: 29, y: y))
                        path.addLine(to: CGPoint(x: size.width + 29, y: y))
                    }.stroke(.white.opacity(0.25), style: StrokeStyle(dash: [4, 4]))
                    Text(rate.formatted(.number) + "×").font(.caption2).foregroundStyle(.secondary)
                        .position(x: 14, y: y)
                }
                Path { path in
                    let samples = (0...96).map { index in
                        let fraction = Double(index) / 96
                        return coordinate(SpeedCurvePoint(time: fraction, rate: curve.multiplier(at: fraction)), size: size)
                    }
                    path.addLines(samples)
                }.stroke(accent, lineWidth: 2)
                ForEach(points.indices, id: \.self) { index in
                    Circle().fill(index == selected ? accent : surface)
                        .overlay { Circle().strokeBorder(accent, lineWidth: 2) }
                        .frame(width: 17, height: 17).position(points[index])
                }
            }.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    if handle == nil {
                        handle = points.indices.min { lhs, rhs in
                            distance(points[lhs], gesture.startLocation) < distance(points[rhs], gesture.startLocation)
                        }
                    }
                    guard let handle, points.indices.contains(handle) else { return }
                    var edited = curve.points
                    let fraction = Double(min(1, max(0, (gesture.location.y - 15) / size.height)))
                    if distance(gesture.startLocation, gesture.location) > 2 {
                        edited[handle].rate = pow(8, 1 - 2 * fraction)
                        if handle > 0 && handle < edited.count - 1 {
                            let left = edited[handle - 1].time
                            let right = edited[handle + 1].time
                            let spacing = min(0.015, (right - left) / 4)
                            let time = Double((gesture.location.x - 29) / size.width)
                            edited[handle].time = min(right - spacing, max(left + spacing, time))
                        }
                    }
                    update(edited, handle)
                }.onEnded { _ in
                    handle = nil
                    finish()
                })
        }.frame(height: 154).accessibilityLabel("График скорости")
    }

    private func coordinate(_ point: SpeedCurvePoint, size: CGSize) -> CGPoint {
        let rate = min(8, max(0.125, point.rate))
        return CGPoint(x: 29 + size.width * point.time, y: 15 + size.height * (1 - log(rate) / log(8)) / 2)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}

private struct RippleRequest: Identifiable {
    let id = UUID()
    let track: RippleTrack?
    let start: Double
    let end: Double
}

private struct RippleDeletionPanel: View {
    let project: EditProject
    let request: RippleRequest
    let commit: (RippleDeletion, Double) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var trackOnly = true
    @State private var start: Double
    @State private var end: Double

    init(project: EditProject, request: RippleRequest, commit: @escaping (RippleDeletion, Double) -> Void) {
        self.project = project
        self.request = request
        self.commit = commit
        _start = State(initialValue: request.start)
        _end = State(initialValue: request.end)
        _trackOnly = State(initialValue: request.track != nil)
    }

    var body: some View {
        let proposal = Result {
            guard start.isFinite, end.isFinite, end > start else {
                throw EditError.message("Конец диапазона должен быть позже начала.")
            }
            return try project.rippleDeleting(start..<end, track: trackOnly ? request.track : nil)
        }
        NavigationStack {
            Form {
                if let track = request.track {
                    Picker("Область удаления", selection: $trackOnly) {
                        Text(track.rawValue).tag(true)
                        Text("Весь проект").tag(false)
                    }.pickerStyle(.segmented)
                }
                Section("Диапазон, секунды") {
                    LabeledContent("Начало") {
                        TextField("Начало", value: $start, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Конец") {
                        TextField("Конец", value: $end, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    if start.isFinite && end.isFinite && end >= start {
                        Text("Будет убрано \((end - start).formatted(.number.precision(.fractionLength(3)))) с")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Изменения на таймлайне") {
                    switch proposal {
                    case .success(let deletion):
                        ForEach(Array(deletion.affected.enumerated()), id: \.offset) { _, summary in Text(summary) }
                    case .failure(let issue):
                        Text(issue.localizedDescription).foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Удалить и закрыть зазор")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Удалить", role: .destructive) {
                        if case .success(let deletion) = proposal { commit(deletion, start) }
                    }.disabled((try? proposal.get()) == nil)
                }
            }
        }
    }
}

private struct MarkerNameField: View {
    let original: String
    let save: (String) -> Void
    @State private var draft: String?

    var body: some View {
        HStack {
            TextField("Название метки", text: Binding(get: { draft ?? original }, set: { draft = $0 }))
                .submitLabel(.done).onSubmit(commit)
            Button("Сохранить", action: commit).disabled(draft == nil || draft == original)
        }
    }

    private func commit() {
        guard let draft else { return }
        save(String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)))
        self.draft = nil
    }
}

private struct ValueSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let action: (Double) -> Void
    @State private var draft: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            let current = draft ?? value
            let percentage = sliderPercentage(current, in: range)
            let amount = current.formatted(.number.precision(.fractionLength(2)))
            Text("\(title) · \(percentage)  (\(amount))").font(.caption).monospacedDigit()
            Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, draft ?? value)) },
                                  set: { draft = $0 }), in: range) { editing in
                if !editing, let draft { action(draft); self.draft = nil }
            }.accessibilityLabel(title).accessibilityValue(percentage)
        }
    }
}

private func sliderPercentage(_ value: Double, in range: ClosedRange<Double>) -> String {
    let span = range.upperBound - range.lowerBound
    let fraction: Double
    if range.upperBound == 1 && range.lowerBound >= 0 {
        fraction = value
    } else {
        fraction = span > 0 ? (value - range.lowerBound) / span : 0
    }
    return fraction.formatted(.percent.precision(.fractionLength(0)))
}

private struct Waveform: View {
    let clip: Clip
    let directory: URL
    @State private var peaks: AudioWaveformPeaks?

    var body: some View {
        let source = directory.appendingPathComponent(clip.cleanAudioFile ?? clip.file)
        SwiftUI.Canvas { context, size in
            let count = max(1, min(3200, Int(size.width / 3.5)))
            guard let bars = peaks?.bars(for: clip, count: count), !bars.isEmpty else { return }
            let spacing = size.width / Double(count)
            let center = size.height / 2
            var columns = Path()
            for (index, value) in bars.enumerated() {
                let x = spacing * (Double(index) + 0.5)
                let height = max(0.4, (center - 1) * CGFloat(value))
                columns.move(to: CGPoint(x: x, y: center - height))
                columns.addLine(to: CGPoint(x: x, y: center + height))
            }
            context.stroke(columns, with: .color(Color(red: 0.57, green: 0.73, blue: 0.67)),
                           style: StrokeStyle(lineWidth: 1, lineCap: .round))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: source) {
            peaks = nil
            let loaded = try? await AudioWaveformCache.shared.peaks(for: source)
            if !Task.isCancelled { peaks = loaded }
        }
    }
}

private struct TimelineClipMoveModifier<Legacy: Gesture>: ViewModifier {
    let enabled: Bool
    let legacy: Legacy
    let onChange: (UIGestureRecognizer.State, CGFloat) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if !enabled {
            content
        } else if #available(iOS 18.0, *) {
            content.gesture(TimelineClipLongPress(onChange: onChange))
        } else {
            content.simultaneousGesture(legacy)
        }
    }
}

@available(iOS 18.0, *)
private struct TimelineClipLongPress: UIGestureRecognizerRepresentable {
    let onChange: (UIGestureRecognizer.State, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.25
        recognizer.allowableMovement = 6
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        onChange(recognizer.state, recognizer.location(in: nil).x)
    }
}

@available(iOS 18.0, *)
private struct CenteredTimeline<Tracks: View>: View {
    let time: Double
    let duration: Double
    let scale: Double
    let trimming: Bool
    @Binding var cursorX: CGFloat?
    let seek: (Double, Bool) -> Void
    @ViewBuilder let content: () -> Tracks
    @State private var scroll = ScrollPosition(x: 0)
    @State private var tracking = false
    @State private var dragStart: Double?

    var body: some View {
        ScrollView(.horizontal) {
            content()
                .containerRelativeFrame(.horizontal, alignment: .center) { size, _ in
                    max(110, duration * scale + 14) + size
                }
        }
        .contentMargins(.horizontal, 0)
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1)
                    .frame(width: 8, height: 6)
                    .frame(width: 27, height: 37, alignment: .bottom)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 1).onChanged { value in
                        if dragStart == nil { dragStart = time }
                        seek((dragStart ?? time) + value.translation.width / scale, false)
                    }.onEnded { value in
                        seek((dragStart ?? time) + value.translation.width / scale, false)
                        dragStart = nil
                    })
                    .accessibilityLabel("Перетащить курсор")
                Rectangle().frame(width: playheadWidth).allowsHitTesting(false)
            }.foregroundStyle(editorInk)
        }
        .scrollPosition($scroll)
        .onAppear { scroll.scrollTo(x: time * scale) }
        .onDisappear { cursorX = nil }
        .onScrollPhaseChange { _, phase, context in
            let wasTracking = tracking
            tracking = !trimming && (phase == .interacting || phase == .decelerating)
            if wasTracking && !tracking && !trimming {
                let offset = context.geometry.contentOffset.x + context.geometry.contentInsets.leading
                cursorX = offset
                seek(offset / scale, false)
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.x + geometry.contentInsets.leading
        } action: { _, offset in
            cursorX = offset
            if tracking && !trimming { seek(offset / scale, false) }
        }
        .onChange(of: time) { _, time in
            if !tracking || trimming { scroll.scrollTo(x: time * scale) }
        }
        .onChange(of: scale) { _, scale in
            if !tracking || trimming { scroll.scrollTo(x: time * scale) }
        }
    }
}

private enum TitleStudioTab: String, CaseIterable {
    case templates = "Шаблоны", fonts = "Шрифты", style = "Стили", effects = "Эффекты", animation = "Анимации"
    case bubbles = "Пузырьки", presets = "Пресеты"
}

private struct TitleStudioRequest: Identifiable {
    let id = UUID()
    let caption: Caption
    let tab: TitleStudioTab
}

private struct TitleStudio: View {
    let clip: Clip?
    let directory: URL
    let delete: (() -> Void)?
    let applyToSubtitles: (Caption) -> Void
    let save: (Caption) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Caption
    @State private var tab: TitleStudioTab
    @State private var lastPreset: CaptionPreset?
    @State private var query = ""
    @State private var category: String?
    @State private var favoritesOnly = false
    @State private var phase: TextAnimationPhase = .enter
    @AppStorage("title-material-favorites") private var favoriteIDs = ""
    @FocusState private var typing: Bool
    @State private var emptyText = false
    @State private var confirmingDelete = false

    init(request: TitleStudioRequest, clip: Clip?, directory: URL, delete: (() -> Void)?,
         applyToSubtitles: @escaping (Caption) -> Void, save: @escaping (Caption) -> Void) {
        self.clip = clip
        self.directory = directory
        self.delete = delete
        self.applyToSubtitles = applyToSubtitles
        self.save = save
        _draft = State(initialValue: request.caption)
        _tab = State(initialValue: request.tab)
    }

    var body: some View {
        VStack(spacing: 0) {
            entry.padding(.horizontal, 12).padding(.top, 16).padding(.bottom, 10)
            if emptyText {
                Text("Введите текст, чтобы сохранить титр.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 15).padding(.bottom, 6)
            }
            sample.padding(.horizontal, 12).padding(.bottom, 6).allowsHitTesting(false)
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(TitleStudioTab.allCases, id: \.self) { item in
                        Button {
                            tab = item
                            query = ""
                            category = nil
                        } label: {
                            Text(item.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(tab == item ? .black : .secondary)
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .background(tab == item ? accent : .clear, in: Capsule())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(tab == item ? .isSelected : [])
                    }
                }.padding(.horizontal, 12).padding(.vertical, 8)
            }.scrollIndicators(.hidden)
            Divider()
            ScrollView {
                tabContent.padding(14)
            }.scrollDismissesKeyboard(.interactively)
        }.background(surface)
            .presentationDetents([.fraction(0.62), .large])
            .presentationDragIndicator(.visible)
            .onChange(of: draft.text) { _, value in
                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { emptyText = false }
            }
            .confirmationDialog("Удалить этот титр?", isPresented: $confirmingDelete) {
                Button("Удалить текст", role: .destructive) { delete?() }
                Button("Отмена", role: .cancel) {}
            }
    }

    @ViewBuilder private var entry: some View {
        HStack(spacing: 9) {
            Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 38, height: 42) }
                .buttonStyle(.plain).accessibilityLabel("Отменить правки текста")
            ZStack(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text(ExpandedTitleCatalog.template(for: draft)?.primaryLabel ?? "Введите текст")
                        .foregroundStyle(.secondary).padding(.horizontal, 9).padding(.top, 12)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $draft.text)
                    .font(.body).focused($typing)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .accessibilityLabel(ExpandedTitleCatalog.template(for: draft)?.primaryLabel ?? "Текст титра")
            }.frame(height: 52)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            if delete != nil {
                Button { confirmingDelete = true } label: { Image(systemName: "trash").frame(width: 38, height: 44) }
                    .buttonStyle(.plain).accessibilityLabel("Удалить текст")
            }
            Button {
                guard !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    emptyText = true
                    typing = true
                    return
                }
                typing = false
                save(draft)
            } label: {
                Image(systemName: "checkmark").font(.body.bold())
                    .frame(width: 46, height: 46).foregroundStyle(.black)
                    .background(accent, in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("Сохранить текст")
        }
        if let template = ExpandedTitleCatalog.template(for: draft), !template.fields.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(template.primaryLabel).font(.caption.weight(.medium))
                    ForEach(template.fields) { field in
                        TextField(field.label, text: Binding(
                            get: { draft.titleField(field, in: template) },
                            set: { draft.setTitleField($0, field: field, in: template) }
                        ), axis: .vertical)
                        .accessibilityLabel(field.label)
                        .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .frame(height: min(112, CGFloat(template.fields.count) * 42 + 20))
        }

    }

    private var sample: some View {
        ZStack {
            Thumbnail(clip: clip, directory: directory)
            Color.black.opacity(0.52)
            TimelineView(.animation(paused: tab != .animation)) { context in
                let age = tab == .animation ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) : 1
                let motion = draft.appearance(elapsed: age, duration: 1.6)
                renderedSample(draft, height: 85, motion: motion)
                    .mask(alignment: .leading) { GeometryReader { proxy in Rectangle().frame(width: proxy.size.width * motion.reveal) } }
                    .scaleEffect(motion.scale)
                    .rotationEffect(.degrees(motion.degrees))
                    .offset(x: motion.x * 240, y: -motion.offset * 100)
                    .opacity(motion.opacity * (draft.titleOpacity ?? 1))
            }.padding(.horizontal, 12)
        }.frame(height: 110).clipShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityLabel("Предпросмотр текста")
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .templates:
            catalogFilters(["С подстрочником", "Анимированные"])
            LazyVGrid(columns: columns(4), spacing: 7) {
                card("По умолчанию", selected: draft.titleTemplateID == nil) { draft.selectTitleTemplate(nil) } preview: {
                    Image(systemName: "minus.circle")
                }
                ForEach(ExpandedTitleCatalog.templates.filter(templateVisible)) { material in
                    varPreviewCard(material)
                }
            }
        case .fonts:
            catalogFilters(CatalogFont.Script.allCases.map(\.title))
            LazyVGrid(columns: columns(3), spacing: 7) {
                if visible("Системный", id: "font-system") && category == nil {
                    card("Системный", selected: draft.fontFamily == nil) { draft.fontFamily = nil } preview: { Text(sampleText) }
                        .contextMenu { favoriteAction("font-system") }
                }
                ForEach(CatalogFont.allCases.filter(fontVisible)) { face in
                    let id = "font-" + face.id
                    card(face.title, selected: face == draft.fontFamily) { draft.fontFamily = face } preview: {
                        Text(fontSample(for: face)).font(face.font(size: 23, weight: draft.weight ?? .regular).map { Font($0) } ?? .system(size: 23))
                            .lineLimit(1).minimumScaleFactor(0.35)
                    }.contextMenu { favoriteAction(id) }
                }
            }
        case .style:
            styleControls
        case .effects:
            catalogFilters(["Контуры и тени", "Плашки и фактуры", "Свет и металл"])
            LazyVGrid(columns: columns(4), spacing: 7) {
                card("Нет", selected: draft.titleMaterialID == nil && (draft.titleEffect ?? .none) == .none) {
                    draft.titleMaterialID = nil
                    draft.titleEffect = CaptionEffect.none
                } preview: { Image(systemName: "minus.circle") }
                ForEach(ExpandedTitleCatalog.effects.filter { visible($0.title, id: $0.id) && (category == nil || category == $0.category) }) { material in
                    treatmentCard(material, bubble: false)
                }
            }
        case .animation:
            Picker("Фаза", selection: $phase) {
                ForEach(TextAnimationPhase.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if phase == .enter {
                studioSlider("Длительность ввода, с", value: Binding(get: { draft.titleEntranceDuration ?? 0.42 }, set: { draft.titleEntranceDuration = $0 }), range: 0.1...2)
            } else if phase == .exit {
                studioSlider("Длительность вывода, с", value: Binding(get: { draft.titleExitDuration ?? 0.32 }, set: { draft.titleExitDuration = $0 }), range: 0.1...2)
            } else {
                studioSlider("Темп цикла", value: Binding(get: { draft.titleLoopTempo ?? 1 }, set: { draft.titleLoopTempo = $0 }), range: 0.25...3)
            }
            catalogFilters([])
            LazyVGrid(columns: columns(4), spacing: 7) {
                card("Нет", selected: animationID == nil || animationID == "") { selectAnimation("") } preview: {
                    Image(systemName: "minus.circle")
                }
                ForEach(TitleMotionPreset.materials(phase).filter { visible($0.title, id: $0.id) }) { material in
                    card(material.title, selected: animationID == material.id) { selectAnimation(material.id) } preview: {
                        TimelineView(.animation(minimumInterval: 0.083)) { context in
                            let time = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.5) / 1.5
                            let motion = phase == .loop ? material.loop(time) : material.motion(phase == .exit ? 1 - time : time)
                            renderedSample(draft, height: 31, motion: motion)
                                .mask(alignment: .leading) { GeometryReader { proxy in Rectangle().frame(width: proxy.size.width * motion.reveal) } }
                                .rotationEffect(.degrees(motion.degrees)).scaleEffect(motion.scale)
                                .opacity(motion.opacity).offset(x: motion.x * 52, y: -motion.offset * 60)
                        }.clipped()
                    }.contextMenu { favoriteAction(material.id) }
                }
            }
        case .bubbles:
            LazyVGrid(columns: columns(4), spacing: 7) {
                card("Нет", selected: draft.titleBubbleID == nil) { draft.titleBubbleID = nil } preview: { Image(systemName: "minus.circle") }
                ForEach(ExpandedTitleCatalog.bubbles) { treatmentCard($0, bubble: true) }
            }
        case .presets:
            LazyVGrid(columns: columns(4), spacing: 7) {
                ForEach(CaptionPreset.allCases, id: \.self) { preset in
                    card(preset.title, selected: lastPreset == preset) {
                        preset.apply(to: &draft)
                        lastPreset = preset
                    } preview: { renderedSample(presetPreview(preset), height: 37) }
                }
            }
        }
    }

    private func columns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 32), spacing: 7), count: count)
    }

    private var sampleText: String { draft.text.isEmpty ? "Аа Aa" : draft.text }
    private var favorites: Set<String> { Set(favoriteIDs.split(separator: "|").map(String.init)) }
    private var animationID: String? {
        switch phase {
        case .enter: draft.titleEntranceID
        case .exit: draft.titleExitID
        case .loop: draft.titleLoopID
        }
    }

    private func selectAnimation(_ value: String) {
        switch phase {
        case .enter: draft.titleEntranceID = value
        case .exit: draft.titleExitID = value
        case .loop: draft.titleLoopID = value
        }
    }

    private func visible(_ name: String, id: String) -> Bool {
        (query.isEmpty || name.localizedCaseInsensitiveContains(query)) && (!favoritesOnly || favorites.contains(id))
    }

    private func fontVisible(_ face: CatalogFont) -> Bool {
        face.matches(query.trimmingCharacters(in: .whitespacesAndNewlines)) &&
            (!favoritesOnly || favorites.contains("font-" + face.id)) &&
            (category == nil || face.scripts.contains { $0.title == category })
    }

    private func fontSample(for face: CatalogFont) -> String {
        if draft.text.isEmpty, let script = face.scripts.first(where: { $0.title == category }) {
            return script.sample
        }
        return sampleText
    }

    private func templateVisible(_ material: TitleTemplateMaterial) -> Bool {
        visible(material.title, id: material.id) && (category != "С подстрочником" || !material.fields.isEmpty) &&
            (category != "Анимированные" || material.entrance != nil)
    }

    private func catalogFilters(_ categories: [String]) -> some View {
        HStack {
            TextField("Поиск", text: $query).textFieldStyle(.roundedBorder)
            if !categories.isEmpty {
                Menu(category ?? "Все") {
                    Button("Все") { category = nil }
                    ForEach(categories, id: \.self) { name in Button(name) { category = name } }
                }
            }
            Button { favoritesOnly.toggle() } label: {
                Image(systemName: favoritesOnly ? "star.fill" : "star")
            }.accessibilityLabel("Избранное")
        }.padding(.bottom, 8)
    }

    private func favoriteAction(_ id: String) -> some View {
        Button(favorites.contains(id) ? "Убрать из избранного" : "В избранное") {
            var updated = favorites
            if updated.contains(id) { updated.remove(id) } else { updated.insert(id) }
            favoriteIDs = updated.sorted().joined(separator: "|")
        }
    }

    private func varPreviewCard(_ material: TitleTemplateMaterial) -> some View {
        var preview = draft
        material.apply(to: &preview)
        if draft.titleTemplateID != material.id {
            for field in material.fields where preview.titleField(field, in: material).isEmpty {
                preview.setTitleField(field.label, field: field, in: material)
            }
        }
        return card(material.title, selected: draft.titleTemplateID == material.id) {
            material.apply(to: &draft)
        } preview: { renderedSample(preview, height: 37) }
            .contextMenu { favoriteAction(material.id) }
    }

    private func treatmentCard(_ material: TitleTreatment, bubble: Bool) -> some View {
        var preview = draft
        if bubble { preview.titleBubbleID = material.id }
        else { preview.titleMaterialID = material.id }
        return card(material.title, selected: (bubble ? draft.titleBubbleID : draft.titleMaterialID) == material.id) {
            if bubble { draft.titleBubbleID = material.id }
            else { draft.titleMaterialID = material.id }
        } preview: { renderedSample(preview, height: 37) }
            .contextMenu { favoriteAction(material.id) }
    }

    private func renderedSample(_ caption: Caption, height: CGFloat, motion: TextMotion = TextMotion()) -> some View {
        var sample = caption
        if sample.text.isEmpty { sample.text = "Аа Aa" }
        let bitmap = TitleArtwork.image(sample, canvas: CGSize(width: 420, height: 250))
        return Image(uiImage: TitleArtwork.animated(bitmap, motion: motion)).resizable().scaledToFit().frame(maxHeight: height)
    }

    private var styleControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(CaptionColor.allCases, id: \.self) { choice in
                        Button { draft.palette = choice } label: {
                            Circle().fill(color(choice)).frame(width: 29, height: 29)
                                .padding(3).overlay {
                                    Circle().strokeBorder((draft.palette ?? .white) == choice ? accent : .clear, lineWidth: 2)
                                }
                        }.buttonStyle(.plain).accessibilityLabel(choice.rawValue)
                    }
                }.padding(3)
            }.scrollIndicators(.hidden)
            studioSlider("Размер", value: $draft.size, range: 24...110)
            studioSlider("Обводка", value: $draft.outline, range: 0...10)
            studioSlider("Прозрачность", value: Binding(get: { draft.titleOpacity ?? 1 }, set: { draft.titleOpacity = $0 }), range: 0...1)
            Picker("Начертание", selection: Binding(get: { draft.weight ?? .semibold }, set: { draft.weight = $0 })) {
                ForEach(CaptionWeight.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if draft.placement == nil || draft.words != nil {
                Toggle("Подсветка слов", isOn: Binding(get: { draft.highlightedWords == true }, set: { draft.highlightedWords = $0 }))
                    .disabled(draft.words?.isEmpty != false)
                Button("Применить ко всем субтитрам") { applyToSubtitles(draft) }.buttonStyle(.bordered)
            }
            Toggle("Фон под текстом", isOn: Binding(get: { draft.backdrop == true }, set: { draft.backdrop = $0 }))
        }
    }

    private func studioSlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        let percentage = sliderPercentage(value.wrappedValue, in: range)
        return VStack(spacing: 4) {
            LabeledContent(label, value: percentage).monospacedDigit()
            Slider(value: value, in: range).accessibilityLabel(label).accessibilityValue(percentage)
        }
    }

    private func card<Preview: View>(_ title: String, selected: Bool, action: @escaping () -> Void,
                                     @ViewBuilder preview: () -> Preview) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                preview().frame(height: 40)
                Text(title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }.frame(maxWidth: .infinity, minHeight: 75)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? accent : .white.opacity(0.08), lineWidth: 1.5) }
        }.buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func presetPreview(_ preset: CaptionPreset) -> Caption {
        var result = draft
        preset.apply(to: &result)
        return result
    }

    private func color(_ choice: CaptionColor) -> Color {
        switch choice {
        case .white: .white
        case .yellow: .yellow
        case .lime: accent
        case .pink: .pink
        case .blue: .cyan
        }
    }
}

private struct ComparisonPlayback: View {
    let project: EditProject
    let directory: URL
    let profile: OutputProfile
    let time: Double
    var clip: Clip? = nil
    var renderedExport: URL? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()
    @State private var originalPlayer = AVPlayer()
    @State private var issue: String?
    @State private var renderSize: CGSize?
    @State private var split = ComparisonSplit()
    @State private var position = 0.5
    @State private var playing = false
    @State private var playbackObservation: NSKeyValueObservation?
    @State private var itemObservation: NSKeyValueObservation?
    @State private var originalObservation: NSKeyValueObservation?
    @State private var failureObservation: NSObjectProtocol?
    @State private var poster: CGImage?
    @State private var displaying = false

    private var clipOffset: Double? { clip.flatMap { project.offset(of: $0.id) } }
    private var end: Double {
        guard let clip, let clipOffset else { return project.duration }
        return min(project.duration, clipOffset + clip.length)
    }
    private var start: Double {
        let beginning = clipOffset ?? 0
        return time >= beginning && time < end - 0.15 ? time : beginning
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let issue {
                    Text(issue).foregroundStyle(.secondary)
                } else if let renderSize {
                    comparisonSurface(renderSize)
                    Button(playing ? "Пауза" : "Воспроизвести") {
                        if playing {
                            player.pause()
                            originalPlayer.pause()
                        }
                        else { play(restart: player.currentTime().seconds >= end - 0.05) }
                    }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                } else {
                    ProgressView("Подготовка сравнения")
                }
            }.padding(16).navigationTitle("Сравнение в движении")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }.task {
            do {
                if let renderedExport {
                    try await openRenderedExport(renderedExport)
                    return
                }
                let baseline = try await RenderPlan.make(project, media: directory, profile: .compact, preview: true)
                let generator = AVAssetImageGenerator(asset: baseline.asset)
                generator.videoComposition = baseline.video
                generator.maximumSize = CGSize(width: 720, height: 720)
                poster = (try? await generator.image(at: timelineTime(start)))?.image
                let plan = try await RenderPlan.make(project, media: directory, comparison: true,
                                                     profile: profile, preview: true, comparisonSplit: split)
                let activeLayers = plan.video.instructions.compactMap { $0 as? FrameInstruction }.flatMap(\.layers)
                guard activeLayers.contains(where: {
                    (clip == nil || $0.clip.id == clip?.id) && $0.aiModel != nil && $0.aiStrength > 0
                }) else {
                    issue = "К этому видео ИИ не применяется. Проверьте статус модели, силу эффекта и профиль экспорта SDR 2K или 4K."
                    return
                }
                let item = plan.playerItem()
                item.forwardPlaybackEndTime = timelineTime(end)
                install(item, size: plan.video.renderSize)
            } catch { issue = error.localizedDescription }
        }
        .onDisappear {
            playbackObservation = nil
            itemObservation = nil
            originalObservation = nil
            if let failureObservation { NotificationCenter.default.removeObserver(failureObservation) }
            player.pause()
            originalPlayer.pause()
        }
    }

    private func openRenderedExport(_ url: URL) async throws {
        var original = project
        original.aiModel = .off
        for index in original.primary.indices { original.primary[index].aiModelOverride = .off }
        for index in original.overlays.indices { original.overlays[index].aiModelOverride = .off }
        let baseline = try await RenderPlan.make(original, media: directory, profile: profile)
        let before = baseline.playerItem()
        before.forwardPlaybackEndTime = timelineTime(end)
        originalPlayer.isMuted = true
        originalPlayer.automaticallyWaitsToMinimizeStalling = false
        player.automaticallyWaitsToMinimizeStalling = false
        originalObservation = before.observe(\.status, options: [.new]) { item, _ in
            let status = item.status
            let failure = item.error?.localizedDescription
            DispatchQueue.main.async {
                if status == .readyToPlay && player.currentItem?.status == .readyToPlay { play(restart: true) }
                if status == .failed { issue = failure ?? "Не удалось открыть исходное видео." }
            }
        }
        originalPlayer.replaceCurrentItem(with: before)
        install(AVPlayerItem(url: url), size: baseline.video.renderSize)
    }

    private func install(_ item: AVPlayerItem, size: CGSize) {
        playbackObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { player, _ in
            let active = player.timeControlStatus != .paused
            DispatchQueue.main.async {
                playing = active
                if !active { originalPlayer.pause() }
            }
        }
        renderSize = size
        itemObservation = item.observe(\.status, options: [.new]) { item, _ in
            let status = item.status
            let failure = item.error?.localizedDescription
            DispatchQueue.main.async {
                if status == .readyToPlay { play(restart: true) }
                if status == .failed { issue = failure ?? "Не удалось открыть сравнение." }
            }
        }
        failureObservation = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { notification in
            let failure = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            DispatchQueue.main.async { issue = failure?.localizedDescription ?? "Не удалось воспроизвести сравнение." }
        }
        player.replaceCurrentItem(with: item)
    }

    private func comparisonSurface(_ renderSize: CGSize) -> some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / renderSize.width, proxy.size.height / renderSize.height)
            let canvas = project.canvasSize
            let fit = min(renderSize.width / canvas.width, renderSize.height / canvas.height) * scale
            let width = canvas.width * fit
            let height = canvas.height * fit
            ZStack {
                PlayerSurface(player: player, ready: { displaying = true })
                if renderedExport != nil {
                    let boundary = (proxy.size.width - width) / 2 + width * position
                    PlayerSurface(player: originalPlayer)
                        .mask(alignment: .leading) { Rectangle().frame(width: max(0, boundary)) }
                }
                if !displaying {
                    if let poster {
                        Image(uiImage: UIImage(cgImage: poster)).resizable().scaledToFit()
                            .frame(width: width, height: height)
                    }
                    ProgressView(renderedExport == nil ? "Обработка первого кадра" : "Открываем готовое видео").padding(12)
                        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8))
                }
                ZStack {
                    HStack {
                        Text("До")
                        Spacer()
                        Text("После")
                    }.font(.caption.bold()).padding(8)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .shadow(radius: 3)
                        .allowsHitTesting(false)
                    Rectangle().fill(.white).frame(width: 2)
                        .overlay {
                            Image(systemName: "arrow.left.and.right")
                                .font(.caption.bold()).foregroundStyle(.black)
                                .frame(width: 40, height: 40).background(.white, in: Capsule())
                        }.position(x: width * position, y: height / 2)
                }.frame(width: width, height: height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { setPosition($0.location.x / max(1, width)) }
                        .onEnded { _ in refreshPausedFrame() })
                    .accessibilityLabel("Граница сравнения")
                    .accessibilityValue(position.formatted(.percent.precision(.fractionLength(0))))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: setPosition(position + 0.1)
                        case .decrement: setPosition(position - 0.1)
                        @unknown default: return
                        }
                        refreshPausedFrame()
                    }
            }.background(.black)
        }
    }

    private func setPosition(_ fraction: Double) {
        split.position = fraction
        position = split.position
    }

    private func refreshPausedFrame() {
        guard renderedExport == nil, player.timeControlStatus == .paused, let item = player.currentItem,
              let composition = item.videoComposition?.mutableCopy() as? AVMutableVideoComposition else { return }
        item.videoComposition = composition
    }

    private func play(restart: Bool) {
        if renderedExport != nil {
            guard player.currentItem?.status == .readyToPlay,
                  originalPlayer.currentItem?.status == .readyToPlay else { return }
            do { try EditorAudioPlayback.configure() }
            catch { issue = error.localizedDescription; return }
            let position = restart ? timelineTime(start) : player.currentTime()
            let clock = CMClockGetHostTimeClock()
            let launch = CMTimeAdd(CMClockGetTime(clock), timelineTime(0.15))
            player.setRate(1, time: position, atHostTime: launch)
            originalPlayer.setRate(1, time: position, atHostTime: launch)
            return
        }
        if restart { player.seek(to: timelineTime(start), toleranceBefore: .zero, toleranceAfter: .zero) }
        do { try EditorAudioPlayback.play(player) }
        catch { issue = error.localizedDescription }
    }
}

private struct TrackingPicker: View {
    let clip: Clip
    let url: URL
    let apply: (CGRect) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    @State private var failure: String?
    @State private var box = CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4)

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let image {
                    GeometryReader { proxy in
                        let scale = min(proxy.size.width / CGFloat(image.width), proxy.size.height / CGFloat(image.height))
                        let view = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: UIImage(cgImage: image)).resizable().frame(width: view.width, height: view.height)
                            Rectangle().strokeBorder(accent, lineWidth: 3)
                                .frame(width: box.width * view.width, height: box.height * view.height)
                                .offset(x: box.minX * view.width, y: box.minY * view.height)
                                .allowsHitTesting(false)
                        }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 3).onChanged {
                            let x1 = max(0, min(1, $0.startLocation.x / view.width))
                            let y1 = max(0, min(1, $0.startLocation.y / view.height))
                            let x2 = max(0, min(1, $0.location.x / view.width))
                            let y2 = max(0, min(1, $0.location.y / view.height))
                            box = CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x1 - x2), height: abs(y1 - y2))
                        }).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    Text("Обведите объект на первом кадре клипа.").font(.footnote).foregroundStyle(.secondary)
                    Button("Начать трекинг") {
                        apply(CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
                    }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                        .disabled(box.width < 0.04 || box.height < 0.04)
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                } else { ProgressView("Подготовка кадра") }
            }.padding(16).navigationTitle("Трекинг объекта").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } } }
        }.task {
            do { image = try await MotionAnalysis.image(clip, url: url, at: clip.sourceStart) }
            catch { failure = error.localizedDescription }
        }
    }
}

@MainActor
private final class EffectPreviewPool: ObservableObject {
    private final class Slot {
        let player = AVQueuePlayer()
        var looper: AVPlayerLooper?
        var effect: VideoEffect?

        func stop() {
            player.pause()
            looper?.disableLooping()
            looper = nil
            player.removeAllItems()
            effect = nil
        }
    }

    @Published private(set) var players: [VideoEffect: AVQueuePlayer] = [:]
    private let slots = (0..<4).map { _ in Slot() }

    func show(_ effects: [VideoEffect]) {
        guard !effects.isEmpty || !players.isEmpty else { return }
        for slot in slots {
            if let effect = slot.effect, !effects.contains(effect) { slot.stop() }
        }
        for effect in effects.prefix(slots.count) where !slots.contains(where: { $0.effect == effect }) {
            guard let url = effect.previewURL(extension: "mp4"),
                  let slot = slots.first(where: { $0.effect == nil }) else { continue }
            slot.effect = effect
            slot.player.isMuted = true
            slot.looper = AVPlayerLooper(player: slot.player, templateItem: AVPlayerItem(url: url))
            slot.player.play()
        }
        players = Dictionary(uniqueKeysWithValues: slots.compactMap { slot in
            slot.effect.map { ($0, slot.player) }
        })
    }
}

private struct EffectPreviewStrip<Clear: View>: View {
    let selection: VideoEffect?
    let choose: (VideoEffect) -> Void
    @ViewBuilder let clear: () -> Clear

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var pool = EffectPreviewPool()
    @State private var frames: [VideoEffect: CGRect] = [:]
    @State private var viewport = CGRect.zero

    private struct Visibility: Equatable {
        let viewport: CGRect
        let frames: [VideoEffect: CGRect]
        let active: Bool

        var candidates: [VideoEffect] {
            guard active, !viewport.isEmpty else { return [] }
            return frames.filter { _, frame in
                frame.width > 0 && frame.intersection(viewport).width >= frame.width * 0.6
            }.sorted { $0.value.minX < $1.value.minX }.map(\.key)
        }
    }

    var body: some View {
        let visibility = Visibility(viewport: viewport, frames: frames, active: scenePhase == .active && !reduceMotion)
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    clear()
                    ForEach(VideoEffect.allCases) { effect in
                        Button { choose(effect) } label: {
                            VStack(spacing: 3) {
                                EffectPreviewTile(effect: effect, player: pool.players[effect])
                                Text(effect.title).font(.caption2.weight(.semibold))
                                    .lineLimit(1).minimumScaleFactor(0.74)
                            }
                            .padding(4).frame(width: 92, height: 65)
                            .background(effect == selection ? accent.opacity(0.26) : .white.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(effect == selection ? .isSelected : [])
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames[effect] = $0 }
                        .onDisappear { frames.removeValue(forKey: effect) }
                        .id(effect)
                    }
                }.padding(.horizontal, 4)
            }
            .scrollIndicators(.hidden)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { viewport = $0 }
            .task(id: visibility) {
                guard !Task.isCancelled else { return }
                pool.show([])
                let candidates = visibility.candidates
                guard !candidates.isEmpty else { return }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                guard !Task.isCancelled else { return }
                pool.show(candidates)
            }
            .onDisappear { pool.show([]) }
            #if DEBUG
            .task {
                guard ProcessInfo.processInfo.arguments.contains("--effect-preview-demo") else { return }
                do {
                    for effect in [VideoEffect.chromatic, .scanlines, .halftone] {
                        try await Task.sleep(for: .seconds(2))
                        withAnimation { reader.scrollTo(effect, anchor: .center) }
                    }
                    try await Task.sleep(for: .seconds(2))
                    try "PASS".write(to: URL.documentsDirectory.appendingPathComponent("EffectPreviewDemo.txt"),
                                     atomically: true, encoding: .utf8)
                } catch { return }
            }
            #endif
        }
    }
}

private struct EffectPreviewTile: View {
    let effect: VideoEffect
    let player: AVQueuePlayer?
    @State private var poster: UIImage?

    var body: some View {
        ZStack {
            if let player {
                EffectPreviewPlayback(player: player) { posterImage }.id(ObjectIdentifier(player))
            }
            else { posterImage }
        }
        .frame(width: 84, height: 41)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
        .task(id: effect) {
            poster = effect.previewURL(extension: "jpg").flatMap { UIImage(contentsOfFile: $0.path) }
        }
    }

    @ViewBuilder private var posterImage: some View {
        if let poster { Image(uiImage: poster).resizable() }
        else { MaterialThumbnail(sample: .effect(effect)) }
    }

    private struct EffectPreviewPlayback<Poster: View>: View {
        let player: AVQueuePlayer
        @ViewBuilder let poster: () -> Poster
        @State private var ready = false
        var body: some View {
            PlayerSurface(player: player, ready: { ready = true })
                .overlay { if !ready { poster() } }
        }
    }
}

private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    var ready: (() -> Void)? = nil

    final class Coordinator {
        var observation: NSKeyValueObservation?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        let layer = view.layer as? AVPlayerLayer
        layer?.player = player
        layer?.videoGravity = .resizeAspect
        if let ready, let layer {
            context.coordinator.observation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { layer, _ in
                if layer.isReadyForDisplay { DispatchQueue.main.async { ready() } }
            }
        }
        return view
    }

    func updateUIView(_ uiView: Surface, context: Context) {}
}
