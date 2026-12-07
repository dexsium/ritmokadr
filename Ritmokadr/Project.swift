import AVFoundation
import Combine
import Foundation

enum Canvas: String, Codable, CaseIterable {
    case portrait = "9:16", landscape = "16:9", square = "1:1"

    var size: CGSize {
        switch self {
        case .portrait: CGSize(width: 1080, height: 1920)
        case .landscape: CGSize(width: 1920, height: 1080)
        case .square: CGSize(width: 1080, height: 1080)
        }
    }
}

enum MediaKind: String, Codable {
    case video, image, audio
}

struct MotionKey: Codable, Equatable, Identifiable {
    var id = UUID()
    var sourceTime: Double
    var x: Double
    var y: Double
    var zoom: Double
    var opacity: Double
}

// 240,000 ticks represent whole frames at all four supported export rates.
let timelineScale: CMTimeScale = 240_000
func timelineTime(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: timelineScale)
}

struct Clip: Identifiable, Codable, Equatable {
    var id = UUID()
    var file: String
    var name: String
    var kind: MediaKind
    var sourceLength: Double
    var sourceStart = 0.0
    var sourceEnd: Double
    var position = 0.0
    var speed = 1.0
    var gain = 1.0
    var fade = 0.0
    var zoom = 1.0
    var x = 0.0
    var y = 0.0
    var rotation = 0.0
    var opacity = 1.0
    var enhancement = 0.0
    var exposure: Double?
    var contrast: Double?
    var saturation: Double?
    var aiStrength: Double?
    var sourceFPS: Float?
    var isDialogue: Bool?
    var motion: [MotionKey]?
    var length: Double { (sourceEnd - sourceStart) / speed }

    func motion(at time: Double) -> MotionKey {
        let fallback = MotionKey(sourceTime: time, x: x, y: y, zoom: zoom, opacity: opacity)
        guard let motion, let first = motion.first, let last = motion.last else { return fallback }
        if time <= first.sourceTime { return first }
        guard let index = motion.firstIndex(where: { $0.sourceTime > time }), index > 0 else { return last }
        let left = motion[index - 1]
        let right = motion[index]
        let weight = (time - left.sourceTime) / (right.sourceTime - left.sourceTime)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * weight }
        return MotionKey(sourceTime: time, x: mix(left.x, right.x), y: mix(left.y, right.y),
                         zoom: mix(left.zoom, right.zoom), opacity: mix(left.opacity, right.opacity))
    }
}

struct Caption: Identifiable, Codable, Equatable {
    var id = UUID()
    var clipID: UUID
    var text: String
    var start: Double
    var end: Double
    var size = 58.0
    var outline = 4.0
    var height = 0.18
    var serif = false
    var palette: CaptionColor?
    var weight: CaptionWeight?
    var backdrop: Bool?
    var alignment: CaptionAlignment?
}

enum CaptionColor: String, Codable, CaseIterable {
    case white = "Белый", yellow = "Жёлтый", lime = "Лайм", pink = "Розовый", blue = "Голубой"
}

enum CaptionWeight: String, Codable, CaseIterable {
    case regular = "Обычное", semibold = "Полужирное", bold = "Жирное"
}

enum CaptionAlignment: String, Codable, CaseIterable {
    case left = "Слева", center = "По центру", right = "Справа"
}

struct Marker: Identifiable, Codable, Equatable {
    var id = UUID()
    var time: Double
    var detected = false
}

struct EditProject: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = "Новый проект"
    var modified = Date()
    var canvas: Canvas = .portrait
    var fps = 30
    var preserveSourceFPS: Bool?
    var exportProfile: OutputProfile?
    var exportBitrate: Double?
    var resumeTime: Double?
    var projectAI: Double?
    var duckMusic: Bool?
    var primary: [Clip] = []
    var overlays: [Clip] = []
    var audio: [Clip] = []
    var captions: [Caption] = []
    var markers: [Marker] = []

    var duration: Double { primary.reduce(0) { $0 + $1.length } }

    func offset(of id: UUID) -> Double? {
        guard let index = primary.firstIndex(where: { $0.id == id }) else { return nil }
        return primary.prefix(index).reduce(0) { $0 + $1.length }
    }

    mutating func split(_ id: UUID, at time: Double) {
        guard let i = primary.firstIndex(where: { $0.id == id }),
              let offset = offset(of: id) else { return }
        let cut = primary[i].sourceStart + (time - offset) * primary[i].speed
        guard cut - primary[i].sourceStart >= 0.04, primary[i].sourceEnd - cut >= 0.04 else { return }
        var right = primary[i]
        right.id = UUID()
        right.sourceStart = cut
        primary[i].sourceEnd = cut
        primary.insert(right, at: i + 1)
        let matching = captions.filter { $0.clipID == id }
        captions.removeAll { $0.clipID == id }
        for caption in matching {
            if caption.start < cut {
                var left = caption
                left.end = min(cut, caption.end)
                captions.append(left)
            }
            if caption.end > cut {
                var remainder = caption
                remainder.id = UUID()
                remainder.clipID = right.id
                remainder.start = max(cut, caption.start)
                captions.append(remainder)
            }
        }
    }
}

final class Library: ObservableObject {
    @Published private(set) var projects: [EditProject] = []
    @Published var error: String?
    let root: URL
    let media: URL

    init() {
        root = URL.documentsDirectory.appendingPathComponent("Ritmokadr", isDirectory: true)
        media = root.appendingPathComponent("Media", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where url.pathExtension == "json" {
                do {
                    projects.append(try JSONDecoder().decode(EditProject.self, from: Data(contentsOf: url)))
                } catch {
                    self.error = "Не удалось прочитать черновик \(url.lastPathComponent)."
                }
            }
            projects.sort { $0.modified > $1.modified }
        } catch { self.error = error.localizedDescription }
    }

    private func location(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString + ".json")
    }

    @discardableResult
    func save(_ value: EditProject) -> Bool {
        var project = value
        project.modified = Date()
        do {
            try JSONEncoder().encode(project).write(to: location(project.id), options: .atomic)
            projects.removeAll { $0.id == project.id }
            projects.insert(project, at: 0)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func duplicate(_ value: EditProject) {
        var copy = value
        copy.id = UUID()
        copy.name += " — копия"
        save(copy)
    }

    func delete(_ value: EditProject) {
        do {
            try FileManager.default.removeItem(at: location(value.id))
            projects.removeAll { $0.id == value.id }
        } catch { self.error = error.localizedDescription }
    }
}
