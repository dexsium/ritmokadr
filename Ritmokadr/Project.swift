import AVFoundation
import Combine
import Foundation

enum Canvas: String, Codable, CaseIterable {
    case source = "Как в исходнике", portrait = "9:16", landscape = "16:9", square = "1:1"

    var size: CGSize {
        switch self {
        case .source, .portrait: CGSize(width: 1080, height: 1920)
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
    var rotation: Double?
    var outgoingCurve: MotionCurve?
}

enum MotionCurve: String, Codable, CaseIterable, Identifiable {
    case linear = "Линейная"
    case easeIn = "Плавный старт"
    case easeOut = "Плавный финиш"
    case smooth = "Плавная S-кривая"
    case strong = "Крутая S-кривая"
    case inSine, inQuart, inQuad
    case inOutSine, inOutQuart, inOutQuad, inOutCubic
    case outSine, outQuart, outQuad
    case bounceSoft, bounceMedium, bounceStrong

    static let groups: [(String, [Self])] = [
        ("Плавный старт", [.inSine, .inQuart, .inQuad, .easeIn]),
        ("Плавный старт и финиш", [.inOutSine, .inOutQuart, .inOutQuad, .inOutCubic]),
        ("Плавный финиш", [.outSine, .outQuart, .outQuad, .easeOut]),
        ("Отскок", [.bounceSoft, .bounceMedium, .bounceStrong])
    ]

    var id: Self { self }
    var title: String {
        switch self {
        case .inSine, .inOutSine, .outSine: "Обычный"
        case .inQuart, .inOutQuart, .outQuart: "Плавный"
        case .inQuad, .inOutQuad, .outQuad: "Квадратичный"
        case .easeIn, .inOutCubic, .easeOut: "Кубический"
        case .bounceSoft: "Мягкий"
        case .bounceMedium: "Средний"
        case .bounceStrong: "Сильный"
        default: rawValue
        }
    }

    func progress(_ t: Double) -> Double {
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        return switch self {
        case .linear: t
        case .easeIn: t * t * t
        case .easeOut: 1 - pow(1 - t, 3)
        case .smooth: t * t * (3 - 2 * t)
        case .strong: t * t * t * (10 + t * (-15 + 6 * t))
        case .inSine: 1 - cos(t * .pi / 2)
        case .outSine: sin(t * .pi / 2)
        case .inOutSine: (1 - cos(t * .pi)) / 2
        case .inQuad: t * t
        case .inQuart: pow(t, 4)
        case .outQuad: 1 - pow(1 - t, 2)
        case .outQuart: 1 - pow(1 - t, 4)
        case .inOutQuad: symmetric(t, power: 2)
        case .inOutCubic: symmetric(t, power: 3)
        case .inOutQuart: symmetric(t, power: 4)
        case .bounceSoft: bounce(t, amplitude: 0.08)
        case .bounceMedium: bounce(t, amplitude: 0.17)
        case .bounceStrong: bounce(t, amplitude: 0.30)
        }
    }

    private func symmetric(_ t: Double, power: Double) -> Double {
        t < 0.5 ? pow(2 * t, power) / 2 : 1 - pow(2 * (1 - t), power) / 2
    }

    private func bounce(_ t: Double, amplitude: Double) -> Double {
        let arrival = 0.44
        if t <= arrival {
            let phase = t / arrival
            return phase * phase * (3 - 2 * phase)
        }
        let phase = (t - arrival) / (1 - arrival)
        return 1 + amplitude * pow(1 - phase, 2) * sin(phase * 5 * .pi)
    }

    var reversed: Self {
        switch self {
        case .easeIn: .easeOut
        case .easeOut: .easeIn
        default: self
        }
    }
}

enum MotionProperty: String, Codable, CaseIterable, Identifiable {
    case position, scale, rotation, opacity
    var id: Self { self }
    var title: String {
        switch self {
        case .position: "Позиция"
        case .scale: "Масштаб"
        case .rotation: "Вращение"
        case .opacity: "Непрозрачность"
        }
    }
}

struct MotionCurvePoint: Codable, Equatable {
    var time: Double
    var progress: Double
}

struct MotionInterval: Codable, Equatable {
    var left: UUID
    var right: UUID
    var property: MotionProperty
    var curve: MotionCurve
    var domainStart = 0.0
    var domainEnd = 1.0
    var origin: MotionKey?
    var destination: MotionKey?
    var points: [MotionCurvePoint]?

    func progress(_ t: Double) -> Double {
        guard let points else { return curve.progress(t) }
        return Self.customProgress(t, points: points)
    }

    static func customProgress(_ t: Double, points: [MotionCurvePoint]) -> Double {
        if t <= 0 { return 0 }
        guard t < 1, let index = points.firstIndex(where: { $0.time > t }), index > 0 else { return 1 }
        let left = points[index - 1]
        let right = points[index]
        let phase = (t - left.time) / (right.time - left.time)
        let eased = phase * phase * (3 - 2 * phase)
        return left.progress + (right.progress - left.progress) * eased
    }

    func value(at t: Double, left: Double, right: Double,
               component: (MotionKey) -> Double, bounded: (Double) -> Double, angular: Bool = false) -> Double {
        func delta(_ from: Double, _ to: Double) -> Double {
            let difference = to - from
            return angular ? difference.remainder(dividingBy: 360) : difference
        }
        if let origin, let destination {
            let start = component(origin)
            let difference = delta(start, component(destination))
            func sample(_ phase: Double) -> Double { bounded(start + difference * progress(phase)) }
            let base = sample(domainStart + (domainEnd - domainStart) * t)
            let adjustment = delta(sample(domainStart), left) * (1 - t) + delta(sample(domainEnd), right) * t
            return bounded(base + adjustment)
        }
        return bounded(left + delta(left, right) * progress(t))
    }
}

enum MaskShape: String, Codable, CaseIterable {
    case ellipse = "Эллипс", rectangle = "Прямоугольник", split = "Линия"
}

struct ClipMask: Codable, Equatable {
    var shape: MaskShape = .ellipse
    var width = 0.72
    var height = 0.70
    var feather = 0.05
    var x = 0.0
    var y = 0.0
    var inverted = false
    var angle: Double?
    var blurAmount: Double?
}

enum ClipLook: String, Codable, CaseIterable {
    case original = "Исходный", mono = "Монохром", warm = "Тёплый", cool = "Холодный"
    case vignette = "Виньетка", soft = "Рассеивание", pixel = "Пиксели"
}

enum LayerBlend: String, Codable, CaseIterable {
    case normal = "Обычный", screen = "Экран", multiply = "Умножение", overlay = "Перекрытие"
    case softLight = "Мягкий свет", darken = "Затемнение", lighten = "Осветление"
}

enum ChromaColor: String, Codable, CaseIterable {
    case green = "Зелёный", blue = "Синий"
}

struct MotionSample: Codable, Equatable {
    var time: Double
    var x: Double
    var y: Double
}

struct SpeedCurvePoint: Codable, Equatable {
    var time: Double
    var rate: Double
}

struct SpeedCurve: Codable, Equatable {
    var start: Double
    var middle: Double
    var end: Double
    var middlePosition: Double?
    var customPoints: [SpeedCurvePoint]?
    var sourceWindow: [Double]?

    static let uniform = SpeedCurve(start: 1, middle: 1, end: 1)
    static let ramp = SpeedCurve(start: 0.6, middle: 1, end: 2)
    static let pulse = SpeedCurve(start: 0.8, middle: 2.4, end: 0.8)
    static let hold = SpeedCurve(start: 1.65, middle: 0.45, end: 1.65)
    static let slowdown = SpeedCurve(start: 2, middle: 1, end: 0.6)

    var midpoint: Double { min(0.95, max(0.05, middlePosition ?? 0.5)) }
    var points: [SpeedCurvePoint] {
        customPoints ?? [SpeedCurvePoint(time: 0, rate: start), SpeedCurvePoint(time: midpoint, rate: middle),
                         SpeedCurvePoint(time: 1, rate: end)]
    }

    static func custom(_ rates: [Double]) -> Self {
        var curve = Self.uniform
        curve.customPoints = rates.enumerated().map {
            SpeedCurvePoint(time: Double($0.offset) / Double(max(1, rates.count - 1)), rate: $0.element)
        }
        return curve
    }

    func multiplier(at fraction: Double) -> Double {
        if let customPoints, let first = customPoints.first, let last = customPoints.last {
            if fraction <= first.time { return first.rate }
            guard let index = customPoints.firstIndex(where: { $0.time > fraction }), index > 0 else { return last.rate }
            let left = customPoints[index - 1]
            let right = customPoints[index]
            let phase = (fraction - left.time) / (right.time - left.time)
            let eased = phase * phase * (3 - 2 * phase)
            return left.rate + (right.rate - left.rate) * eased
        }
        return fraction <= midpoint
            ? start + (middle - start) * fraction / midpoint
            : middle + (end - middle) * (fraction - midpoint) / (1 - midpoint)
    }

    func reversed(sourceLength: Double? = nil) -> Self {
        var result = Self(start: end, middle: middle, end: start, middlePosition: middlePosition.map { 1 - $0 })
        result.customPoints = customPoints?.reversed().map { SpeedCurvePoint(time: 1 - $0.time, rate: $0.rate) }
        if let sourceWindow, sourceWindow.count == 2, let sourceLength {
            result.sourceWindow = [sourceLength - sourceWindow[1], sourceLength - sourceWindow[0]]
        }
        return result
    }
}

struct SpeedSegment {
    let start: Double
    let end: Double
    let rate: Double
    var duration: Double { (end - start) / rate }
}

enum EditTemplate: String, Codable, CaseIterable {
    case portrait = "Портретная история", square = "Квадратный коллаж", cinema = "Кинохроника"

    func apply(to project: inout EditProject) {
        switch self {
        case .portrait: project.canvas = .portrait
        case .square: project.canvas = .square
        case .cinema: project.canvas = .landscape
        }
        for index in project.primary.indices {
            let look: ClipLook
            switch self {
            case .portrait: look = .warm
            case .square: look = index.isMultiple(of: 2) ? .original : .cool
            case .cinema: look = .mono
            }
            project.primary[index].look = look
            project.primary[index].lookStrength = 0.65
            project.primary[index].fade = min(0.24, project.primary[index].length * 0.12)
        }
    }
}

struct SavedTemplate: Codable, Identifiable {
    let id: UUID
    let name: String
    let canvas: Canvas
    let look: ClipLook
    let intensity: Double
    let transition: Double

    func apply(to project: inout EditProject) {
        project.canvas = canvas
        for index in project.primary.indices {
            project.primary[index].look = look
            project.primary[index].lookStrength = intensity
            project.primary[index].transition = transition
        }
    }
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
    var speedCurve: SpeedCurve?
    var speedCurveSourceOffset: Double?
    var gain = 1.0
    var fade = 0.0
    var transition: Double?
    var transitionMaterial: CutTransition?
    var transitionToID: UUID?
    var transitionDirection: CutDirection?
    var colorPreset: ColorPreset?
    var colorIntensity: Double?
    var videoEffect: ClipVideoEffect?
    var isTemplatePlaceholder: Bool?
    var zoom = 1.0
    var x = 0.0
    var y = 0.0
    var rotation = 0.0
    var freeRotation: Double?
    var opacity = 1.0
    var enhancement = 0.0
    var exposure: Double?
    var contrast: Double?
    var saturation: Double?
    var whiteTemperature: Double?
    var tint: Double?
    var shadows: Double?
    var highlights: Double?
    var preservePitch: Bool?
    var mask: ClipMask?
    var look: ClipLook?
    var lookStrength: Double?
    var blend: LayerBlend?
    var chromaColor: ChromaColor?
    var chromaStrength: Double?
    var isolatePerson: Bool?
    var stabilization: [MotionSample]?
    var tracking: [MotionSample]?
    var stabilizationStrength: Double?
    var trackingStrength: Double?
    var cleanAudioFile: String?
    var hasSourceAudio: Bool?
    var sourceAudioDetached: Bool?
    var linkedVideoID: UUID?
    var timelineGroupID: UUID?
    var separatedFadeIn: Double?
    var separatedFadeOut: Double?
    var isReversed: Bool?
    var aiStrength: Double?
    var aiModelOverride: UpscaleModel?
    var sourceFPS: Float?
    var sourceFrameSize: CGSize?
    var isDialogue: Bool?
    var motion: [MotionKey]?
    var motionIntervals: [MotionInterval]?
    var linearMotionDefault: Bool? = true
    var speedSegments: [SpeedSegment] {
        guard sourceLength > 0, let speedCurve else {
            return [SpeedSegment(start: sourceStart, end: sourceEnd, rate: speed)]
        }
        if let offset = speedCurveSourceOffset, offset != 0 {
            var reference = self
            reference.speedCurveSourceOffset = nil
            reference.sourceStart -= offset
            reference.sourceEnd -= offset
            return reference.speedSegments.map {
                SpeedSegment(start: $0.start + offset, end: $0.end + offset, rate: $0.rate)
            }
        }
        if let knots = speedCurve.customPoints, knots.count > 1 {
            let window = speedCurve.sourceWindow
            let startTime = window?.first ?? 0
            let span = max(0.001, (window?.last ?? sourceLength) - startTime)
            var times = sourceStart < 0 ? [sourceStart, 0] : [0.0]
            for (left, right) in zip(knots, knots.dropFirst()) {
                let interval = (right.time - left.time) / 6
                for step in 0..<6 {
                    let fraction = left.time + interval * Double(step)
                    let cut = startTime + span * fraction
                    if cut > 0.000001 && cut < sourceLength - 0.000001 { times.append(cut) }
                }
            }
            let windowEnd = startTime + span
            if windowEnd > 0.000001 && windowEnd < sourceLength - 0.000001 { times.append(windowEnd) }
            times.append(sourceLength)
            if sourceEnd > sourceLength { times.append(sourceEnd) }
            return zip(times, times.dropFirst()).compactMap { start, end in
                let visibleStart = max(sourceStart, start)
                let visibleEnd = min(sourceEnd, end)
                guard visibleEnd > visibleStart + 0.000001 else { return nil }
                let fraction = ((start + end) / 2 - startTime) / span
                let rate = max(0.125, min(8, speed * speedCurve.multiplier(at: fraction)))
                return SpeedSegment(start: visibleStart, end: visibleEnd, rate: rate)
            }
        }
        let count = 16
        let cuts = (1..<count).map { sourceLength * Double($0) / Double(count) }
            .filter { $0 > sourceStart && $0 < sourceEnd }
        let points = [sourceStart] + cuts + [sourceEnd]
        return zip(points, points.dropFirst()).map { start, end in
            let cell = floor((start + end) * Double(count) / (2 * sourceLength))
            let rate = speed * speedCurve.multiplier(at: min(1, max(0, (cell + 0.5) / Double(count))))
            return SpeedSegment(start: start, end: end, rate: max(0.125, min(8, rate)))
        }
    }

    var length: Double { speedSegments.reduce(0) { $0 + $1.duration } }

    func elapsed(at sourceTime: Double) -> Double {
        speedSegments.reduce(0) { elapsed, segment in
            elapsed + max(0, min(sourceTime, segment.end) - segment.start) / segment.rate
        }
    }

    func sourceTime(at elapsed: Double) -> Double {
        var remaining = max(0, elapsed)
        for segment in speedSegments {
            if remaining <= segment.duration { return min(segment.end, segment.start + remaining * segment.rate) }
            remaining -= segment.duration
        }
        return sourceEnd
    }

    func trimming(leading: Bool, by delta: Double, position: Double, sequential: Bool,
                  visibleEnd: Double? = nil) -> (clip: Clip, range: ClosedRange<Double>) {
        var source = self
        source.sourceStart = 0
        source.sourceEnd = sourceLength
        let start = source.elapsed(at: sourceStart)
        let end = source.elapsed(at: sourceEnd)
        let minimum = min(0.04, end - start)
        var updated = self
        if leading {
            let lower = sequential ? 0 : max(0, start - position)
            let next = min(end - minimum, max(lower, start + delta))
            updated.sourceStart = source.sourceTime(at: next)
            let offset = source.elapsed(at: updated.sourceStart) - start
            if !sequential { updated.position = max(0, position + offset) }
            return (updated, max(0, position + offset)...(position + length))
        }
        let tail = position + length
        let displayedTail = min(tail, visibleEnd ?? tail)
        if displayedTail < tail && delta >= 0 { return (self, position...displayedTail) }
        let next = min(source.length, max(start + minimum, end + delta + displayedTail - tail))
        updated.sourceEnd = source.sourceTime(at: next)
        return (updated, position...(position + updated.length))
    }

    func correction(_ samples: [MotionSample]?, at time: Double) -> CGPoint {
        guard let samples, let first = samples.first, let last = samples.last else { return .zero }
        if time <= first.time { return CGPoint(x: first.x, y: first.y) }
        if time >= last.time { return CGPoint(x: last.x, y: last.y) }
        guard let index = samples.firstIndex(where: { $0.time >= time }), index > 0 else { return .zero }
        let a = samples[index - 1]
        let b = samples[index]
        let ratio = (time - a.time) / max(0.0001, b.time - a.time)
        return CGPoint(x: a.x + (b.x - a.x) * ratio, y: a.y + (b.y - a.y) * ratio)
    }

    static let motionKeyTolerance = 0.004

    func keyframe(at sourceTime: Double) -> MotionKey? {
        motion?.first { abs($0.sourceTime - sourceTime) < Self.motionKeyTolerance }
    }

    func motionInterval(_ left: MotionKey, _ right: MotionKey, _ property: MotionProperty) -> MotionInterval {
        motionIntervals?.first { $0.left == left.id && $0.right == right.id && $0.property == property }
            ?? MotionInterval(left: left.id, right: right.id, property: property,
                              curve: left.outgoingCurve ?? (linearMotionDefault == true ? .linear : .smooth))
    }

    mutating func setMotionCurve(_ curve: MotionCurve, left: UUID, right: UUID, property: MotionProperty) {
        setMotionInterval(MotionInterval(left: left, right: right, property: property, curve: curve))
    }

    mutating func setMotionInterval(_ interval: MotionInterval) {
        guard let motion, let index = motion.firstIndex(where: { $0.id == interval.left }),
              index + 1 < motion.count, motion[index + 1].id == interval.right else { return }
        var records = motionIntervals ?? []
        records.removeAll { $0.left == interval.left && $0.right == interval.right && $0.property == interval.property }
        records.append(interval)
        motionIntervals = records
    }

    mutating func setMotionKey(_ value: MotionKey, at sourceTime: Double, exact: Bool = false) {
        let existing = exact ? motion?.first { $0.sourceTime == sourceTime } : keyframe(at: sourceTime)
        var key = value
        key.id = existing?.id ?? UUID()
        key.sourceTime = existing?.sourceTime ?? sourceTime
        key.outgoingCurve = existing?.outgoingCurve
        let remaining = (motion ?? []).filter { $0.id != existing?.id }
        if existing == nil, let rightIndex = remaining.firstIndex(where: { $0.sourceTime > sourceTime }), rightIndex > 0 {
            let left = remaining[rightIndex - 1]
            let right = remaining[rightIndex]
            let phase = motionPhase(sourceTime, left: left, right: right)
            var records = (motionIntervals ?? []).filter { $0.left != left.id || $0.right != right.id }
            for property in MotionProperty.allCases {
                var interval = motionInterval(left, right, property)
                if interval.origin == nil {
                    interval.origin = left
                    interval.destination = right
                }
                let cut = interval.domainStart + (interval.domainEnd - interval.domainStart) * phase
                var first = interval
                first.right = key.id
                first.domainEnd = cut
                interval.left = key.id
                interval.domainStart = cut
                records.append(first)
                records.append(interval)
            }
            motionIntervals = records
        } else if existing == nil, let neighbor = remaining.last, sourceTime > neighbor.sourceTime {
            var records = motionIntervals ?? []
            for property in MotionProperty.allCases {
                records.append(MotionInterval(left: neighbor.id, right: key.id, property: property, curve: .linear))
            }
            motionIntervals = records
        } else if existing == nil, let neighbor = remaining.first {
            var records = motionIntervals ?? []
            for property in MotionProperty.allCases {
                records.append(MotionInterval(left: key.id, right: neighbor.id, property: property, curve: .linear))
            }
            motionIntervals = records
        }
        motion = (remaining + [key]).sorted { $0.sourceTime < $1.sourceTime }
    }

    mutating func removeMotionKey(_ key: MotionKey) {
        guard var keys = motion, let index = keys.firstIndex(where: { $0.id == key.id }) else { return }
        var records = (motionIntervals ?? []).filter { $0.left != key.id && $0.right != key.id }
        keys.remove(at: index)
        if index > 0 && index < keys.count {
            for property in MotionProperty.allCases {
                records.append(MotionInterval(left: keys[index - 1].id, right: keys[index].id, property: property, curve: .linear))
            }
        }
        motionIntervals = records.isEmpty ? nil : records
        motion = keys.isEmpty ? nil : keys
        if keys.isEmpty {
            x = key.x
            y = key.y
            zoom = key.zoom
            opacity = key.opacity
            freeRotation = key.rotation ?? freeRotation
        }
    }

    mutating func moveMotionKey(_ id: UUID, to sourceTime: Double) {
        guard let keys = motion, let index = keys.firstIndex(where: { $0.id == id }) else { return }
        let spacing = 2 * Self.motionKeyTolerance
        let lower = index > 0 ? max(sourceStart, keys[index - 1].sourceTime + spacing) : sourceStart
        let upper = index + 1 < keys.count ? min(sourceEnd, keys[index + 1].sourceTime - spacing) : sourceEnd
        guard lower <= upper else { return }
        motion?[index].sourceTime = min(upper, max(lower, sourceTime))
    }

    func reversedMotionIntervals() -> [MotionInterval]? {
        guard let motion, motion.count > 1 else { return nil }
        return zip(motion, motion.dropFirst()).flatMap { left, right in
            MotionProperty.allCases.map { property in
                var record = motionInterval(left, right, property)
                record.left = right.id
                record.right = left.id
                if record.origin == nil {
                    record.origin = left
                    record.destination = right
                }
                let start = record.domainStart
                record.domainStart = record.domainEnd
                record.domainEnd = start
                return record
            }
        }
    }

    func motion(at time: Double) -> MotionKey {
        let fallback = MotionKey(sourceTime: time, x: x, y: y, zoom: zoom, opacity: opacity, rotation: freeRotation)
        guard let motion, let first = motion.first, let last = motion.last else { return fallback }
        if time <= first.sourceTime { return first }
        guard let index = motion.firstIndex(where: { $0.sourceTime > time }), index > 0 else { return last }
        let left = motion[index - 1]
        let right = motion[index]
        if time == left.sourceTime { return left }
        let t = motionPhase(time, left: left, right: right)
        func value(_ property: MotionProperty, _ component: (MotionKey) -> Double,
                   bounds: ClosedRange<Double>? = nil, angular: Bool = false) -> Double {
            let interval = motionInterval(left, right, property)
            return interval.value(at: t, left: component(left), right: component(right), component: component, bounded: {
                guard let bounds else { return $0 }
                return min(bounds.upperBound, max(bounds.lowerBound, $0))
            }, angular: angular)
        }
        return MotionKey(sourceTime: time, x: value(.position, { $0.x }, bounds: -1...1),
                         y: value(.position, { $0.y }, bounds: -1...1),
                         zoom: value(.scale, { $0.zoom }, bounds: 0.4...3),
                         opacity: value(.opacity, { $0.opacity }, bounds: 0...1),
                         rotation: value(.rotation, { $0.rotation ?? freeRotation ?? 0 }, angular: true))
    }

    private func motionPhase(_ time: Double, left: MotionKey, right: MotionKey) -> Double {
        let start = elapsed(at: left.sourceTime)
        let end = elapsed(at: right.sourceTime)
        // Keys outside a trimmed source still define its animation at the new edge.
        let fraction: Double
        if left.sourceTime >= sourceStart && right.sourceTime <= sourceEnd && end > start {
            fraction = (elapsed(at: time) - start) / (end - start)
        } else {
            fraction = (time - left.sourceTime) / (right.sourceTime - left.sourceTime)
        }
        return min(1, max(0, fraction))
    }
}

enum SubtitleLanguage: String, Codable, CaseIterable, Identifiable {
    case english = "en-US", russian = "ru-RU", spanish = "es-ES", french = "fr-FR", german = "de-DE"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .english: "Английский"
        case .russian: "Русский"
        case .spanish: "Испанский"
        case .french: "Французский"
        case .german: "Немецкий"
        }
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
    var typeface: CaptionTypeface?
    var titleEffect: CaptionEffect?
    var titleAnimation: CaptionAnimation?
    var titleEntranceID: String?
    var titleExitID: String?
    var titleLoopID: String?
    var titleEntranceDuration: Double?
    var titleExitDuration: Double?
    var titleLoopTempo: Double?
    var titleMaterialID: String?
    var titleTemplateID: String?
    var titleBubbleID: String?
    var titleSecondaryText: String?
    var titleTemplateFields: [String: [String: String]]?
    var titleOpacity: Double?
    var fontFamily: CatalogFont?
    var highlightedWords: Bool?
    var words: [CaptionWord]?

    func titleField(_ field: TitleTemplateField, in template: TitleTemplateMaterial) -> String {
        if let value = titleTemplateFields?[template.id]?[field.id] { return value }
        if titleTemplateID == template.id, template.fields.first?.id == field.id {
            return titleSecondaryText ?? ""
        }
        return ""
    }

    mutating func setTitleField(_ text: String, field: TitleTemplateField, in template: TitleTemplateMaterial) {
        var templates = titleTemplateFields ?? [:]
        templates[template.id, default: [:]][field.id] = text
        titleTemplateFields = templates
    }

    mutating func selectTitleTemplate(_ id: String?) {
        guard id != titleTemplateID else { return }
        if let legacy = titleSecondaryText, let current = ExpandedTitleCatalog.template(for: self),
           let field = current.fields.first, titleTemplateFields?[current.id]?[field.id] == nil {
            setTitleField(legacy, field: field, in: current)
        }
        titleSecondaryText = nil
        titleTemplateID = id
    }

    func appearance(elapsed: Double, duration: Double) -> TextMotion {
        let entrance = titleEntranceID ?? ExpandedTitleCatalog.template(for: self)?.entrance
        if entrance == nil, titleExitID == nil, titleLoopID == nil {
            let legacy = (titleAnimation ?? .none).appearance(elapsed: elapsed, duration: duration)
            return TextMotion(opacity: legacy.opacity, offset: legacy.offset, scale: legacy.scale)
        }
        let enter = max(0.01, min(duration / 2, titleEntranceDuration ?? 0.42))
        let exit = max(0.01, min(duration / 2, titleExitDuration ?? 0.32))
        var result = TextMotion()
        let legacy = titleAnimation ?? .none
        let legacyLength = max(0.01, min(0.32, duration / 2))
        if let preset = TitleMotionPreset.entrance.first(where: { $0.id == entrance }) {
            result.combine(preset.motion(elapsed / enter))
        } else if entrance == nil {
            result.combine(legacy.motion(progress: elapsed / legacyLength))
        }
        if let preset = TitleMotionPreset.exits.first(where: { $0.id == titleExitID }) {
            result.combine(preset.motion((duration - elapsed) / exit))
        } else if titleExitID == nil {
            result.combine(legacy.motion(progress: (duration - elapsed) / legacyLength))
        }
        if let preset = TitleMotionPreset.loops.first(where: { $0.id == titleLoopID }) {
            result.combine(preset.loop(elapsed * (titleLoopTempo ?? 1)))
        }
        return result
    }

    func activeWord(at sourceTime: Double) -> CaptionWord? {
        guard highlightedWords == true else { return nil }
        return words?.last(where: { sourceTime >= $0.start && sourceTime < $0.end })
    }

    mutating func copyStyle(from style: Caption) {
        size = style.size
        outline = style.outline
        height = style.height
        serif = style.serif
        palette = style.palette
        weight = style.weight
        backdrop = style.backdrop
        alignment = style.alignment
        typeface = style.typeface
        fontFamily = style.fontFamily
        titleEffect = style.titleEffect
        titleAnimation = style.titleAnimation
        titleEntranceID = style.titleEntranceID
        titleExitID = style.titleExitID
        titleLoopID = style.titleLoopID
        titleEntranceDuration = style.titleEntranceDuration
        titleExitDuration = style.titleExitDuration
        titleLoopTempo = style.titleLoopTempo
        titleMaterialID = style.titleMaterialID
        selectTitleTemplate(style.titleTemplateID)
        titleBubbleID = style.titleBubbleID
        titleOpacity = style.titleOpacity
        highlightedWords = style.highlightedWords
    }
    var placement: TitlePlacement?
    var canvasPosition: TitleCanvasPosition?
    var canvasScale: Double?
    var canvasRotation: Double?
}

struct TitleCanvasPosition: Codable, Equatable {
    var x: Double
    var y: Double
}

struct TitlePlacement: Codable, Equatable {
    var start: Double
    var end: Double
}

enum CaptionEffect: String, Codable, CaseIterable {
    case none = "Без эффекта", shadow = "Тень", glow = "Свечение", outline = "Контур"
}

enum CaptionAnimation: String, Codable, CaseIterable {
    case none = "Без анимации", fade = "Проявление", rise = "Подъём", pop = "Масштаб"

    func appearance(elapsed: Double, duration: Double) -> (opacity: Double, offset: Double, scale: Double) {
        let progress = min(1, max(0, elapsed / max(0.01, min(0.32, duration / 2))))
        let exit = min(1, max(0, (duration - elapsed) / max(0.01, min(0.32, duration / 2))))
        let value = motion(progress: min(progress, exit))
        return (value.opacity, value.offset, value.scale)
    }

    func motion(progress: Double) -> TextMotion {
        let eased = 1 - pow(1 - min(1, max(0, progress)), 3)
        switch self {
        case .none: return TextMotion()
        case .fade: return TextMotion(opacity: eased)
        case .rise: return TextMotion(opacity: eased, offset: -(1 - eased) * 0.045)
        case .pop: return TextMotion(opacity: eased, scale: 0.78 + 0.22 * eased)
        }
    }
}
enum CaptionTypeface: String, Codable, CaseIterable {
    case system = "Системный", serif = "С засечками", rounded = "Скруглённый", mono = "Моноширинный"
}

enum CaptionPreset: String, CatalogMaterial {
    case clean, editorial, contrast, note, headline, credit, script, travel
    case broadcast, compact, dialogue, documentary, lyrics, highlight, captionBar, quote
    static let category = "Стили текста"

    var title: String {
        switch self {
        case .clean: "Чистый"
        case .editorial: "Редакционный"
        case .contrast: "Контрастный"
        case .note: "Заметка"
        case .headline: "Заголовок"
        case .credit: "Титры автора"
        case .script: "Рукописный"
        case .travel: "Дневник"
        case .broadcast: "Репортаж"
        case .compact: "Компактный"
        case .dialogue: "Диалог"
        case .documentary: "Документальный"
        case .lyrics: "Лирика"
        case .highlight: "Слова в такт"
        case .captionBar: "Подпись на плашке"
        case .quote: "Цитата"
        }
    }

    func apply(to caption: inout Caption) {
        let design: (CatalogFont, CaptionColor, CaptionWeight, Double, Bool, CaptionEffect, CaptionAnimation)
        switch self {
        case .clean: design = (.inter, .white, .semibold, 56, false, .none, .none)
        case .editorial: design = (.playfairdisplay, .white, .regular, 68, false, .shadow, .fade)
        case .contrast: design = (.russoone, .lime, .bold, 67, true, .none, .pop)
        case .note: design = (.robotomono, .yellow, .regular, 43, true, .none, .none)
        case .headline: design = (.oswald, .white, .bold, 96, false, .shadow, .rise)
        case .credit: design = (.notosans, .white, .regular, 36, false, .none, .fade)
        case .script: design = (.marckscript, .pink, .regular, 73, false, .glow, .fade)
        case .travel: design = (.caveat, .yellow, .bold, 82, false, .shadow, .rise)
        case .broadcast: design = (.inter, .blue, .bold, 55, true, .none, .rise)
        case .compact: design = (.oswald, .white, .regular, 37, true, .none, .none)
        case .dialogue: design = (.notosans, .white, .semibold, 49, true, .none, .none)
        case .documentary: design = (.notoserif, .white, .regular, 43, false, .shadow, .none)
        case .lyrics: design = (.comfortaa, .pink, .bold, 63, false, .glow, .pop)
        case .highlight: design = (.inter, .white, .bold, 52, true, .none, .none)
        case .captionBar: design = (.robotomono, .lime, .semibold, 44, true, .none, .fade)
        case .quote: design = (.playfairdisplay, .yellow, .regular, 65, false, .outline, .fade)
        }
        caption.fontFamily = design.0
        caption.palette = design.1
        caption.weight = design.2
        caption.size = design.3
        caption.backdrop = design.4
        caption.titleEffect = design.5
        caption.titleAnimation = design.6
        caption.alignment = self == .credit || self == .broadcast ? .left : .center
        caption.outline = design.4 ? 0 : 2
        caption.highlightedWords = self == .highlight
    }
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
    var name: String?
}

struct EditProject: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = "Новый проект"
    var modified = Date()
    var canvas: Canvas = .source
    var sourceCanvasSize: CGSize?
    var fps = 30
    var preserveSourceFPS: Bool?
    var opticalFlow: Bool?
    var followsSourceFrameRate: Bool { preserveSourceFPS ?? (fps == 30) }
    var sourceFrameRate: Double? {
        primary.compactMap(\.sourceFPS).first { $0.isFinite && $0 >= 10 && $0 <= 120 }.map(Double.init)
    }
    var usesOpticalFlow: Bool {
        if let opticalFlow { return opticalFlow }
        guard !followsSourceFrameRate else { return false }
        return Double(fps) > (sourceFrameRate ?? 119) + 0.5
    }
    var exportProfile: OutputProfile?
    var exportSharpness: Double?
    var exportBitrate: Double?
    var resumeTime: Double?
    var coverFile: String?
    var projectAI: Double?
    var aiModel: UpscaleModel?
    var aiSelectedClips: [UUID]?
    var aiSkipIncompatible: Bool?
    var aiFastProcessing: Bool?
    var aiSelectedOnly: Bool?
    var duckMusic: Bool?
    var duckDepth: Double?
    var duckAttack: Double?
    var duckRelease: Double?
    var preferOriginalPreview: Bool?
    var subtitleLanguage: SubtitleLanguage?
    var primary: [Clip] = []
    var overlays: [Clip] = []
    var audio: [Clip] = []
    var captions: [Caption] = []
    var timelineEffects: [TimelineVideoEffect]?
    var markers: [Marker] = []
    var lockedTracks: [RippleTrack]?

    var canvasSize: CGSize {
        guard canvas == .source, let size = sourceCanvasSize ?? primary.first?.sourceFrameSize,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return canvas.size }
        let envelope = size.height > size.width ? Canvas.portrait.size : Canvas.landscape.size
        let ratio = min(envelope.width / size.width, envelope.height / size.height)
        return CGSize(width: size.width * ratio, height: size.height * ratio)
    }

    var requestedModel: UpscaleModel { aiModel ?? ((projectAI ?? 0) > 0 ? .automatic : .off) }

    func requestedModel(for clip: Clip) -> UpscaleModel {
        guard clip.kind == .video else { return .off }
        if let model = clip.aiModelOverride { return model }
        if aiSelectedOnly == true && aiSelectedClips?.contains(clip.id) != true { return .off }
        return requestedModel
    }

    func upscaleStrength(for clip: Clip) -> Double {
        // An explicitly selected clip need not inherit a disabled project's zero slider.
        let inherited = projectAI ?? 0
        let value = clip.aiStrength ?? (clip.aiModelOverride != nil && inherited == 0 ? 0.65 : projectAI ?? 0.65)
        return min(1, max(0, value.isFinite ? value : 0))
    }

    func appliesAI(to clip: Clip) -> Bool {
        requestedModel(for: clip) != .off
    }

    var duration: Double {
        primary.indices.reduce(0) { $0 + primary[$1].length - crossfade(after: $1) }
    }

    var timelineDuration: Double {
        max(duration, audio.map { $0.position + $0.length }.max() ?? 0)
    }

    mutating func addImportedVisual(_ clip: Clip, overlay: Bool) {
        if overlay { overlays.append(clip) }
        else {
            if canvas == .source && sourceCanvasSize == nil { sourceCanvasSize = clip.sourceFrameSize }
            primary.append(clip)
        }
        if clip.kind == .video && clip.hasSourceAudio == true { detachSourceAudio(of: clip.id) }
    }

    mutating func removeClip(_ id: UUID) {
        primary.removeAll { $0.id == id }
        overlays.removeAll { $0.id == id }
        audio.removeAll { $0.id == id }
        captions.removeAll { $0.clipID == id && $0.placement == nil }
    }

    @discardableResult
    mutating func detachSourceAudio(of id: UUID) -> UUID? {
        let index = primary.firstIndex { $0.id == id }
        let source = index.map { primary[$0] } ?? overlays.first { $0.id == id }
        guard let source, source.kind == .video, source.hasSourceAudio != false,
              source.sourceAudioDetached != true else { return nil }
        var audioClip = Clip(file: source.file, name: "Звук · " + source.name, kind: .audio,
                             sourceLength: source.sourceLength, sourceStart: source.sourceStart,
                             sourceEnd: source.sourceEnd)
        audioClip.position = offset(of: id) ?? source.position
        audioClip.speed = source.speed
        audioClip.speedCurve = source.speedCurve
        audioClip.speedCurveSourceOffset = source.speedCurveSourceOffset
        audioClip.preservePitch = source.preservePitch
        audioClip.gain = source.gain > 0 ? source.gain : 1
        audioClip.fade = source.fade
        audioClip.cleanAudioFile = source.cleanAudioFile
        audioClip.hasSourceAudio = true
        audioClip.isDialogue = true
        audioClip.linkedVideoID = id
        if let index {
            audioClip.separatedFadeIn = crossfade(after: index - 1)
            audioClip.separatedFadeOut = crossfade(after: index)
        }
        updateVisualClip(id) { clip in
            clip.hasSourceAudio = true
            clip.sourceAudioDetached = true
        }
        audio.append(audioClip)
        return audioClip.id
    }

    var frameStep: Double { 1 / Double(max(1, fps)) }

    var lastOverlayStart: Double { max(0, duration - frameStep) }

    func overlayStart(at time: Double) -> Double {
        guard time.isFinite else { return 0 }
        return timelineTime(min(lastOverlayStart, max(0, time))).seconds
    }

    func cutIndex(from left: UUID, to right: UUID) -> Int? {
        guard let index = primary.firstIndex(where: { $0.id == left }),
              primary.indices.contains(index + 1), primary[index + 1].id == right else { return nil }
        return index
    }

    mutating func bindLegacyTransitions() {
        for index in primary.indices.dropLast()
        where primary[index].transitionToID == nil && (primary[index].transition ?? 0) > 0 {
            primary[index].transitionToID = primary[index + 1].id
        }
    }

    mutating func setTransition(after index: Int, material: CutTransition?, duration: Double, direction: CutDirection) {
        guard primary.indices.contains(index), primary.indices.contains(index + 1) else { return }
        let limit = transitionLimit(after: index)
        guard material == nil || limit > 0 else { return }
        let seconds = min(limit, max(frameStep, (duration / frameStep).rounded() * frameStep))
        primary[index].transition = material == nil ? nil : seconds
        primary[index].transitionMaterial = material
        primary[index].transitionDirection = material?.directional == true ? direction : nil
        primary[index].transitionToID = material == nil ? nil : primary[index + 1].id
    }

    func transitionLimit(after index: Int) -> Double {
        guard primary.indices.contains(index), primary.indices.contains(index + 1) else { return 0 }
        let seconds = min(primary[index].length / 2, primary[index + 1].length / 2)
        return floor(seconds / frameStep + 0.0001) * frameStep
    }

    mutating func updateVisualClip(_ id: UUID, _ change: (inout Clip) -> Void) {
        if let index = primary.firstIndex(where: { $0.id == id }) { change(&primary[index]) }
        if let index = overlays.firstIndex(where: { $0.id == id }) { change(&overlays[index]) }
    }

    func crossfade(after index: Int) -> Double {
        guard primary.indices.contains(index), primary.indices.contains(index + 1) else { return 0 }
        let clip = primary[index]
        guard clip.transitionToID == nil || clip.transitionToID == primary[index + 1].id else { return 0 }
        return min(max(0, clip.transition ?? 0), primary[index].length / 2, primary[index + 1].length / 2)
    }

    func offset(of id: UUID) -> Double? {
        guard let index = primary.firstIndex(where: { $0.id == id }) else { return nil }
        return primary.indices.prefix(index).reduce(0) { $0 + primary[$1].length - crossfade(after: $1) }
    }

    func subtitleFile() -> String {
        let visible = captions.compactMap { caption -> (Double, Double, String)? in
            guard let visible = titleRange(caption) else { return nil }
            return (visible.lowerBound, visible.upperBound, caption.text)
        }.sorted { $0.0 < $1.0 }
        func timestamp(_ seconds: Double) -> String {
            let milliseconds = Int((seconds * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", milliseconds / 3_600_000,
                          milliseconds / 60_000 % 60, milliseconds / 1000 % 60, milliseconds % 1000)
        }
        return visible.enumerated().map { index, line in
            "\(index + 1)\n\(timestamp(line.0)) --> \(timestamp(line.1))\n\(line.2)\n"
        }.joined(separator: "\n")
    }

    func titleSource(_ id: UUID) -> (clip: Clip, offset: Double)? {
        if let clip = primary.first(where: { $0.id == id }), let offset = offset(of: id) { return (clip, offset) }
        if let clip = overlays.first(where: { $0.id == id }) { return (clip, clip.position) }
        if let clip = audio.first(where: { $0.id == id }) { return (clip, clip.position) }
        return nil
    }

    struct TitleCue {
        let caption: Caption
        let range: ClosedRange<Double>
        var source: Clip?
        var sourceOffset = 0.0

        func word(at time: Double) -> CaptionWord? {
            let at = source?.sourceTime(at: time - sourceOffset) ?? (caption.start + time - range.lowerBound)
            return caption.activeWord(at: at)
        }
    }

    func titleCue(_ caption: Caption) -> TitleCue? {
        let limit = timelineDuration
        if let position = caption.placement {
            let start = max(0, position.start)
            let end = min(limit, position.end)
            return end > start ? TitleCue(caption: caption, range: start...end) : nil
        }
        guard let (clip, offset) = titleSource(caption.clipID) else { return nil }
        let start = max(caption.start, clip.sourceStart)
        let end = min(caption.end, clip.sourceEnd)
        guard end > start else { return nil }
        let left = max(0, offset + clip.elapsed(at: start))
        let right = min(limit, offset + clip.elapsed(at: end))
        guard right > left else { return nil }
        return TitleCue(caption: caption, range: left...right, source: clip, sourceOffset: offset)
    }

    func titleRange(_ caption: Caption) -> ClosedRange<Double>? { titleCue(caption)?.range }

    struct TitleSpan {
        let caption: Caption
        let range: ClosedRange<Double>
    }

    var titleLanes: [[TitleSpan]] {
        let spans = captions.compactMap { caption in titleRange(caption).map { TitleSpan(caption: caption, range: $0) } }
            .sorted { a, b in
                if a.range.lowerBound == b.range.lowerBound { return a.caption.id.uuidString < b.caption.id.uuidString }
                return a.range.lowerBound < b.range.lowerBound
            }
        var lanes: [[TitleSpan]] = []
        for span in spans {
            if let index = lanes.firstIndex(where: { ($0.last?.range.upperBound ?? 0) <= span.range.lowerBound }) {
                lanes[index].append(span)
            } else {
                lanes.append([span])
            }
        }
        return lanes
    }

    func constrainedTitleRange(_ range: ClosedRange<Double>, leading: Bool, to boundary: Double) -> ClosedRange<Double> {
        let minimum = min(0.04, range.upperBound - range.lowerBound)
        if leading { return max(0, min(range.upperBound - minimum, boundary))...range.upperBound }
        return range.lowerBound...min(timelineDuration, max(range.lowerBound + minimum, boundary))
    }

    mutating func moveTitle(_ id: UUID, to requestedStart: Double) {
        guard requestedStart.isFinite, !isLocked(.titles),
              let index = captions.firstIndex(where: { $0.id == id }),
              let cue = titleCue(captions[index]) else { return }
        let duration = cue.range.upperBound - cue.range.lowerBound
        let start = min(max(0, timelineDuration - duration), max(0, requestedStart))
        let end = start + duration
        let delta = start - cue.range.lowerBound
        guard abs(delta) > 0.00001 else { return }
        if let source = cue.source, start >= cue.sourceOffset, end <= cue.sourceOffset + source.length {
            captions[index].start = source.sourceTime(at: start - cue.sourceOffset)
            captions[index].end = source.sourceTime(at: end - cue.sourceOffset)
            captions[index].words = cue.caption.words?.map { word in
                var moved = word
                moved.start = source.sourceTime(at: source.elapsed(at: word.start) + delta)
                moved.end = source.sourceTime(at: source.elapsed(at: word.end) + delta)
                return moved
            }
        } else {
            if let source = cue.source {
                let origin = cue.range.lowerBound - cue.sourceOffset
                captions[index].words = cue.caption.words?.map { word in
                    var moved = word
                    moved.start = cue.caption.start + source.elapsed(at: word.start) - origin
                    moved.end = cue.caption.start + source.elapsed(at: word.end) - origin
                    return moved
                }
            }
            captions[index].placement = TitlePlacement(start: start, end: end)
        }
    }

    mutating func trimTitle(_ id: UUID, leading: Bool, to boundary: Double) {
        guard let index = captions.firstIndex(where: { $0.id == id }), let range = titleRange(captions[index]) else { return }
        let updated = constrainedTitleRange(range, leading: leading, to: boundary)
        if captions[index].placement == nil,
           let (clip, offset) = titleSource(captions[index].clipID),
           updated.lowerBound >= offset, updated.upperBound <= offset + clip.length {
            if leading { captions[index].start = clip.sourceTime(at: updated.lowerBound - offset) }
            else { captions[index].end = clip.sourceTime(at: updated.upperBound - offset) }
        } else {
            if captions[index].placement == nil, let (clip, offset) = titleSource(captions[index].clipID) {
                let origin = captions[index].start + offset - updated.lowerBound
                captions[index].words = captions[index].words?.map { word in
                    var word = word
                    word.start = origin + clip.elapsed(at: word.start)
                    word.end = origin + clip.elapsed(at: word.end)
                    return word
                }
            } else if let old = captions[index].placement, old.start != updated.lowerBound {
                let shift = old.start - updated.lowerBound
                captions[index].words = captions[index].words?.map { word in
                    var word = word
                    word.start += shift
                    word.end += shift
                    return word
                }
            }
            captions[index].placement = TitlePlacement(start: updated.lowerBound, end: updated.upperBound)
        }
    }

    mutating func split(_ id: UUID, at time: Double) {
        guard let i = primary.firstIndex(where: { $0.id == id }),
              let offset = offset(of: id) else { return }
        let cut = primary[i].sourceTime(at: time - offset)
        guard cut - primary[i].sourceStart >= 0.04, primary[i].sourceEnd - cut >= 0.04 else { return }
        var right = primary[i]
        right.id = UUID()
        right.sourceStart = cut
        primary[i].sourceEnd = cut
        primary[i].transition = nil
        primary[i].transitionMaterial = nil
        primary[i].transitionToID = nil
        right.transition = nil
        right.transitionMaterial = nil
        right.transitionDirection = nil
        right.transitionToID = nil
        primary[i].transitionDirection = nil
        primary.insert(right, at: i + 1)
        let matching = captions.filter { $0.clipID == id && $0.placement == nil }
        captions.removeAll { $0.clipID == id && $0.placement == nil }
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

enum RippleTrack: String, Codable, CaseIterable, Identifiable {
    case video = "Видео", overlay = "Наложения", audio = "Звук"
    case titles = "Текст и субтитры", effects = "Эффекты"
    var id: Self { self }
}

struct RippleDeletion {
    let result: EditProject
    let affected: [String]
}

struct ProjectHistory {
    private(set) var undo: [EditProject] = []
    private(set) var redo: [EditProject] = []

    mutating func record(_ previous: EditProject) {
        undo.append(previous)
        if undo.count > 70 { undo.removeFirst() }
        redo.removeAll()
    }

    mutating func stepBack(from current: EditProject, save: (EditProject) -> Bool) -> EditProject? {
        guard let previous = undo.last, save(previous) else { return nil }
        undo.removeLast()
        redo.append(current)
        return previous
    }

    mutating func stepForward(from current: EditProject, save: (EditProject) -> Bool) -> EditProject? {
        guard let next = redo.last, save(next) else { return nil }
        redo.removeLast()
        undo.append(current)
        return next
    }
}

extension EditProject {
    private func slipTargets(_ id: UUID) throws -> [Clip] {
        let visuals = primary + overlays
        guard let clip = visuals.first(where: { $0.id == id }), clip.kind == .video else {
            throw EditError.message("Выберите видеоклип.")
        }
        let linked = try audio.filter { sound in
            if let link = sound.linkedVideoID { return link == id }
            guard clip.sourceAudioDetached == true, sound.isDialogue == true,
                  sound.name.hasPrefix("Звук · "), sound.file == clip.file else { return false }
            let candidates = visuals.filter { $0.sourceAudioDetached == true && $0.file == sound.file }
            if candidates.count == 1 { return true }
            let aligned = candidates.filter { abs((offset(of: $0.id) ?? $0.position) - sound.position) < frameStep }
            guard aligned.count == 1 else {
                throw EditError.message("У старой отделённой дорожки несколько возможных исходников. Сдвиг остановлен, чтобы звук не потерял синхронизацию.")
            }
            return aligned[0].id == id
        }
        return [clip] + linked
    }

    func sourceSlipBounds(for id: UUID) throws -> ClosedRange<Double> {
        let targets = try slipTargets(id)
        let lower = max(0, targets.map(\.sourceStart).min() ?? 0)
        let upper = max(0, targets.map { $0.sourceLength - $0.sourceEnd }.min() ?? 0)
        return -lower...upper
    }

    func slippingSource(of id: UUID, by delta: Double) throws -> EditProject {
        let targets = try slipTargets(id)
        let bounds = try sourceSlipBounds(for: id)
        guard delta.isFinite && bounds.contains(delta) else {
            throw EditError.message("Сдвиг выходит за пределы исходника или связанного звука.")
        }
        guard abs(delta) > 0.000001 else { return self }
        func shifted(_ old: Clip) -> Clip {
            var clip = old
            clip.sourceStart += delta
            clip.sourceEnd += delta
            if clip.speedCurve != nil { clip.speedCurveSourceOffset = (clip.speedCurveSourceOffset ?? 0) + delta }
            clip.motion = clip.motion?.map {
                var key = $0
                key.sourceTime += delta
                return key
            }
            if var effect = clip.videoEffect {
                effect.sourceStart += delta
                effect.sourceEnd += delta
                effect.keys = effect.keys?.map {
                    var key = $0
                    key.time += delta
                    return key
                }
                clip.videoEffect = effect
            }
            return clip
        }
        var result = self
        result.updateVisualClip(id) { $0 = shifted($0) }
        let linked = Set(targets.dropFirst().map(\.id))
        for i in result.audio.indices where linked.contains(result.audio[i].id) {
            result.audio[i] = shifted(result.audio[i])
            result.audio[i].linkedVideoID = id
        }
        try validateTrackLocks(in: result)
        return result
    }

    func isLocked(_ track: RippleTrack) -> Bool { lockedTracks?.contains(track) == true }

    func validateTrackLocks(in result: EditProject) throws {
        guard let lockedTracks, !lockedTracks.isEmpty else { return }
        let changed: [(RippleTrack, Bool)] = [
            (.video, primary != result.primary),
            (.overlay, overlays != result.overlays),
            (.audio, audio != result.audio),
            (.titles, captions != result.captions),
            (.effects, timelineEffects != result.timelineEffects)
        ]
        if let locked = changed.first(where: { lockedTracks.contains($0.0) && $0.1 })?.0 {
            throw EditError.message("Дорожка «\(locked.rawValue)» заблокирована.")
        }
        if lockedTracks.contains(.titles), captions.contains(where: { titleRange($0) != result.titleRange($0) }) {
            throw EditError.message("Заблокированная дорожка субтитров связана с перемещаемым клипом.")
        }
    }

    func expandedTimelineSelection(_ ids: Set<UUID>) -> Set<UUID> {
        let clips = primary + overlays + audio
        let groups = Set(clips.filter { ids.contains($0.id) }.compactMap(\.timelineGroupID))
        return ids.union(clips.filter { $0.timelineGroupID.map(groups.contains) == true }.map(\.id))
    }

    mutating func setTimelineGroup(_ ids: Set<UUID>, grouping: Bool) throws {
        let members = expandedTimelineSelection(ids)
        if grouping {
            guard members.count >= 2 else { return }
            let indices = primary.indices.filter { members.contains(primary[$0].id) }
            if let first = indices.first, let last = indices.last, last - first + 1 != indices.count {
                throw EditError.message("Для группы выберите соседние клипы основной видеодорожки.")
            }
        }
        let group = grouping ? UUID() : nil
        for i in primary.indices where members.contains(primary[i].id) { primary[i].timelineGroupID = group }
        for i in overlays.indices where members.contains(overlays[i].id) { overlays[i].timelineGroupID = group }
        for i in audio.indices where members.contains(audio[i].id) { audio[i].timelineGroupID = group }
    }

    func movingTimelineClips(_ ids: Set<UUID>, anchor: UUID, to target: Double,
                             before targetClip: UUID? = nil) throws -> EditProject {
        guard target.isFinite else { return self }
        let members = expandedTimelineSelection(ids.union([anchor]))
        let visuals = primary + overlays
        let allClips = visuals + audio
        guard let anchorClip = allClips.first(where: { $0.id == anchor }) else { return self }
        let anchorStart = offset(of: anchor) ?? anchorClip.position
        var result = self
        result.bindLegacyTransitions()
        var delta = target - anchorStart
        let main = primary.indices.filter { members.contains(primary[$0].id) }
        if let first = main.first, let last = main.last {
            guard last - first + 1 == main.count else {
                throw EditError.message("Выберите соседние клипы на основной видеодорожке для совместного перемещения.")
            }
            let moving = Array(result.primary[first...last])
            var remaining = result.primary.filter { !members.contains($0.id) }
            var insertion: Int
            if let targetClip {
                guard let targetIndex = primary.firstIndex(where: { $0.id == targetClip }),
                      let index = remaining.firstIndex(where: { $0.id == targetClip }) else { return self }
                insertion = targetIndex > last ? index + 1 : index
            } else {
                let expected = (offset(of: moving[0].id) ?? 0) + delta
                var compacted = result
                compacted.primary = remaining
                insertion = remaining.firstIndex { clip in
                    (compacted.offset(of: clip.id) ?? 0) + clip.length / 2 >= expected
                } ?? remaining.count
            }
            if insertion > 0, insertion < remaining.count,
               let group = remaining[insertion].timelineGroupID,
               remaining[insertion - 1].timelineGroupID == group,
               let lower = remaining.firstIndex(where: { $0.timelineGroupID == group }),
               let upper = remaining.lastIndex(where: { $0.timelineGroupID == group }) {
                insertion = delta < 0 ? lower : upper + 1
            }
            remaining.insert(contentsOf: moving, at: insertion)
            result.primary = remaining
            delta = (result.offset(of: moving[0].id) ?? 0) - (offset(of: moving[0].id) ?? 0)
        } else {
            let earliest = allClips.filter { members.contains($0.id) }.map(\.position).min() ?? 0
            delta = max(-earliest, delta)
        }

        var visualOffsets: [UUID: Double] = [:]
        for clip in primary {
            visualOffsets[clip.id] = (result.offset(of: clip.id) ?? 0) - (offset(of: clip.id) ?? 0)
        }
        for i in result.overlays.indices where members.contains(result.overlays[i].id) {
            result.overlays[i].position += delta
            visualOffsets[result.overlays[i].id] = delta
        }
        for i in result.audio.indices {
            let clip = audio[i]
            let candidates = visuals.filter {
                if let link = clip.linkedVideoID { return $0.id == link }
                return clip.isDialogue == true && clip.name.hasPrefix("Звук · ") &&
                    $0.sourceAudioDetached == true && $0.file == clip.file
            }
            let aligned = candidates.filter { abs((offset(of: $0.id) ?? $0.position) - clip.position) < frameStep }
            let linked = candidates.count == 1 ? candidates.first : (aligned.count == 1 ? aligned.first : nil)
            if linked == nil, candidates.count > 1, candidates.contains(where: { abs(visualOffsets[$0.id] ?? 0) > 0.00001 }) {
                throw EditError.message("Для отделённого звука найдено несколько исходных клипов. Перемещение остановлено, чтобы сохранить синхронизацию.")
            }
            let explicitShift = members.contains(clip.id) ? delta : 0
            let linkedShift = linked.flatMap { visualOffsets[$0.id] } ?? 0
            let directAudioMove = anchor == clip.id && !members.contains(where: { id in visuals.contains { $0.id == id } })
            if !directAudioMove, linked != nil, abs(explicitShift) > 0.00001, abs(linkedShift - explicitShift) > 0.00001 {
                throw EditError.message("Связанный звук перемещается вместе с видео. Добавьте исходный клип в выбор.")
            }
            result.audio[i].position += linked == nil || directAudioMove ? explicitShift : linkedShift
        }
        guard (result.audio + result.overlays).allSatisfy({ $0.position >= -0.00001 }) else {
            throw EditError.message("Для группы и связанного звука не хватает места перед началом проекта.")
        }
        try validateTrackLocks(in: result)
        return result
    }

    private struct RipplePiece {
        var clip: Clip
        let start: Double
        let end: Double
    }

    func rippleDeleting(_ range: Range<Double>, track: RippleTrack?) throws -> RippleDeletion {
        let start = range.lowerBound
        let end = range.upperBound
        let epsilon = 0.00001
        guard start.isFinite, end.isFinite, start >= 0, end <= timelineDuration + epsilon,
              end - start >= min(frameStep, timelineDuration) - epsilon, end > start else {
            throw EditError.message("Укажите диапазон длиной хотя бы в один кадр.")
        }
        func mapped(_ time: Double) -> Double { time <= start ? time : max(start, time - (end - start)) }
        func pieces(from left: Double, to right: Double) -> [(Double, Double)] {
            [(left, min(right, start)), (max(left, end), right)].filter { $0.1 - $0.0 > epsilon }
        }
        func cut(_ clip: Clip, at offset: Double, affected: Bool) -> [RipplePiece] {
            let tail = offset + clip.length
            guard affected, tail > start else { return [RipplePiece(clip: clip, start: offset, end: tail)] }
            return pieces(from: offset, to: tail).enumerated().map { index, span in
                var part = clip
                if index > 0 { part.id = UUID() }
                part.sourceStart = clip.sourceTime(at: span.0 - offset)
                part.sourceEnd = clip.sourceTime(at: span.1 - offset)
                part.position = mapped(span.0)
                if span.0 > offset + epsilon { part.separatedFadeIn = nil }
                if span.1 < tail - epsilon { part.separatedFadeOut = nil }
                return RipplePiece(clip: part, start: mapped(span.0), end: mapped(span.1))
            }
        }

        var result = self
        result.bindLegacyTransitions()
        let video = result.primary.map { ($0, offset(of: $0.id) ?? 0, RippleTrack.video) }
        let visual = video + overlays.map { ($0, $0.position, RippleTrack.overlay) }
        var fragments: [UUID: [RipplePiece]] = [:]
        var primaryPieces: [RipplePiece] = []
        var overlayPieces: [RipplePiece] = []
        for (clip, offset, lane) in visual {
            let surviving = cut(clip, at: offset, affected: track == nil || track == lane)
            fragments[clip.id] = surviving
            if lane == .video { primaryPieces.append(contentsOf: surviving) }
            else { overlayPieces.append(contentsOf: surviving) }
        }
        if track == nil || track == .video {
            for i in primaryPieces.indices {
                let part = primaryPieces[i]
                let next = i + 1 < primaryPieces.count ? primaryPieces[i + 1] : nil
                let overlap = next.map { part.end - $0.start } ?? 0
                if let next, overlap > min(part.clip.length, next.clip.length) / 2 + epsilon {
                    throw EditError.message("Разрез попадает в переход, который после удаления не помещается между клипами. Измените границу диапазона или сократите переход.")
                }
                let expectedEnd = part.start + part.clip.length
                guard abs(expectedEnd - part.end) < frameStep, overlap >= -epsilon else {
                    throw EditError.message("Этот диапазон пересекает несовместимое изменение скорости или переход. Перенесите границу разреза.")
                }
                primaryPieces[i].clip.transition = overlap > epsilon ? overlap : nil
                if overlap <= epsilon {
                    primaryPieces[i].clip.transitionMaterial = nil
                    primaryPieces[i].clip.transitionDirection = nil
                }
            }
            result.primary = primaryPieces.map(\.clip)
        }
        result.overlays = overlayPieces.map(\.clip)

        var sounds: [Clip] = []
        for clip in audio {
            let candidates = visual.filter { candidate in
                if let link = clip.linkedVideoID { return candidate.0.id == link }
                return clip.isDialogue == true && clip.name.hasPrefix("Звук · ") &&
                    candidate.0.sourceAudioDetached == true && candidate.0.file == clip.file
            }
            let matching = candidates.filter { abs($0.1 - clip.position) < frameStep }
            let linked = candidates.count == 1 ? candidates.first : (matching.count == 1 ? matching.first : nil)
            if track != nil && linked == nil && candidates.count > 1 && clip.position + clip.length > start &&
                (track == .audio || candidates.contains { $0.2 == track }) {
                throw EditError.message("У отделённого звука несколько возможных исходных клипов. Для синхронного удаления выберите весь проект.")
            }
            if track == .audio, linked != nil, clip.position + clip.length > start {
                throw EditError.message("Удаление только на звуковой дорожке сдвинет звук отдельно от связанного видео. Выберите весь проект.")
            }
            let affected = track == nil || track == .audio || linked.map { $0.2 == track } == true
            var surviving = cut(clip, at: clip.position, affected: affected)
            if affected, let linked {
                let targets = fragments[linked.0.id] ?? []
                for i in surviving.indices {
                    let sound = surviving[i]
                    func overlap(_ video: RipplePiece) -> Double {
                        min(sound.end, video.end) - max(sound.start, video.start)
                    }
                    surviving[i].clip.linkedVideoID = targets.filter { overlap($0) > epsilon }
                        .max { overlap($0) < overlap($1) }?.clip.id
                }
            }
            fragments[clip.id] = surviving
            sounds.append(contentsOf: surviving.map(\.clip))
        }
        result.audio = sounds

        result.captions = captions.flatMap { caption -> [Caption] in
            if let placement = caption.placement {
                guard track == nil else { return [caption] }
                return pieces(from: placement.start, to: placement.end).enumerated().map { index, span in
                    var part = caption
                    if index > 0 { part.id = UUID() }
                    part.start = caption.start + span.0 - placement.start
                    part.end = part.start + span.1 - span.0
                    part.placement = TitlePlacement(start: mapped(span.0), end: mapped(span.1))
                    return part
                }
            }
            guard let surviving = fragments[caption.clipID] else { return [caption] }
            if surviving.count == 1, let fragment = surviving.first,
               let source = titleSource(caption.clipID)?.clip,
               fragment.clip.sourceStart == source.sourceStart, fragment.clip.sourceEnd == source.sourceEnd {
                return [caption]
            }
            return surviving.compactMap { fragment in
                let first = max(caption.start, fragment.clip.sourceStart)
                let last = min(caption.end, fragment.clip.sourceEnd)
                guard last - first > epsilon else { return nil }
                var part = caption
                if fragment.clip.id != caption.clipID { part.id = UUID() }
                part.clipID = fragment.clip.id
                part.start = first
                part.end = last
                return part
            }
        }
        if track == nil {
            result.markers = markers.filter { !range.contains($0.time) }.map {
                var marker = $0
                marker.time = mapped(marker.time)
                return marker
            }
            result.timelineEffects = timelineEffects?.flatMap { effect in
                pieces(from: effect.start, to: effect.end).enumerated().map { index, span in
                    var part = effect
                    if index > 0 { part.id = UUID() }
                    part.start = mapped(span.0)
                    part.end = mapped(span.1)
                    if let keys = effect.keys, !keys.isEmpty {
                        part.keys = keys.filter { $0.time > span.0 && $0.time < span.1 }.map {
                            var key = $0
                            key.time = mapped(key.time)
                            return key
                        }
                        part.keys?.insert(EffectIntensityKey(time: part.start, intensity: effect.strength(at: span.0)), at: 0)
                        part.keys?.append(EffectIntensityKey(time: part.end, intensity: effect.strength(at: span.1)))
                    }
                    return part
                }
            }
        }
        if let aiSelectedClips {
            result.aiSelectedClips = aiSelectedClips.flatMap { id in fragments[id]?.map { $0.clip.id } ?? [id] }
        }
        var affected: [String] = []
        func note<T: Identifiable & Equatable>(_ old: [T], _ new: [T], _ title: String) {
            let records = Dictionary(uniqueKeysWithValues: new.map { ($0.id, $0) })
            let count = old.filter { records[$0.id] != $0 }.count
            if count > 0 { affected.append("\(title) · \(count)") }
        }
        for clip in primary + overlays + audio {
            let parts = fragments[clip.id] ?? []
            let oldStart = offset(of: clip.id) ?? clip.position
            let moved = parts.first.map { abs($0.start - oldStart) > epsilon } ?? false
            let trimmed = parts.first.map { $0.clip.sourceStart != clip.sourceStart || $0.clip.sourceEnd != clip.sourceEnd } ?? false
            let action = parts.isEmpty ? "Удаление" : parts.count > 1 ? "Разрез и сдвиг" : trimmed ? "Обрезка" : "Сдвиг"
            if parts.count != 1 || moved || trimmed {
                let lane = clip.kind == .audio ? "Звук" : offset(of: clip.id) == nil ? "Наложение" : "Видео"
                affected.append("\(lane) · \(clip.name) · \(action)")
            }
        }
        let changedTitles = captions.filter { caption in
            guard let updated = result.captions.first(where: { $0.id == caption.id }) else { return true }
            return updated != caption || titleRange(caption) != result.titleRange(updated)
        }.count
        if changedTitles > 0 { affected.append("Текст и субтитры · \(changedTitles)") }
        note(markers, result.markers, "Метки")
        note(timelineEffects ?? [], result.timelineEffects ?? [], "Эффекты")
        if result.primary != primary {
            let changed = primary.filter { (offset(of: $0.id) ?? 0) != (result.offset(of: $0.id) ?? 0) }.count
            if changed > 0 { affected.append("Сдвиг на основной дорожке · \(changed)") }
        } else if let track, (track == .overlay ? result.overlays == overlays : track == .audio ? result.audio == audio : true) {
            throw EditError.message("В указанном диапазоне на выбранной дорожке нет материала для удаления или сдвига.")
        }
        try validateTrackLocks(in: result)
        return RippleDeletion(result: result, affected: affected)
    }
}

final class Library: ObservableObject {
    @Published private(set) var projects: [EditProject] = []
    @Published var error: String?
    @Published private(set) var templates: [SavedTemplate] = []
    let root: URL
    let media: URL

    init() {
        root = URL.documentsDirectory.appendingPathComponent("Ritmokadr", isDirectory: true)
        media = root.appendingPathComponent("Media", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where url.pathExtension == "json" && url.lastPathComponent != "templates.json" {
                do {
                    projects.append(try JSONDecoder().decode(EditProject.self, from: Data(contentsOf: url)))
                } catch {
                    self.error = "Не удалось прочитать черновик \(url.lastPathComponent)."
                }
            }
            projects.sort { $0.modified > $1.modified }
            if FileManager.default.fileExists(atPath: templateURL.path) {
                templates = try JSONDecoder().decode([SavedTemplate].self, from: Data(contentsOf: templateURL))
            }
        } catch { self.error = error.localizedDescription }
    }

    private var templateURL: URL { root.appendingPathComponent("templates.json") }

    func storeTemplate(of project: EditProject) {
        guard let clip = project.primary.first else { return }
        let template = SavedTemplate(id: UUID(), name: project.name, canvas: project.canvas,
                                     look: clip.look ?? .original, intensity: clip.lookStrength ?? 0.65,
                                     transition: clip.transition ?? 0)
        storeTemplates(templates + [template])
    }

    func removeTemplate(_ id: UUID) { storeTemplates(templates.filter { $0.id != id }) }

    private func storeTemplates(_ values: [SavedTemplate]) {
        do {
            try JSONEncoder().encode(values).write(to: templateURL, options: .atomic)
            templates = values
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
