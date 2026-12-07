import CoreImage
import CoreText
import UIKit
import SwiftUI

protocol CatalogMaterial: RawRepresentable, CaseIterable, Identifiable, Hashable where RawValue == String {
    var title: String { get }
    var icon: String { get }
    static var category: String { get }
}

extension CatalogMaterial {
    var id: String { rawValue }
    var version: Int { 1 }
    var license: String { "Оригинальные настройки Ритмокадра" }
    var icon: String { "sparkles" }
}

enum CatalogFont: String, CatalogMaterial, Codable {
    case inter, notosans, notoserif, comfortaa, oswald, playfairdisplay, caveat, marckscript, robotomono, russoone
    static let category = "Шрифты"
    var title: String {
        switch self {
        case .inter: "Inter"
        case .notosans: "Noto Sans"
        case .notoserif: "Noto Serif"
        case .comfortaa: "Comfortaa"
        case .oswald: "Oswald"
        case .playfairdisplay: "Playfair Display"
        case .caveat: "Caveat"
        case .marckscript: "Marck Script"
        case .robotomono: "Roboto Mono"
        case .russoone: "Russo One"
        }
    }
    var license: String { "OFL-1.1" }

    private static let registered: [Self: String] = {
        Dictionary(uniqueKeysWithValues: allCases.compactMap { face in
            guard let url = Bundle.main.url(forResource: face.rawValue, withExtension: "ttf", subdirectory: "Fonts"),
                  let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
                  let descriptor = descriptors.first,
                  let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String else { return nil }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            return (face, name)
        })
    }()

    func font(size: CGFloat, weight: CaptionWeight = .regular) -> UIFont? {
        guard let name = Self.registered[self], let base = UIFont(name: name, size: size) else { return nil }
        guard weight != .regular else { return base }
        let variation = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
        let descriptor = base.fontDescriptor.addingAttributes([variation: [NSNumber(value: 0x77676874): weight == .bold ? 700 : 600]])
        return UIFont(descriptor: descriptor, size: size)
    }
}

enum ColorPreset: String, Codable, CatalogMaterial {
    case neutral, soft, warm, cool, monochrome, sepia, faded, vivid, tungsten, dusk, forest, silver
    static let category = "Фильтры"
    var icon: String { "camera.filters" }
    var title: String {
        switch self {
        case .neutral: "Чистый свет"
        case .soft: "Мягкий свет"
        case .warm: "Золотой час"
        case .cool: "Холодное утро"
        case .monochrome: "Монохром"
        case .sepia: "Сепия"
        case .faded: "Выцветший"
        case .vivid: "Яркие цвета"
        case .tungsten: "Ламповый"
        case .dusk: "Сумерки"
        case .forest: "Лес"
        case .silver: "Серебро"
        }
    }

    var tone: (saturation: Double, contrast: Double, light: Double, temperature: Double, tint: Double) {
        switch self {
        case .neutral: (1.04, 1.08, 0, 0, 0)
        case .soft: (0.86, 0.88, 0.03, 0, 0)
        case .warm: (1.12, 1.03, 0.02, -1300, 0)
        case .cool: (0.90, 1.06, 0.01, 1600, 0)
        case .monochrome: (0, 1.08, 0, 0, 0)
        case .sepia: (0.35, 0.91, 0.03, -2600, 10)
        case .faded: (0.67, 0.80, 0.055, -500, 7)
        case .vivid: (1.55, 1.12, 0, 0, 0)
        case .tungsten: (0.90, 1.18, -0.02, -1850, -15)
        case .dusk: (0.84, 1.16, -0.055, 2150, 28)
        case .forest: (1.24, 1.02, -0.015, -300, -36)
        case .silver: (0, 0.79, 0.055, 0, 0)
        }
    }
}

enum VideoEffect: String, Codable, CatalogMaterial {
    case bloom, grain, vignette, blur, chromatic, pixel, glitch, scanlines, edges, poster, prism, halftone
    static let category = "Видеоэффекты"
    var title: String {
        switch self {
        case .bloom: "Мягкое свечение"
        case .grain: "Плёночное зерно"
        case .vignette: "Виньетка"
        case .blur: "Мягкий фокус"
        case .chromatic: "Цветовые края"
        case .pixel: "Пикселизация"
        case .glitch: "Цифровые помехи"
        case .scanlines: "Строки экрана"
        case .edges: "Светящиеся контуры"
        case .poster: "Постеризация"
        case .prism: "Призма"
        case .halftone: "Растр"
        }
    }
}

struct EffectIntensityKey: Codable, Equatable, Identifiable {
    var id = UUID()
    var time: Double
    var intensity: Double

    static func value(at time: Double, keys: [Self], fallback: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return fallback }
        if time <= first.time { return first.intensity }
        guard let index = keys.firstIndex(where: { $0.time > time }), index > 0 else { return last.intensity }
        let left = keys[index - 1]
        let right = keys[index]
        let fraction = (time - left.time) / (right.time - left.time)
        return left.intensity + (right.intensity - left.intensity) * fraction
    }

    static func setting(_ value: Double, at time: Double, in keys: [Self]) -> [Self] {
        let old = keys.min { abs($0.time - time) < abs($1.time - time) }
        let tolerance = 0.0005
        let key = Self(id: old.flatMap { abs($0.time - time) < tolerance ? $0.id : nil } ?? UUID(),
                       time: time, intensity: min(1, max(0, value)))
        return (keys.filter { abs($0.time - time) >= tolerance } + [key]).sorted { $0.time < $1.time }
    }
}

struct ClipVideoEffect: Codable, Equatable {
    var material: VideoEffect
    var intensity: Double = 0.65
    var sourceStart: Double
    var sourceEnd: Double
    var keys: [EffectIntensityKey]?

    func strength(at sourceTime: Double) -> Double {
        EffectIntensityKey.value(at: sourceTime, keys: keys ?? [], fallback: intensity)
    }
}

struct TimelineVideoEffect: Codable, Equatable, Identifiable {
    var id = UUID()
    var material: VideoEffect
    var intensity: Double = 0.65
    var start: Double
    var end: Double
    var keys: [EffectIntensityKey]?

    func strength(at time: Double) -> Double {
        EffectIntensityKey.value(at: time, keys: keys ?? [], fallback: intensity)
    }
}

enum CutTransition: String, Codable, CatalogMaterial {
    case dissolve, dip, slide, push, zoom, blur, wipe, iris, flash, split
    static let category = "Переходы"
    var icon: String { "arrow.left.and.right.square" }
    var directional: Bool { [.slide, .push, .wipe, .split].contains(self) }
    var title: String {
        switch self {
        case .dissolve: "Растворение"
        case .dip: "Через чёрный"
        case .slide: "Скольжение"
        case .push: "Выталкивание"
        case .zoom: "Приближение"
        case .blur: "Расфокус"
        case .wipe: "Шторка"
        case .iris: "Радиальное раскрытие"
        case .flash: "Вспышка"
        case .split: "Две створки"
        }
    }
}

enum CutDirection: String, Codable, CaseIterable {
    case left, right, up, down
    var title: String {
        switch self {
        case .left: "Влево"
        case .right: "Вправо"
        case .up: "Вверх"
        case .down: "Вниз"
        }
    }
    var vertical: Bool { self == .up || self == .down }
    var sign: CGFloat { self == .left || self == .down ? -1 : 1 }
}

struct CaptionWord: Codable, Equatable {
    var start: Double
    var end: Double
    var location: Int
    var length: Int

    var range: NSRange { NSRange(location: location, length: length) }
}

enum StarterTemplate: String, CatalogMaterial {
    case review, interview, collection, slideshow, travel, dynamic
    static let category = "Шаблоны монтажа"
    var title: String {
        switch self {
        case .review: "Короткий обзор"
        case .interview: "Разговорный ролик"
        case .collection: "Подборка"
        case .slideshow: "Слайд-шоу"
        case .travel: "Дневник поездки"
        case .dynamic: "Динамичный монтаж"
        }
    }

    var canvas: Canvas {
        switch self {
        case .review, .interview, .dynamic: .portrait
        case .collection: .square
        case .slideshow, .travel: .landscape
        }
    }

    var slots: [String] {
        switch self {
        case .review: ["Вступление", "Главная деталь", "Вывод"]
        case .interview: ["Представление", "Основная реплика", "Заключение"]
        case .collection: ["Первый объект", "Второй объект", "Третий объект"]
        case .slideshow: ["Первое фото", "Второе фото", "Третье фото"]
        case .travel: ["Начало маршрута", "Место поездки", "Финальный вид"]
        case .dynamic: ["Первое движение", "Второе движение", "Акцент"]
        }
    }

    var colors: [UIColor] {
        switch self {
        case .review: [.systemIndigo, .systemPurple, .systemBlue]
        case .interview: [.systemTeal, .systemBlue, .systemIndigo]
        case .collection: [.systemPink, .systemRed, .systemOrange]
        case .slideshow: [.systemBrown, .systemTeal, .systemPurple]
        case .travel: [.systemCyan, .systemBlue, .systemGreen]
        case .dynamic: [.systemPurple, .systemPink, .systemOrange]
        }
    }

    var inputs: String {
        switch self {
        case .slideshow: "Три фотографии. Музыка по желанию."
        case .interview: "Три видео с речью или фото с отдельной голосовой дорожкой."
        default: "Три видео или фотографии. Музыка по желанию."
        }
    }

    private var recipe: (ColorPreset, CutTransition, CaptionPreset, Double) {
        switch self {
        case .review: (.neutral, .slide, .headline, 2.3)
        case .interview: (.soft, .dissolve, .dialogue, 3.2)
        case .collection: (.vivid, .zoom, .contrast, 1.8)
        case .slideshow: (.silver, .blur, .documentary, 2.7)
        case .travel: (.warm, .iris, .travel, 2.5)
        case .dynamic: (.dusk, .push, .broadcast, 1.3)
        }
    }

    func makeProject(media: URL) throws -> EditProject {
        var project = EditProject()
        project.name = title
        project.canvas = canvas
        let (filter, transition, style, seconds) = recipe
        let size = CGSize(width: canvas.size.width / 2, height: canvas.size.height / 2)
        var created: [URL] = []
        do {
            for index in slots.indices {
                let name = "template-\(rawValue)-\(index + 1)-v1"
                let url = media.appendingPathComponent(name + ".jpg")
                if !FileManager.default.fileExists(atPath: url.path) {
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                        let bounds = CGRect(origin: .zero, size: size)
                        colors[index].withAlphaComponent(1).setFill()
                        context.fill(bounds)
                        UIColor.black.withAlphaComponent(0.55).setFill()
                        context.fill(bounds)
                        UIColor.white.withAlphaComponent(0.12).setFill()
                        let side = size.width * 0.24
                        let x = size.width * 0.10 + Double(index) * size.width * 0.19
                        UIBezierPath(roundedRect: CGRect(x: x, y: size.height * 0.23, width: side, height: side), cornerRadius: 22).fill()
                        let text = NSAttributedString(string: slots[index], attributes: [
                            .font: UIFont.systemFont(ofSize: size.width * 0.051, weight: .semibold),
                            .foregroundColor: UIColor.white
                        ])
                        text.draw(at: CGPoint(x: size.width * 0.10, y: size.height * 0.55))
                    }
                    guard let jpeg = image.jpegData(compressionQuality: 0.8) else { throw EditError.message("Не удалось создать кадр шаблона.") }
                    try jpeg.write(to: url, options: .atomic)
                    created.append(url)
                }
                var clip = Clip(file: url.lastPathComponent, name: slots[index], kind: .image,
                                sourceLength: seconds, sourceEnd: seconds)
                clip.isTemplatePlaceholder = true
                clip.colorPreset = filter
                clip.colorIntensity = 0.55
                if index + 1 < slots.count {
                    clip.transition = min(0.48, seconds / 3)
                    clip.transitionMaterial = transition
                }
                if self == .dynamic && index == slots.count - 1 {
                    clip.videoEffect = ClipVideoEffect(material: .chromatic, intensity: 0.45, sourceStart: 0.25, sourceEnd: 0.95)
                }
                project.primary.append(clip)
            }
        } catch {
            for url in created { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        if let clip = project.primary.first {
            var line = Caption(clipID: clip.id, text: title, start: 0, end: seconds * 0.7)
            line.placement = TitlePlacement(start: 0.15, end: seconds * 0.8)
            style.apply(to: &line)
            project.captions.append(line)
        }
        return project
    }
}

struct StarterTemplatePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var choice: StarterTemplate?
    let create: (StarterTemplate) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(StarterTemplate.allCases) { template in
                        Button { choice = template } label: { card(template, expanded: false) }
                            .buttonStyle(.plain)
                    }
                }.padding(16)
            }
            .navigationTitle("Готовые шаблоны")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .sheet(item: $choice) { template in
                VStack(alignment: .leading, spacing: 16) {
                    card(template, expanded: true)
                    Button("Создать проект из шаблона") { create(template); choice = nil; dismiss() }
                        .buttonStyle(.borderedProminent).foregroundStyle(.black)
                }.padding(18).presentationDetents([.medium, .large])
            }
        }
    }

    private func card(_ template: StarterTemplate, expanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                ForEach(template.slots.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(uiColor: template.colors[index]).gradient)
                        .overlay {
                            Text(template.slots[index]).font(.caption2.weight(.semibold))
                                .multilineTextAlignment(.center).foregroundStyle(.white).padding(5)
                        }
                }
            }.frame(height: expanded ? 130 : 62)
            Text(template.title).font(.headline)
            Text(template.inputs).font(.caption).foregroundStyle(.secondary)
        }.padding(10).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct MaterialThumbnail: View {
    enum Sample: Hashable {
        case color(ColorPreset), effect(VideoEffect), cut(CutTransition)
    }

    let sample: Sample
    @State private var bitmap: UIImage?
    private static let context = CIContext()

    var body: some View {
        Group {
            if let bitmap { Image(uiImage: bitmap).resizable() }
            else { Rectangle().fill(.white.opacity(0.08)) }
        }
        .frame(width: 84, height: 41)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: sample) {
            let frame = CGRect(x: 0, y: 0, width: 168, height: 82)
            let base = CIImage(color: CIColor(red: 0.09, green: 0.23, blue: 0.47)).cropped(to: frame)
            let light = CIImage(color: CIColor(red: 0.91, green: 0.49, blue: 0.17))
                .cropped(to: CGRect(x: 14, y: 14, width: 80, height: 55))
            let center = CIImage(color: CIColor(red: 0.32, green: 0.71, blue: 0.38))
                .cropped(to: CGRect(x: 100, y: 18, width: 53, height: 65))
            let pattern = center.composited(over: light.composited(over: base))
            let styled: CIImage
            switch sample {
            case .color(let value): styled = MaterialRenderer.color(value, strength: 0.8, image: pattern)
            case .effect(let value): styled = MaterialRenderer.effect(value, strength: 0.8, image: pattern, time: 0.31)
            case .cut(let value):
                let incoming = MaterialRenderer.color(.cool, strength: 1, image: pattern.oriented(.down))
                styled = MaterialRenderer.transition(value, direction: .left, progress: 0.52,
                                                     outgoing: pattern, incoming: incoming, canvas: frame)
            }
            if let image = Self.context.createCGImage(styled, from: frame) { bitmap = UIImage(cgImage: image) }
        }
    }
}
