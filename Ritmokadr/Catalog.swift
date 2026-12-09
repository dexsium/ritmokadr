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
    case inter, robotomono, notosans, notoserif, comfortaa, oswald, playfairdisplay
    case caveat, marckscript, russoone, rubik, montserrat, firasans, bellota
    case bangers, asul, jetbrainsmono, bebasneue, oregano, dmsans, arvo
    case bitter, unbounded, alumnisans, martianmono, staatliches, barlow, bevan
    case baloo2, bowlbyonesc, corben, tektur, yanonekaffeesatz, grenze, cantarell
    case alexbrush, italianno, belleza, bonanova, sourcesans3, fredoka, tradewinds
    case rozhaone, pontanosans, trocchi, merienda, ibmplexsans, juliussansone, bodonimoda
    case fugazone, carlito, yesevaone, comicrelief, ebgaramond, orelegaone, lalezar
    case opensans, ptsans, kalnia, publicsans, nobile, readexpro, heptaslab
    case aoboshione, xanhmono, oranienbaum, poppins, oldstandardtt, newsreader, quicksand
    case splinesans, redhatdisplay, georama, spacegrotesk, cabin, koho, wixmadefordisplay
    case grandstander, secularone, worksans, leaguegothic, ruslandisplay, notosansthai, notoserifthai
    case notosanshebrew, cairo, alexandria, notonaskharabic, amiri, zain, tajawal
    case blackhansans, nanummyeongjo, jua, mplus1p, sawarabimincho, dotgothic16, zcoolkuaile
    case longcang, anton, gravitasone, archivo, archivoblack, rubikglitch, rubikspraypaint
    case rubikvinyl, rubikwetpaint, rubikmicrobe, rubikpuddles, bungee, silkscreen, jersey10
    case creepster, nosifer, rye, graduate, concertone, pattaya, pacifico
    case greatvibes, comforter, badscript, neucha, pangolin, rubikmonoone, unifrakturmaguntia
    case cinzel, cinzeldecorative, righteous, blackopsone, chonburi, biorhyme, shrikhand
    case chelseamarket, rocknrollone, reggaeone, wireone, sacramento, sofia, caveatbrush, huninn
    static let category = "Шрифты"

    enum Script: String, CaseIterable, Decodable {
        case latin, cyrillic, japanese, korean, chinese, arabic, thai, hebrew

        var title: String {
            switch self {
            case .latin: "Латиница"
            case .cyrillic: "Кириллица"
            case .japanese: "Японский"
            case .korean: "Корейский"
            case .chinese: "Китайский"
            case .arabic: "Арабский"
            case .thai: "Тайский"
            case .hebrew: "Иврит"
            }
        }

        var sample: String {
            switch self {
            case .latin: "Az"
            case .cyrillic: "АяЁёЩъ"
            case .japanese: "日本語かなカナ"
            case .korean: "한글"
            case .chinese: "中文你好"
            case .arabic: "سلام"
            case .thai: "ภาษาไทย"
            case .hebrew: "שלום"
            }
        }
    }

    private struct Metadata: Decodable {
        let id: CatalogFont
        let name: String
        let aliases: [String]?
        let scripts: [Script]
    }

    private static let metadata: [Self: Metadata] = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "Fonts"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([Metadata].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
    }()

    var title: String { Self.metadata[self]?.name ?? rawValue }
    var license: String { "OFL-1.1" }
    var scripts: [Script] { Self.metadata[self]?.scripts ?? [] }

    func matches(_ query: String) -> Bool {
        query.isEmpty || title.localizedCaseInsensitiveContains(query) ||
            Self.metadata[self]?.aliases?.contains(where: { $0.localizedCaseInsensitiveContains(query) }) == true
    }

    private static let registrationLock = NSLock()
    private static var names: [Self: String] = [:]

    private var registeredName: String? {
        Self.registrationLock.lock()
        defer { Self.registrationLock.unlock() }
        if let name = Self.names[self] { return name }
        guard let url = Bundle.main.url(forResource: rawValue, withExtension: "ttf", subdirectory: "Fonts"),
              let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first,
              let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String else { return nil }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        Self.names[self] = name
        return name
    }

    func font(size: CGFloat, weight: CaptionWeight = .regular) -> UIFont? {
        guard let name = registeredName, let base = UIFont(name: name, size: size) else { return nil }
        guard weight != .regular else { return base }
        let variation = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
        let descriptor = base.fontDescriptor.addingAttributes([variation: [NSNumber(value: 0x77676874): weight == .bold ? 700 : 600]])
        return UIFont(descriptor: descriptor, size: size)
    }
}

struct TitleTreatment: Identifiable {
    enum Surface: String {
        case clear, strip, paper, brush, badge, outline, glow, shadow, metal
        case faintOutline, distressedOutline, doubleOutline, neon, electric
        case tape, grain, hatch, burst, flame, drips
    }
    let id: String
    let title: String
    let surface: Surface
    let ink: UInt32
    let accent: UInt32
    let intensity: Double
    var category: String {
        switch surface {
        case .clear, .outline, .shadow, .faintOutline, .distressedOutline, .doubleOutline: "Контуры и тени"
        case .glow, .metal, .neon, .electric: "Свет и металл"
        default: "Плашки и фактуры"
        }
    }

    static func color(_ rgb: UInt32) -> UIColor {
        UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

struct TitleTemplateField: Identifiable {
    let id: String
    let label: String
    var scale: CGFloat = 0.62
    var background: UInt32? = nil
    var ink: UInt32? = nil
}

struct TitleTemplateMaterial: Identifiable {
    let id: String
    let title: String
    let treatment: TitleTreatment
    let face: CatalogFont
    let secondary: Bool
    let entrance: String?

    var primaryLabel: String { Self.layouts[id]?.primary ?? "Текст титра" }

    var fields: [TitleTemplateField] {
        Self.layouts[id]?.fields ?? (secondary ? [.init(id: "line-2", label: "Дополнительная строка")] : [])
    }

    var primaryFieldBackground: UInt32? { Self.layouts[id]?.background }
    var primaryFieldInk: UInt32? { Self.layouts[id]?.ink }

    private struct Layout {
        let primary: String
        let fields: [TitleTemplateField]
        var background: UInt32? = nil
        var ink: UInt32? = nil
    }

    private static let layouts: [String: Layout] = [
        "text-template-017": .init(primary: "Начало фразы", fields: [
            .init(id: "line-2", label: "Вторая строка", scale: 0.91),
            .init(id: "line-3", label: "Финальная строка", scale: 0.91)
        ]),
        "text-template-022": .init(primary: "Первое слово", fields: [
            .init(id: "line-2", label: "Второе слово")
        ]),
        "text-template-034": .init(primary: "Верхняя строка", fields: [
            .init(id: "line-2", label: "Средняя строка", scale: 0.91),
            .init(id: "line-3", label: "Нижняя строка", scale: 0.91)
        ]),
        "text-template-040": .init(primary: "Дата", fields: [
            .init(id: "line-2", label: "Записка")
        ]),
        "text-template-042": .init(primary: "Первый призыв", fields: [
            .init(id: "line-2", label: "Второй призыв", scale: 0.91)
        ]),
        "text-template-044": .init(primary: "Метка", fields: [
            .init(id: "line-2", label: "Вопрос", background: 0xf4eee2, ink: 0x221b28),
            .init(id: "line-3", label: "Уточнение", background: 0xf4eee2, ink: 0x221b28),
            .init(id: "line-4", label: "Приглашение к ответу", background: 0xf4eee2, ink: 0x221b28)
        ], background: 0xf4eee2, ink: 0x221b28),
        "text-template-051": .init(primary: "Заголовок", fields: [
            .init(id: "line-2", label: "Имя или тема")
        ]),
        "text-template-055": .init(primary: "Первый призыв", fields: [
            .init(id: "line-2", label: "Второй призыв", scale: 0.91)
        ]),
        "text-template-056": .init(primary: "Первая полоска", fields: [
            .init(id: "line-2", label: "Вторая полоска", scale: 0.91, background: 0xf4eee2, ink: 0x221b28)
        ], background: 0xf4eee2, ink: 0x221b28),
        "text-template-064": .init(primary: "Первая строка", fields: [
            .init(id: "line-2", label: "Вторая строка", scale: 0.91),
            .init(id: "line-3", label: "Третья строка", scale: 0.91),
            .init(id: "line-4", label: "Четвёртая строка", scale: 0.91)
        ]),
        "text-template-068": .init(primary: "Цитата", fields: [
            .init(id: "line-2", label: "Подпись")
        ]),
        "text-template-073": .init(primary: "Первая строка", fields: [
            .init(id: "line-2", label: "Вторая строка", scale: 0.91, background: 0xf4eee2, ink: 0x221b28),
            .init(id: "line-3", label: "Третья строка", scale: 0.91, background: 0xf4eee2, ink: 0x221b28)
        ], background: 0xf4eee2, ink: 0x221b28),
        "text-template-075": .init(primary: "Верхняя строка", fields: [
            .init(id: "line-2", label: "Средняя строка", scale: 0.91),
            .init(id: "line-3", label: "Нижняя строка", scale: 0.91)
        ]),
        "text-template-077": .init(primary: "Первое слово", fields: [
            .init(id: "line-2", label: "Второе слово", scale: 0.91)
        ]),
        "text-template-087": .init(primary: "Роль 1", fields: [
            .init(id: "line-2", label: "Имя 1", scale: 0.8),
            .init(id: "line-3", label: "Роль 2"),
            .init(id: "line-4", label: "Имя 2", scale: 0.8),
            .init(id: "line-5", label: "Роль 3"),
            .init(id: "line-6", label: "Имя 3", scale: 0.8)
        ]),
        "text-template-089": .init(primary: "Первая строка", fields: [
            .init(id: "line-2", label: "Вторая строка", scale: 0.91),
            .init(id: "line-3", label: "Третья строка", scale: 0.91)
        ]),
        "text-template-092": .init(primary: "Верхняя строка", fields: [
            .init(id: "line-2", label: "Нижняя строка", scale: 0.91)
        ]),
        "text-template-095": .init(primary: "Первое слово", fields: [
            .init(id: "line-2", label: "Второе слово", scale: 0.91)
        ]),
        "text-template-097": .init(primary: "Первая полоска", fields: [
            .init(id: "line-2", label: "Вторая полоска", scale: 0.91, background: 0xf4eee2, ink: 0x221b28)
        ], background: 0xf4eee2, ink: 0x221b28),
        "text-template-099": .init(primary: "Главное слово", fields: [
            .init(id: "line-2", label: "Число 1"),
            .init(id: "line-3", label: "Слово 2"),
            .init(id: "line-4", label: "Число 2")
        ]),
        "text-template-100": .init(primary: "Первая строка", fields: [
            .init(id: "line-2", label: "Вторая строка", scale: 0.91),
            .init(id: "line-3", label: "Третья строка", scale: 0.91)
        ]),
        "text-template-106": .init(primary: "Первая строка", fields: [
            .init(id: "line-2", label: "Вторая строка", scale: 0.91)
        ]),
        "text-template-108": .init(primary: "Верхняя рамка", fields: [
            .init(id: "line-2", label: "Средняя рамка", scale: 0.91, background: 0xf4eee2, ink: 0x221b28),
            .init(id: "line-3", label: "Нижняя рамка", scale: 0.91, background: 0xf4eee2, ink: 0x221b28)
        ], background: 0xf4eee2, ink: 0x221b28),
        "text-template-111": .init(primary: "Призыв 1", fields: [
            .init(id: "line-2", label: "Призыв 2", scale: 0.91, background: 0xc82446),
            .init(id: "line-3", label: "Призыв 3", scale: 0.91, background: 0xc82446),
            .init(id: "line-4", label: "Призыв 4", scale: 0.91, background: 0xc82446)
        ], background: 0xc82446),
        "text-template-115": .init(primary: "Заголовок", fields: [
            .init(id: "line-2", label: "Подпись")
        ]),
        "text-template-116": .init(primary: "Вопрос", fields: [
            .init(id: "line-2", label: "Уточнение", scale: 0.91),
            .init(id: "line-3", label: "Приглашение к ответу", scale: 0.91)
        ]),
        "text-template-121": .init(primary: "Начало записки", fields: [
            .init(id: "line-2", label: "Конец записки")
        ]),
        "text-template-124": .init(primary: "Верхняя строка", fields: [
            .init(id: "line-2", label: "Акцентная строка", scale: 0.91)
        ]),
        "text-template-125": .init(primary: "Заголовок", fields: [
            .init(id: "line-2", label: "Подпись")
        ]),
        "text-template-128": .init(primary: "Название подборки", fields: [
            .init(id: "line-2", label: "Подпись")
        ]),
        "text-template-129": .init(primary: "Верхняя строка", fields: [
            .init(id: "line-2", label: "Нижняя строка", scale: 0.91)
        ]),
        "text-template-134": .init(primary: "Верхняя строка", fields: [
            .init(id: "line-2", label: "Нижняя строка", scale: 0.91)
        ]),
        "text-template-136": .init(primary: "Заголовок", fields: [
            .init(id: "line-2", label: "Подстрочник")
        ]),
        "text-template-138": .init(primary: "Верхняя строка", fields: [
            .init(id: "line-2", label: "Вторая строка", scale: 0.91),
            .init(id: "line-3", label: "Третья строка", scale: 0.91),
            .init(id: "line-4", label: "Нижняя строка", scale: 0.91)
        ]),
        "text-template-140": .init(primary: "Первая строка", fields: [
            .init(id: "line-2", label: "Вторая строка", scale: 0.91),
            .init(id: "line-3", label: "Третья строка", scale: 0.91)
        ]),
        "text-template-142": .init(primary: "Вопрос", fields: [
            .init(id: "line-2", label: "Уточнение", scale: 0.91, background: 0xf4eee2, ink: 0x221b28),
            .init(id: "line-3", label: "Новые идеи", scale: 0.91, background: 0xf4eee2, ink: 0x221b28)
        ], background: 0xf4eee2, ink: 0x221b28),
        "text-template-150": .init(primary: "Основной текст", fields: [
            .init(id: "line-2", label: "Текст на полоске")
        ]),
        "text-template-155": .init(primary: "Первая строка", fields: [
            .init(id: "line-2", label: "Вторая строка", scale: 0.91)
        ]),
    ]

    func apply(to caption: inout Caption) {
        caption.selectTitleTemplate(id)
    }

}

enum ExpandedTitleCatalog {
    static let bubbles = [
        TitleTreatment(id: "bubble-note", title: "Заметка", surface: .paper, ink: 0x221b28, accent: 0xffe9ad, intensity: 0.6),
        TitleTreatment(id: "bubble-talk", title: "Реплика", surface: .badge, ink: 0x151321, accent: 0xf1edff, intensity: 0.75),
        TitleTreatment(id: "bubble-alert", title: "Сообщение", surface: .badge, ink: 0xffffff, accent: 0x9d1c48, intensity: 0.7),
        TitleTreatment(id: "bubble-caption", title: "Подпись", surface: .strip, ink: 0xffffff, accent: 0x232a50, intensity: 0.5)
    ]

    static func treatment(for caption: Caption) -> TitleTreatment? {
        if let effect = effects.first(where: { $0.id == caption.titleMaterialID }) { return effect }
        return bubble(for: caption) ?? template(for: caption)?.treatment
    }

    static func bubble(for caption: Caption) -> TitleTreatment? { bubbles.first { $0.id == caption.titleBubbleID } }

    static func template(for caption: Caption) -> TitleTemplateMaterial? {
        templates.first { $0.id == caption.titleTemplateID }
    }
}

enum TextAnimationPhase: String, CaseIterable, Identifiable {
    case enter = "Ввод", exit = "Вывод", loop = "Зациклить"
    var id: Self { self }
}

struct TextMotion {
    struct Detail {
        enum Kind { case particles, cursor, flare, flame, smoke, wires, split, echoes, chromatic }
        let kind: Kind
        let color: UInt32
        let progress: Double
        var strength: Double { sin(progress * .pi) }
    }

    var detail: Detail?
    var opacity = 1.0
    var offset = 0.0
    var scale = 1.0
    var x = 0.0
    var degrees = 0.0
    var reveal = 1.0

    mutating func combine(_ other: Self) {
        opacity *= other.opacity
        offset += other.offset
        scale *= other.scale
        x += other.x
        degrees += other.degrees
        reveal = min(reveal, other.reveal)
        if let detail = other.detail { self.detail = detail }
    }
}

struct TitleMotionPreset: Identifiable {
    enum Shape { case fade, wipe, steps, rise, side, scale, turn, flash, wave, glitch }
    let id: String
    let title: String
    let shape: Shape
    let amount: Double
    let direction: Double

    func motion(_ progress: Double) -> TextMotion {
        let t = min(1, max(0, progress))
        var result = basicMotion(t)
        if let detail = Self.details[id], t > 0, t < 1 {
            result.detail = .init(kind: detail.0, color: detail.1, progress: t)
        }
        return result
    }

    private static let details: [String: (TextMotion.Detail.Kind, UInt32)] = [
        "particles": (.particles, 0xd7e9ff), "neon-yellow": (.cursor, 0xf8ef48),
        "dream": (.flare, 0xf5ebff), "flame-flash": (.flame, 0xf97038),
        "smoke": (.smoke, 0xe9ebf2), "shine-slide": (.flare, 0xb9e8ff),
        "ray-cursor": (.cursor, 0xaaaaff), "soft-entry": (.smoke, 0xc3c5cf),
        "glitch-swing": (.chromatic, 0xef68a7), "typewriter": (.cursor, 0xffffff),
        "burn": (.flame, 0xffc241), "phantom": (.flare, 0xd8d3fb),
        "cyber": (.chromatic, 0x52eeec), "dust": (.particles, 0xffce73),
        "fire-lunge": (.flame, 0xfc3e32), "bracket": (.cursor, 0xf4f2ff),
        "amber-line": (.cursor, 0xffb455), "stripe": (.flare, 0x82c9ff),
        "gold-wire": (.wires, 0xffb843), "silk-fire": (.wires, 0xffe6ba),
        "both-sides": (.split, 0xe8edff), "progression": (.echoes, 0x908ba5),
        "spam": (.echoes, 0xfff9f2), "moire": (.chromatic, 0xcd88fb),
        "layer-shadow": (.echoes, 0xaf5aff)
    ]

    private func basicMotion(_ progress: Double) -> TextMotion {
        let t = min(1, max(0, progress))
        let ease = 1 - pow(1 - t, 3)
        let tail = 1 - ease
        switch shape {
        case .fade: return TextMotion(opacity: pow(t, amount))
        case .wipe: return TextMotion(opacity: 0.3 + ease * 0.7, reveal: pow(t, amount))
        case .steps:
            let count = max(2, amount)
            return TextMotion(opacity: ease, x: direction * tail * 0.025, reveal: floor(t * count) / count)
        case .rise: return TextMotion(opacity: ease, offset: direction * amount * tail)
        case .side: return TextMotion(opacity: ease, x: direction * amount * tail)
        case .scale: return TextMotion(opacity: ease, scale: 1 + direction * amount * tail)
        case .turn: return TextMotion(opacity: ease, scale: 1 - 0.18 * tail, degrees: direction * amount * tail)
        case .flash:
            let pulse = sin(t * amount * .pi)
            return TextMotion(opacity: min(1, max(0, ease + pulse * tail * 0.4)), scale: 1 + 0.11 * pulse * tail)
        case .wave:
            let wave = sin(t * amount * .pi) * tail
            return TextMotion(opacity: ease, offset: direction * wave * 0.09, scale: 1 + 0.15 * wave)
        case .glitch:
            let jitter = sin(floor(t * 36) * amount) * tail
            return TextMotion(opacity: ease, scale: 1 + 0.06 * jitter, x: direction * jitter * 0.1, degrees: jitter * 8)
        }
    }

    func loop(_ phase: Double) -> TextMotion {
        let pulse = sin(phase * 2 * .pi)
        switch shape {
        case .rise: return TextMotion(offset: amount * pulse * 0.25)
        case .turn: return TextMotion(degrees: amount * pulse * 0.25)
        case .scale: return TextMotion(scale: 1 + amount * pulse * 0.18)
        default: return TextMotion(opacity: 0.86 + pulse * 0.14, x: amount * 0.01 * pulse)
        }
    }

    static let entrance: [Self] = [
        make("single", "По одному", .steps, 5), make("type-two", "Тип 2", .steps, 12, -1),
        make("particles", "Появление частиц", .wipe, 1.18), make("letters", "Буква за буквой", .steps, 18),
        make("dark-fade", "Затемнение", .fade, 1.9), make("wipe-right", "Стирание вправо", .wipe, 1),
        make("unfold", "Разворачивающийся…", .turn, 28), make("neon-yellow", "Жёлтый неон", .wipe, 0.62),
        make("dream", "Свет мечты", .flash, 2), make("flame-flash", "Вспышка пламени", .flash, 5),
        make("smoke", "Дымовой поток", .wave, 1.4), make("shine-slide", "Слайд с сиянием", .side, 0.12),
        make("zoom-in", "Приближение и раз…", .scale, 0.42), make("lift-a", "Подъём", .rise, 0.10, -1),
        make("step-up", "Шаг вверх", .wave, 2.2, -1), make("accent", "Громкий акцент", .scale, 0.35, -1),
        make("drive-in", "Заезд", .side, 0.26, -1), make("scale-reveal", "Проявление с увели…", .scale, 0.13, -1),
        make("ray-cursor", "Лучевой курсор", .wipe, 0.65), make("drop", "Смещение вниз", .rise, 0.16),
        make("fade-down", "Выцветание вниз", .rise, 0.055), make("soft-entry", "Появление с размы…", .fade, 0.7),
        make("random-type", "Произвольный печ…", .steps, 7, 1), make("slide-left", "Выдвижение слева", .side, 0.19, -1),
        make("glitch-swing", "Взмах с глитчем", .glitch, 2.7), make("roll", "Развернуть", .turn, 78, -1),
        make("gentle", "Плавное появление", .fade, 1.15), make("fold-3d", "3D-появление скол…", .turn, 49),
        make("shift-up", "Сдвиг вверх", .rise, 0.22, -1), make("typewriter", "Печатная машинка", .steps, 25),
        make("burn", "Пылающий", .flash, 13), make("phantom", "Фантомное свечение", .flash, 7),
        make("cyber", "Кибермикс", .glitch, 4.1, -1), make("dust", "Свечение пыли (по…", .flash, 3.2),
        make("fire-lunge", "Огненный рывок", .scale, 0.65), make("bracket", "Курсор-скобка", .steps, 9),
        make("amber-line", "Янтарная линия", .wipe, 1.6), make("stripe", "Полосный удар-I", .wipe, 2.2),
        make("gold-wire", "Золотые проволоки", .wave, 4.8), make("stun", "Ошеломляющее по…", .scale, 0.6, -1),
        make("silk-fire", "Шелковистый огонь", .wave, 3.4, -1), make("both-sides", "Из разных сторон", .fade, 0.82),
        make("manifest", "Манифестация", .turn, 16, -1), make("progression", "Прогрессия", .wipe, 0.4),
        make("spam", "Спам текста", .glitch, 7.4), make("moire", "Муаровый глитч", .glitch, 9.2, -1),
        make("lift-b", "Подъём · волна", .wave, 6, -1), make("layer-shadow", "Многослойные тени", .scale, 0.28),
        make("right-entry", "Появление справа н…", .side, 0.18), make("basic", "Базовое появление", .fade, 1)
    ]
    static let exits = [make("out-fade", "Затухание", .fade, 1), make("out-side", "Уход влево", .side, 0.2, -1),
                        make("out-drop", "Уход вниз", .rise, 0.15, -1), make("out-shrink", "Сжатие", .scale, 0.5, -1),
                        make("out-roll", "Поворот", .turn, 42), make("out-wipe", "Стирание", .wipe, 1)]
    static let loops = [make("loop-float", "Парение", .rise, 0.08), make("loop-sway", "Качание", .turn, 20),
                        make("loop-pulse", "Пульс", .scale, 0.5), make("loop-light", "Мерцание", .flash, 1)]

    static func materials(_ phase: TextAnimationPhase) -> [Self] {
        switch phase {
        case .enter: entrance
        case .exit: exits
        case .loop: loops
        }
    }

    private static func make(_ id: String, _ title: String, _ shape: Shape, _ amount: Double, _ direction: Double = 1) -> Self {
        Self(id: id, title: title, shape: shape, amount: amount, direction: direction)
    }
}


extension ExpandedTitleCatalog {
    static let effects: [TitleTreatment] = [effects1, effects2, effects3, effects4].flatMap { $0 }

    private static let effects1: [TitleTreatment] = [
        .init(id: "text-effect-001", title: "Почти прозрачные тёмные буквы с тонким контуром", surface: .faintOutline, ink: 0x222127, accent: 0x56545d, intensity: 0.28),
        .init(id: "text-effect-002", title: "Серый контур", surface: .outline, ink: 0xffffff, accent: 0x9898a5, intensity: 0.52),
        .init(id: "text-effect-003", title: "Белый текст на чёрной полосе", surface: .strip, ink: 0xffffff, accent: 0x111015, intensity: 0.56),
        .init(id: "text-effect-004", title: "Белый текст с глубокой тенью", surface: .shadow, ink: 0xffffff, accent: 0xefeff7, intensity: 0.63),
        .init(id: "text-effect-005", title: "Потёртый контур", surface: .distressedOutline, ink: 0x211f25, accent: 0xa0a0a9, intensity: 0.74),
        .init(id: "text-effect-006", title: "Тонкий серый контур", surface: .outline, ink: 0xffffff, accent: 0x7d7e88, intensity: 0.22),
        .init(id: "text-effect-007", title: "Чистый белый контур", surface: .outline, ink: 0xffffff, accent: 0xf5f5f8, intensity: 0.37),
        .init(id: "text-effect-008", title: "Чёрные буквы на рваном белом мазке", surface: .brush, ink: 0x1b1824, accent: 0xefeff7, intensity: 0.91),
        .init(id: "text-effect-009", title: "Чёрные буквы в белом ореоле", surface: .glow, ink: 0x1b1824, accent: 0xefeff7, intensity: 0.35),
        .init(id: "text-effect-010", title: "Частично скрытые серые буквы", surface: .metal, ink: 0x101017, accent: 0x676772, intensity: 0.16),
        .init(id: "text-effect-011", title: "Чёрные буквы на жёлтой фактуре", surface: .grain, ink: 0x18151a, accent: 0xffd340, intensity: 0.55),
        .init(id: "text-effect-012", title: "Чёрные буквы на белой бумажной наклейке", surface: .paper, ink: 0x171419, accent: 0xfaf8f3, intensity: 0.65),
        .init(id: "text-effect-013", title: "Белые буквы в красном ореоле", surface: .glow, ink: 0xffffff, accent: 0xef515c, intensity: 0.63),
        .init(id: "text-effect-014", title: "Контур в ярком белом свечении", surface: .neon, ink: 0xffffff, accent: 0xffffff, intensity: 0.9),
        .init(id: "text-effect-015", title: "Буквы в пламени", surface: .flame, ink: 0x211214, accent: 0xff9a34, intensity: 0.8),
        .init(id: "text-effect-016", title: "Тонкие буквы на белом мазке", surface: .brush, ink: 0xffffff, accent: 0xefeff7, intensity: 0.84),
        .init(id: "text-effect-017", title: "Толстый белый контур с чёрной сердцевиной", surface: .doubleOutline, ink: 0x1b1824, accent: 0xffffff, intensity: 0.8),
        .init(id: "text-effect-018", title: "Яркое белое размытие вокруг заливки", surface: .glow, ink: 0xffffff, accent: 0xefeff7, intensity: 0.94),
        .init(id: "text-effect-019", title: "Серый контур без выраженной заливки", surface: .outline, ink: 0xffffff, accent: 0x545461, intensity: 0.51),
        .init(id: "text-effect-020", title: "Белые буквы на красной полосе", surface: .strip, ink: 0xffffff, accent: 0xef515c, intensity: 0.49),
        .init(id: "text-effect-021", title: "Белые на чёрной тени", surface: .shadow, ink: 0xffffff, accent: 0xefeff7, intensity: 0.56),
        .init(id: "text-effect-022", title: "Чёрные на белой фактурной плашке", surface: .grain, ink: 0x1b1824, accent: 0xf4f2ee, intensity: 0.76),
        .init(id: "text-effect-023", title: "Ярко-жёлтые буквы на чёрной тени", surface: .shadow, ink: 0xffd45c, accent: 0xffd45c, intensity: 0.7),
        .init(id: "text-effect-024", title: "Тонкий серый текст", surface: .clear, ink: 0x96939e, accent: 0x96939e, intensity: 0.3),
    ]

    private static let effects2: [TitleTreatment] = [
        .init(id: "text-effect-025", title: "Чёрный текст на жёлтой бумаге", surface: .paper, ink: 0x1b1824, accent: 0xffd45c, intensity: 0.84),
        .init(id: "text-effect-026", title: "Чёрный текст на красной дымке", surface: .glow, ink: 0x1b1824, accent: 0xef515c, intensity: 0.91),
        .init(id: "text-effect-027", title: "Белый текст в красном мазке-свечении", surface: .glow, ink: 0xffffff, accent: 0xef515c, intensity: 0.35),
        .init(id: "text-effect-028", title: "Тёмно-красные потёки", surface: .drips, ink: 0x49131f, accent: 0x8c1f32, intensity: 0.85),
        .init(id: "text-effect-029", title: "Жёлто-красное пламя", surface: .flame, ink: 0xffda49, accent: 0xeb322b, intensity: 0.92),
        .init(id: "text-effect-030", title: "Красный текст с чёрной тенью", surface: .shadow, ink: 0xf94d5e, accent: 0xef515c, intensity: 0.56),
        .init(id: "text-effect-031", title: "Фиолетовый неон", surface: .neon, ink: 0xffffff, accent: 0xcb39ff, intensity: 0.75),
        .init(id: "text-effect-032", title: "Синий электрический контур", surface: .electric, ink: 0xf3fbff, accent: 0x277dff, intensity: 0.86),
        .init(id: "text-effect-033", title: "Жёлтая заливка", surface: .clear, ink: 0xffd45c, accent: 0xffd45c, intensity: 0.77),
        .init(id: "text-effect-034", title: "Белый контур с чёрной тенью", surface: .doubleOutline, ink: 0xf9f8ff, accent: 0x100f16, intensity: 0.58),
        .init(id: "text-effect-035", title: "Чёрный текст на белой наклонной полосе", surface: .tape, ink: 0x19151c, accent: 0xf4f1ef, intensity: 0.7),
        .init(id: "text-effect-036", title: "Чёрный текст на жёлтой рваной ленте", surface: .brush, ink: 0x1b1824, accent: 0xffd45c, intensity: 0.35),
        .init(id: "text-effect-037", title: "Белый текст на чёрном мазке", surface: .brush, ink: 0xffffff, accent: 0xefeff7, intensity: 0.42),
        .init(id: "text-effect-038", title: "Тёмные буквы на красном тумане", surface: .glow, ink: 0x2d0b10, accent: 0xa80f20, intensity: 0.63),
        .init(id: "text-effect-039", title: "Голубой ореол", surface: .glow, ink: 0x151622, accent: 0x4acfef, intensity: 0.78),
        .init(id: "text-effect-040", title: "Чёрно-белая штриховка", surface: .hatch, ink: 0x1b1824, accent: 0xf6f5f3, intensity: 0.84),
        .init(id: "text-effect-041", title: "Серый плоский текст", surface: .clear, ink: 0xbfbfc6, accent: 0xbfbfc6, intensity: 0.65),
        .init(id: "text-effect-042", title: "Светлый контур с бумажной крошкой", surface: .distressedOutline, ink: 0x221f29, accent: 0xf4f1ff, intensity: 0.55),
        .init(id: "text-effect-043", title: "Текст на бежевой крафтовой бумаге", surface: .paper, ink: 0x1b1824, accent: 0xe8c69b, intensity: 0.84),
        .init(id: "text-effect-044", title: "Жёлтая прямоугольная плашка", surface: .strip, ink: 0x1e1a21, accent: 0xffc634, intensity: 0.91),
        .init(id: "text-effect-045", title: "Белый мягкий свет", surface: .glow, ink: 0xffffff, accent: 0xc3bfc9, intensity: 0.52),
        .init(id: "text-effect-046", title: "Красно-белые потёки", surface: .drips, ink: 0xffffff, accent: 0xce243c, intensity: 0.8),
        .init(id: "text-effect-047", title: "Белый рваный мазок", surface: .grain, ink: 0x1b1824, accent: 0xffffff, intensity: 0.94),
        .init(id: "text-effect-048", title: "Наклонная жёлтая наклейка", surface: .tape, ink: 0x19151c, accent: 0xffd02a, intensity: 0.83),
    ]

    private static let effects3: [TitleTreatment] = [
        .init(id: "text-effect-049", title: "Белая скруглённая наклейка", surface: .badge, ink: 0x1b1824, accent: 0xefeff7, intensity: 0.63),
        .init(id: "text-effect-050", title: "Белый искристый контур", surface: .electric, ink: 0xf7f6ff, accent: 0xd7d1df, intensity: 0.48),
        .init(id: "text-effect-051", title: "Зелёная заливка с чёрной тенью", surface: .shadow, ink: 0x9af078, accent: 0x99ec6e, intensity: 0.77),
        .init(id: "text-effect-052", title: "Белый текст с объёмной чёрной тенью", surface: .shadow, ink: 0xffffff, accent: 0xefeff7, intensity: 0.84),
        .init(id: "text-effect-053", title: "Салатовая плашка", surface: .badge, ink: 0x15121b, accent: 0xa4fc63, intensity: 0.91),
        .init(id: "text-effect-054", title: "Золотой градиент", surface: .metal, ink: 0xffdf75, accent: 0x926023, intensity: 0.75),
        .init(id: "text-effect-055", title: "Белый текст на чёрной рваной полосе", surface: .brush, ink: 0xffffff, accent: 0x15131a, intensity: 0.71),
        .init(id: "text-effect-056", title: "Мягкое золото за белым текстом", surface: .glow, ink: 0xffffff, accent: 0xd8aa53, intensity: 0.57),
        .init(id: "text-effect-057", title: "Красная заливка с рельефом", surface: .metal, ink: 0xff3f46, accent: 0x8d1d23, intensity: 0.79),
        .init(id: "text-effect-058", title: "Серебристый объём", surface: .metal, ink: 0xf6f6ff, accent: 0x858796, intensity: 0.72),
        .init(id: "text-effect-059", title: "Жёлтая заливка с мягким свечением", surface: .glow, ink: 0xffd45c, accent: 0xffd45c, intensity: 0.7),
        .init(id: "text-effect-060", title: "Светящийся тонкий белый контур", surface: .neon, ink: 0x24212a, accent: 0xefeff7, intensity: 0.49),
        .init(id: "text-effect-061", title: "Холодная металлическая фактура", surface: .electric, ink: 0x202431, accent: 0x8da7c0, intensity: 0.46),
        .init(id: "text-effect-062", title: "Белый текст в синем ореоле", surface: .glow, ink: 0xffffff, accent: 0x65beff, intensity: 0.91),
        .init(id: "text-effect-063", title: "Бумажный белый прямоугольник", surface: .paper, ink: 0x201c24, accent: 0xf9f6ec, intensity: 0.49),
        .init(id: "text-effect-064", title: "Размытый белый контур", surface: .neon, ink: 0x24212a, accent: 0xcbc8d1, intensity: 0.64),
        .init(id: "text-effect-065", title: "Зелёный неон", surface: .neon, ink: 0xffffff, accent: 0x42ff24, intensity: 0.74),
        .init(id: "text-effect-066", title: "Чёрный контур", surface: .outline, ink: 0x1b1824, accent: 0x241e28, intensity: 0.56),
        .init(id: "text-effect-067", title: "Бежевый прямоугольник", surface: .paper, ink: 0x211a18, accent: 0xeddfc9, intensity: 0.68),
        .init(id: "text-effect-068", title: "Голубой неон", surface: .neon, ink: 0xffffff, accent: 0x18b6ff, intensity: 0.83),
        .init(id: "text-effect-069", title: "Жёлтый ореол за чёрно-белым контуром", surface: .neon, ink: 0x202127, accent: 0xffcf26, intensity: 0.94),
        .init(id: "text-effect-070", title: "Красный текст на чёрной плашке", surface: .strip, ink: 0xff3f48, accent: 0x16131b, intensity: 0.92),
        .init(id: "text-effect-071", title: "Белая заливка с тёмной тенью", surface: .shadow, ink: 0xffffff, accent: 0xefeff7, intensity: 0.91),
        .init(id: "text-effect-072", title: "Тёмный текст с кремовой фактурой", surface: .grain, ink: 0x292022, accent: 0xe9d6bc, intensity: 0.73),
    ]

    private static let effects4: [TitleTreatment] = [
        .init(id: "text-effect-073", title: "Зелёный текст на белой подложке", surface: .strip, ink: 0x4d772b, accent: 0xffffff, intensity: 0.51),
        .init(id: "text-effect-074", title: "Золотая заливка", surface: .metal, ink: 0xffce33, accent: 0xbc6c18, intensity: 0.54),
        .init(id: "text-effect-075", title: "Ледяной блик", surface: .electric, ink: 0xdfedff, accent: 0x78b2da, intensity: 0.73),
        .init(id: "text-effect-076", title: "Белый текст с красным бликом на чёрном фоне", surface: .neon, ink: 0xffffff, accent: 0x90263e, intensity: 0.58),
        .init(id: "text-effect-077", title: "Жёлтая комиксная вспышка", surface: .burst, ink: 0x180f18, accent: 0xffd139, intensity: 0.82),
        .init(id: "text-effect-078", title: "Белые буквы с красной обводкой", surface: .neon, ink: 0xffffff, accent: 0xef293e, intensity: 0.92),
        .init(id: "text-effect-079", title: "Тёмно-красный текст с тенью", surface: .shadow, ink: 0xf94d5e, accent: 0xef515c, intensity: 0.84),
        .init(id: "text-effect-080", title: "Чёрно-белый контур в золотом ореоле", surface: .neon, ink: 0xffffff, accent: 0xe5b958, intensity: 0.89),
        .init(id: "text-effect-081", title: "Чёрный текст на белой потёртой нашивке", surface: .grain, ink: 0x18161b, accent: 0xf7f7f2, intensity: 0.89),
        .init(id: "text-effect-082", title: "Белый текст с двойной чёрной и белой обводкой", surface: .doubleOutline, ink: 0xffffff, accent: 0x151219, intensity: 0.86),
        .init(id: "text-effect-083", title: "Чёрный текст на оранжевых языках огня", surface: .flame, ink: 0x211012, accent: 0xf66324, intensity: 0.93),
        .init(id: "text-effect-084", title: "Тёмные буквы с белой кромкой и зелёным ореолом", surface: .neon, ink: 0x222127, accent: 0x31ff60, intensity: 0.82),
        .init(id: "text-effect-085", title: "Белый текст с мягкой графитовой тенью", surface: .shadow, ink: 0xf4f5f8, accent: 0x111016, intensity: 0.38),
        .init(id: "text-effect-086", title: "Чёрные буквы в дымчато-сером ореоле", surface: .glow, ink: 0x121117, accent: 0xcacbd0, intensity: 0.76),
    ]
    static let templates: [TitleTemplateMaterial] = [templates1, templates2, templates3, templates4, templates5, templates6, templates7, reviewedTemplates].flatMap { $0 }

    private static let reviewedTemplates: [TitleTemplateMaterial] = [
        .init(id: "text-template-153", title: "Авторская подпись с разрядкой",
              treatment: .init(id: "text-template-153", title: "Авторская подпись с разрядкой", surface: .clear, ink: 0xe1d9cb, accent: 0x322c40, intensity: 0.75),
              face: .oranienbaum, secondary: false, entrance: nil),
        .init(id: "text-template-154", title: "Курсив с тёмной заливкой и светлым контуром",
              treatment: .init(id: "text-template-154", title: "Курсив с тёмной заливкой и светлым контуром", surface: .outline, ink: 0x211c29, accent: 0xf7f7ff, intensity: 0.75),
              face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-155", title: "Цитата на приклеенной записке",
              treatment: .init(id: "text-template-155", title: "Цитата на приклеенной записке", surface: .paper, ink: 0x231e21, accent: 0xf5ebd6, intensity: 0.75),
              face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-156", title: "Крупный белый Abc",
              treatment: .init(id: "text-template-156", title: "Крупный белый Abc", surface: .shadow, ink: 0xffffff, accent: 0x15141c, intensity: 0.75),
              face: .archivo, secondary: false, entrance: nil),
        .init(id: "text-template-158", title: "Печатный Abc на чёрной полосе",
              treatment: .init(id: "text-template-158", title: "Печатный Abc на чёрной полосе", surface: .strip, ink: 0xfff8ed, accent: 0x16131e, intensity: 0.75),
              face: .robotomono, secondary: false, entrance: nil),
    ]

    private static let templates1: [TitleTemplateMaterial] = [
        .init(id: "text-template-001", title: "Abc с засечками на чёрной плашке", treatment: .init(id: "text-template-001", title: "Abc с засечками на чёрной плашке", surface: .strip, ink: 0xffffff, accent: 0x241e28, intensity: 0.42), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-002", title: "Abc с белым свечением", treatment: .init(id: "text-template-002", title: "Abc с белым свечением", surface: .glow, ink: 0xffffff, accent: 0xefeff7, intensity: 0.49), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-003", title: "Abc на светлой плашке", treatment: .init(id: "text-template-003", title: "Abc на светлой плашке", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.56), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-004", title: "Abc с чёрной тенью", treatment: .init(id: "text-template-004", title: "Abc с чёрной тенью", surface: .shadow, ink: 0xffffff, accent: 0x241e28, intensity: 0.63), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-005", title: "Abc с контуром", treatment: .init(id: "text-template-005", title: "Abc с контуром", surface: .outline, ink: 0xffffff, accent: 0xff806c, intensity: 0.7), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-006", title: "контрастный ABC", treatment: .init(id: "text-template-006", title: "контрастный ABC", surface: .outline, ink: 0xffffff, accent: 0xffd06a, intensity: 0.77), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-007", title: "тонкий Abc с засечками", treatment: .init(id: "text-template-007", title: "тонкий Abc с засечками", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.84), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-008", title: "Abc в скруглённой плашке", treatment: .init(id: "text-template-008", title: "Abc в скруглённой плашке", surface: .badge, ink: 0x1b1824, accent: 0xf387b2, intensity: 0.91), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-009", title: "APPLICATION RITUAL", treatment: .init(id: "text-template-009", title: "APPLICATION RITUAL", surface: .shadow, ink: 0xffffff, accent: 0xaef074, intensity: 0.35), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-010", title: "moments", treatment: .init(id: "text-template-010", title: "moments", surface: .outline, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.42), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-011", title: "AURA с цветным смещением", treatment: .init(id: "text-template-011", title: "AURA с цветным смещением", surface: .strip, ink: 0xffffff, accent: 0xff806c, intensity: 0.49), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-012", title: "огненный FINAL", treatment: .init(id: "text-template-012", title: "огненный FINAL", surface: .brush, ink: 0xffffff, accent: 0xef515c, intensity: 0.56), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-013", title: "Super на красной плашке", treatment: .init(id: "text-template-013", title: "Super на красной плашке", surface: .strip, ink: 0xffffff, accent: 0xef515c, intensity: 0.63), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-014", title: "DANGER", treatment: .init(id: "text-template-014", title: "DANGER", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.7), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-015", title: "холодный AURA", treatment: .init(id: "text-template-015", title: "холодный AURA", surface: .strip, ink: 0xffffff, accent: 0x65beff, intensity: 0.77), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-016", title: "EDITOR", treatment: .init(id: "text-template-016", title: "EDITOR", surface: .clear, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.84), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-017", title: "фраза о мечте на чёрной плашке", treatment: .init(id: "text-template-017", title: "фраза о мечте на чёрной плашке", surface: .strip, ink: 0xffffff, accent: 0x241e28, intensity: 0.91), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-018", title: "CINEMATIC", treatment: .init(id: "text-template-018", title: "CINEMATIC", surface: .outline, ink: 0xffffff, accent: 0xffd06a, intensity: 0.35), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-019", title: "CLASSIC", treatment: .init(id: "text-template-019", title: "CLASSIC", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.42), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-020", title: "SCENES", treatment: .init(id: "text-template-020", title: "SCENES", surface: .clear, ink: 0xffffff, accent: 0xf387b2, intensity: 0.49), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-021", title: "красный THE END", treatment: .init(id: "text-template-021", title: "красный THE END", surface: .shadow, ink: 0xffffff, accent: 0xef515c, intensity: 0.56), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-022", title: "анимированный разброс букв", treatment: .init(id: "text-template-022", title: "анимированный разброс букв", surface: .outline, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.63), face: .playfairdisplay, secondary: false, entrance: "glitch-swing"),
        .init(id: "text-template-023", title: "EVENT", treatment: .init(id: "text-template-023", title: "EVENT", surface: .strip, ink: 0xffffff, accent: 0xff806c, intensity: 0.7), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-024", title: "ANOTHER MONTH", treatment: .init(id: "text-template-024", title: "ANOTHER MONTH", surface: .clear, ink: 0xffffff, accent: 0xffd06a, intensity: 0.77), face: .oswald, secondary: false, entrance: nil),
    ]

    private static let templates2: [TitleTemplateMaterial] = [
        .init(id: "text-template-025", title: "LIVE STREAMING", treatment: .init(id: "text-template-025", title: "LIVE STREAMING", surface: .shadow, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.84), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-026", title: "DETAILS", treatment: .init(id: "text-template-026", title: "DETAILS", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.91), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-027", title: "ICONIC", treatment: .init(id: "text-template-027", title: "ICONIC", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.35), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-028", title: "STAY TUNED", treatment: .init(id: "text-template-028", title: "STAY TUNED", surface: .clear, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.42), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-029", title: "SIMPLE", treatment: .init(id: "text-template-029", title: "SIMPLE", surface: .shadow, ink: 0xffffff, accent: 0xff806c, intensity: 0.49), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-030", title: "THE END с красной линией", treatment: .init(id: "text-template-030", title: "THE END с красной линией", surface: .outline, ink: 0xffffff, accent: 0xef515c, intensity: 0.56), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-031", title: "фраза о стиле жизни", treatment: .init(id: "text-template-031", title: "фраза о стиле жизни", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.63), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-032", title: "HELP ME", treatment: .init(id: "text-template-032", title: "HELP ME", surface: .clear, ink: 0xffffff, accent: 0xf387b2, intensity: 0.7), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-033", title: "CREATIVE", treatment: .init(id: "text-template-033", title: "CREATIVE", surface: .shadow, ink: 0xffffff, accent: 0xaef074, intensity: 0.77), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-034", title: "Until The Sunset", treatment: .init(id: "text-template-034", title: "Until The Sunset", surface: .outline, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.84), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-035", title: "CLOUD в толстой белой обводке", treatment: .init(id: "text-template-035", title: "CLOUD в толстой белой обводке", surface: .outline, ink: 0xffffff, accent: 0xefeff7, intensity: 0.91), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-036", title: "печатное I love you", treatment: .init(id: "text-template-036", title: "печатное I love you", surface: .clear, ink: 0xffffff, accent: 0xffd06a, intensity: 0.35), face: .caveat, secondary: false, entrance: "letters"),
        .init(id: "text-template-037", title: "HISTORY", treatment: .init(id: "text-template-037", title: "HISTORY", surface: .shadow, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.42), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-038", title: "STAY STRONG", treatment: .init(id: "text-template-038", title: "STAY STRONG", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.49), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-039", title: "подпись для ежедневного влога", treatment: .init(id: "text-template-039", title: "подпись для ежедневного влога", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.56), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-040", title: "короткая записка с датой", treatment: .init(id: "text-template-040", title: "короткая записка с датой", surface: .paper, ink: 0x1b1824, accent: 0xa08cfe, intensity: 0.63), face: .russoone, secondary: true, entrance: nil),
        .init(id: "text-template-041", title: "Love you", treatment: .init(id: "text-template-041", title: "Love you", surface: .shadow, ink: 0xffffff, accent: 0xff806c, intensity: 0.7), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-042", title: "LIKE & SUBSCRIBE", treatment: .init(id: "text-template-042", title: "LIKE & SUBSCRIBE", surface: .outline, ink: 0xffffff, accent: 0xffd06a, intensity: 0.77), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-043", title: "ART с засечками", treatment: .init(id: "text-template-043", title: "ART с засечками", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.84), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-044", title: "многослойная карточка вопроса", treatment: .init(id: "text-template-044", title: "многослойная карточка вопроса", surface: .clear, ink: 0xffffff, accent: 0xf387b2, intensity: 0.91), face: .oswald, secondary: true, entrance: nil),
        .init(id: "text-template-045", title: "BREAKING NEWS", treatment: .init(id: "text-template-045", title: "BREAKING NEWS", surface: .shadow, ink: 0xffffff, accent: 0xaef074, intensity: 0.35), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-046", title: "OBSESSED", treatment: .init(id: "text-template-046", title: "OBSESSED", surface: .outline, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.42), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-047", title: "жёлтый VIRAL", treatment: .init(id: "text-template-047", title: "жёлтый VIRAL", surface: .strip, ink: 0xffffff, accent: 0xffd45c, intensity: 0.49), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-048", title: "световой след с текстом", treatment: .init(id: "text-template-048", title: "световой след с текстом", surface: .clear, ink: 0xffffff, accent: 0xffd06a, intensity: 0.56), face: .unbounded, secondary: false, entrance: nil),
    ]

    private static let templates3: [TitleTemplateMaterial] = [
        .init(id: "text-template-049", title: "печатная фраза об ожидании лучшего", treatment: .init(id: "text-template-049", title: "печатная фраза об ожидании лучшего", surface: .shadow, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.63), face: .inter, secondary: false, entrance: "letters"),
        .init(id: "text-template-050", title: "Have A Creative Week", treatment: .init(id: "text-template-050", title: "Have A Creative Week", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.7), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-051", title: "заголовок о личной истории", treatment: .init(id: "text-template-051", title: "заголовок о личной истории", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.77), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-052", title: "SIMPLE MOMENTS", treatment: .init(id: "text-template-052", title: "SIMPLE MOMENTS", surface: .clear, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.84), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-053", title: "неоновое 100%", treatment: .init(id: "text-template-053", title: "неоновое 100%", surface: .glow, ink: 0xffffff, accent: 0xb28cff, intensity: 0.91), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-054", title: "TRAVEL с цветным дымом", treatment: .init(id: "text-template-054", title: "TRAVEL с цветным дымом", surface: .glow, ink: 0xffffff, accent: 0xffd06a, intensity: 0.35), face: .oswald, secondary: false, entrance: "smoke"),
        .init(id: "text-template-055", title: "SUBSCRIBE AND LIKE", treatment: .init(id: "text-template-055", title: "SUBSCRIBE AND LIKE", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.42), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-056", title: "двухстрочная цитата на бумажных полосах", treatment: .init(id: "text-template-056", title: "двухстрочная цитата на бумажных полосах", surface: .strip, ink: 0xffffff, accent: 0xf387b2, intensity: 0.49), face: .caveat, secondary: true, entrance: nil),
        .init(id: "text-template-057", title: "MONTAGE с засечками", treatment: .init(id: "text-template-057", title: "MONTAGE с засечками", surface: .shadow, ink: 0xffffff, accent: 0xaef074, intensity: 0.56), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-058", title: "рукописный MONTAGE", treatment: .init(id: "text-template-058", title: "рукописный MONTAGE", surface: .outline, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.63), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-059", title: "ZEST", treatment: .init(id: "text-template-059", title: "ZEST", surface: .strip, ink: 0xffffff, accent: 0xff806c, intensity: 0.7), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-060", title: "minimal mode", treatment: .init(id: "text-template-060", title: "minimal mode", surface: .clear, ink: 0xffffff, accent: 0xffd06a, intensity: 0.77), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-061", title: "Elegance", treatment: .init(id: "text-template-061", title: "Elegance", surface: .shadow, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.84), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-062", title: "CINEMA на рваной жёлтой плашке", treatment: .init(id: "text-template-062", title: "CINEMA на рваной жёлтой плашке", surface: .brush, ink: 0xffffff, accent: 0xffd45c, intensity: 0.91), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-063", title: "Journey", treatment: .init(id: "text-template-063", title: "Journey", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.35), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-064", title: "тонкая фраза в столбик", treatment: .init(id: "text-template-064", title: "тонкая фраза в столбик", surface: .clear, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.42), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-065", title: "DONE", treatment: .init(id: "text-template-065", title: "DONE", surface: .shadow, ink: 0xffffff, accent: 0xff806c, intensity: 0.49), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-066", title: "YES красной кистью", treatment: .init(id: "text-template-066", title: "YES красной кистью", surface: .outline, ink: 0xffffff, accent: 0xef515c, intensity: 0.56), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-067", title: "SILVER", treatment: .init(id: "text-template-067", title: "SILVER", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.63), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-068", title: "карточка с цитатой о ежедневной работе", treatment: .init(id: "text-template-068", title: "карточка с цитатой о ежедневной работе", surface: .clear, ink: 0xffffff, accent: 0xf387b2, intensity: 0.7), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-069", title: "короткая рваная наклейка", treatment: .init(id: "text-template-069", title: "короткая рваная наклейка", surface: .brush, ink: 0xffffff, accent: 0xaef074, intensity: 0.77), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-070", title: "KEEP GOING с крупным фоном", treatment: .init(id: "text-template-070", title: "KEEP GOING с крупным фоном", surface: .outline, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.84), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-071", title: "короткий заголовок в синей полосе", treatment: .init(id: "text-template-071", title: "короткий заголовок в синей полосе", surface: .strip, ink: 0xffffff, accent: 0x65beff, intensity: 0.91), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-072", title: "готический заголовок с дымом", treatment: .init(id: "text-template-072", title: "готический заголовок с дымом", surface: .glow, ink: 0xffffff, accent: 0xffd06a, intensity: 0.35), face: .playfairdisplay, secondary: false, entrance: "smoke"),
    ]

    private static let templates4: [TitleTemplateMaterial] = [
        .init(id: "text-template-073", title: "белая многослойная цитата", treatment: .init(id: "text-template-073", title: "белая многослойная цитата", surface: .shadow, ink: 0xffffff, accent: 0xefeff7, intensity: 0.42), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-074", title: "EVERYTHING WORKS OUT", treatment: .init(id: "text-template-074", title: "EVERYTHING WORKS OUT", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.49), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-075", title: "цитата о жизни мечты", treatment: .init(id: "text-template-075", title: "цитата о жизни мечты", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.56), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-076", title: "COMING SOON", treatment: .init(id: "text-template-076", title: "COMING SOON", surface: .clear, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.63), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-077", title: "CHILL VIBES", treatment: .init(id: "text-template-077", title: "CHILL VIBES", surface: .shadow, ink: 0xffffff, accent: 0xff806c, intensity: 0.7), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-078", title: "MATTE", treatment: .init(id: "text-template-078", title: "MATTE", surface: .outline, ink: 0xffffff, accent: 0xffd06a, intensity: 0.77), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-079", title: "Last Chapter", treatment: .init(id: "text-template-079", title: "Last Chapter", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.84), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-080", title: "контурный FINAL", treatment: .init(id: "text-template-080", title: "контурный FINAL", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.91), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-081", title: "Kyoto", treatment: .init(id: "text-template-081", title: "Kyoto", surface: .shadow, ink: 0xffffff, accent: 0xaef074, intensity: 0.35), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-082", title: "серый AURA", treatment: .init(id: "text-template-082", title: "серый AURA", surface: .outline, ink: 0xffffff, accent: 0x9199af, intensity: 0.42), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-083", title: "DRAMATIC с золотой лентой", treatment: .init(id: "text-template-083", title: "DRAMATIC с золотой лентой", surface: .metal, ink: 0xffffff, accent: 0xffd45c, intensity: 0.49), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-084", title: "VISUAL BASIC", treatment: .init(id: "text-template-084", title: "VISUAL BASIC", surface: .clear, ink: 0xffffff, accent: 0xffd06a, intensity: 0.56), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-085", title: "DARING", treatment: .init(id: "text-template-085", title: "DARING", surface: .shadow, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.63), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-086", title: "реплика с персонажем", treatment: .init(id: "text-template-086", title: "реплика с персонажем", surface: .badge, ink: 0x1b1824, accent: 0xf387b2, intensity: 0.7), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-087", title: "экран титров с ролями и именами", treatment: .init(id: "text-template-087", title: "экран титров с ролями и именами", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.77), face: .bitter, secondary: true, entrance: nil),
        .init(id: "text-template-088", title: "GOT IT с персонажем", treatment: .init(id: "text-template-088", title: "GOT IT с персонажем", surface: .clear, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.84), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-089", title: "фраза в столбик", treatment: .init(id: "text-template-089", title: "фраза в столбик", surface: .shadow, ink: 0xffffff, accent: 0xff806c, intensity: 0.91), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-090", title: "GLOWMIST", treatment: .init(id: "text-template-090", title: "GLOWMIST", surface: .outline, ink: 0xffffff, accent: 0xffd06a, intensity: 0.35), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-091", title: "таймер 09:00", treatment: .init(id: "text-template-091", title: "таймер 09:00", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.42), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-092", title: "Full Bloom", treatment: .init(id: "text-template-092", title: "Full Bloom", surface: .clear, ink: 0xffffff, accent: 0xf387b2, intensity: 0.49), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-093", title: "Attention! на листке", treatment: .init(id: "text-template-093", title: "Attention! на листке", surface: .paper, ink: 0x1b1824, accent: 0xaef074, intensity: 0.56), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-094", title: "SLOW DAYS", treatment: .init(id: "text-template-094", title: "SLOW DAYS", surface: .outline, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.63), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-095", title: "SNOW DAYS", treatment: .init(id: "text-template-095", title: "SNOW DAYS", surface: .strip, ink: 0xffffff, accent: 0xff806c, intensity: 0.7), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-096", title: "комиксный NO!", treatment: .init(id: "text-template-096", title: "комиксный NO!", surface: .badge, ink: 0x1b1824, accent: 0xffd06a, intensity: 0.77), face: .caveat, secondary: false, entrance: nil),
    ]

    private static let templates5: [TitleTemplateMaterial] = [
        .init(id: "text-template-097", title: "Morning With Me", treatment: .init(id: "text-template-097", title: "Morning With Me", surface: .shadow, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.84), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-098", title: "AMAZING", treatment: .init(id: "text-template-098", title: "AMAZING", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.91), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-099", title: "разлетающиеся цифры и слова", treatment: .init(id: "text-template-099", title: "разлетающиеся цифры и слова", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.35), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-100", title: "синяя стихотворная карточка", treatment: .init(id: "text-template-100", title: "синяя стихотворная карточка", surface: .clear, ink: 0xffffff, accent: 0x65beff, intensity: 0.42), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-101", title: "SHOW", treatment: .init(id: "text-template-101", title: "SHOW", surface: .shadow, ink: 0xffffff, accent: 0xff806c, intensity: 0.49), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-102", title: "Best! с искрами", treatment: .init(id: "text-template-102", title: "Best! с искрами", surface: .glow, ink: 0xffffff, accent: 0xffd06a, intensity: 0.56), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-103", title: "RIGHT HERE", treatment: .init(id: "text-template-103", title: "RIGHT HERE", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.63), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-104", title: "Nostalgia", treatment: .init(id: "text-template-104", title: "Nostalgia", surface: .clear, ink: 0xffffff, accent: 0xf387b2, intensity: 0.7), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-105", title: "DESIGN", treatment: .init(id: "text-template-105", title: "DESIGN", surface: .shadow, ink: 0xffffff, accent: 0xaef074, intensity: 0.77), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-106", title: "THANKS FOR WATCHING", treatment: .init(id: "text-template-106", title: "THANKS FOR WATCHING", surface: .outline, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.84), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-107", title: "Simple Title", treatment: .init(id: "text-template-107", title: "Simple Title", surface: .strip, ink: 0xffffff, accent: 0xff806c, intensity: 0.91), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-108", title: "трёхстрочный заголовок в рамках", treatment: .init(id: "text-template-108", title: "трёхстрочный заголовок в рамках", surface: .strip, ink: 0xffffff, accent: 0xffd06a, intensity: 0.35), face: .unbounded, secondary: true, entrance: nil),
        .init(id: "text-template-109", title: "YES на мазке", treatment: .init(id: "text-template-109", title: "YES на мазке", surface: .brush, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.42), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-110", title: "BIG TITLE", treatment: .init(id: "text-template-110", title: "BIG TITLE", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.49), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-111", title: "вертикальный призыв к действию на красных плашках", treatment: .init(id: "text-template-111", title: "вертикальный призыв к действию на красных плашках", surface: .strip, ink: 0xffffff, accent: 0xef515c, intensity: 0.56), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-112", title: "CREEPY", treatment: .init(id: "text-template-112", title: "CREEPY", surface: .clear, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.63), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-113", title: "CHOICES", treatment: .init(id: "text-template-113", title: "CHOICES", surface: .shadow, ink: 0xffffff, accent: 0xff806c, intensity: 0.7), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-114", title: "зелёная кнопка Sign Up", treatment: .init(id: "text-template-114", title: "зелёная кнопка Sign Up", surface: .badge, ink: 0x1b1824, accent: 0x99ec6e, intensity: 0.77), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-115", title: "титр с угловой рамкой", treatment: .init(id: "text-template-115", title: "титр с угловой рамкой", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.84), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-116", title: "карточка вопроса", treatment: .init(id: "text-template-116", title: "карточка вопроса", surface: .clear, ink: 0xffffff, accent: 0xf387b2, intensity: 0.91), face: .caveat, secondary: true, entrance: nil),
        .init(id: "text-template-117", title: "Pure", treatment: .init(id: "text-template-117", title: "Pure", surface: .shadow, ink: 0xffffff, accent: 0xaef074, intensity: 0.35), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-118", title: "синий LUCK", treatment: .init(id: "text-template-118", title: "синий LUCK", surface: .outline, ink: 0xffffff, accent: 0x65beff, intensity: 0.42), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-119", title: "ледяной DREMY", treatment: .init(id: "text-template-119", title: "ледяной DREMY", surface: .metal, ink: 0xffffff, accent: 0x65beff, intensity: 0.49), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-120", title: "световая вспышка с заголовком", treatment: .init(id: "text-template-120", title: "световая вспышка с заголовком", surface: .glow, ink: 0xffffff, accent: 0xffd06a, intensity: 0.56), face: .russoone, secondary: false, entrance: "flame-flash"),
    ]

    private static let templates6: [TitleTemplateMaterial] = [
        .init(id: "text-template-121", title: "записка с цветным уголком", treatment: .init(id: "text-template-121", title: "записка с цветным уголком", surface: .paper, ink: 0x1b1824, accent: 0x69dbfd, intensity: 0.63), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-122", title: "WARNING", treatment: .init(id: "text-template-122", title: "WARNING", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.7), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-123", title: "красный CREATIVE", treatment: .init(id: "text-template-123", title: "красный CREATIVE", surface: .strip, ink: 0xffffff, accent: 0xef515c, intensity: 0.77), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-124", title: "VISUAL", treatment: .init(id: "text-template-124", title: "VISUAL", surface: .clear, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.84), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-125", title: "закруглённая карточка заголовка с иконкой реплики", treatment: .init(id: "text-template-125", title: "закруглённая карточка заголовка с иконкой реплики", surface: .badge, ink: 0x1b1824, accent: 0xff806c, intensity: 0.91), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-126", title: "Moments", treatment: .init(id: "text-template-126", title: "Moments", surface: .outline, ink: 0xffffff, accent: 0xffd06a, intensity: 0.35), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-127", title: "EH?!!", treatment: .init(id: "text-template-127", title: "EH?!!", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.42), face: .bitter, secondary: false, entrance: nil),
        .init(id: "text-template-128", title: "Top 5 Music Playlist", treatment: .init(id: "text-template-128", title: "Top 5 Music Playlist", surface: .clear, ink: 0xffffff, accent: 0xf387b2, intensity: 0.49), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-129", title: "CAPTURE THE MOMENTS", treatment: .init(id: "text-template-129", title: "CAPTURE THE MOMENTS", surface: .shadow, ink: 0xffffff, accent: 0xaef074, intensity: 0.56), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-130", title: "SLOW RAINY DAY", treatment: .init(id: "text-template-130", title: "SLOW RAINY DAY", surface: .outline, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.63), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-131", title: "DREAM", treatment: .init(id: "text-template-131", title: "DREAM", surface: .strip, ink: 0xffffff, accent: 0xff806c, intensity: 0.7), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-132", title: "белый контурный ART", treatment: .init(id: "text-template-132", title: "белый контурный ART", surface: .outline, ink: 0xffffff, accent: 0xefeff7, intensity: 0.77), face: .playfairdisplay, secondary: false, entrance: nil),
        .init(id: "text-template-133", title: "METAL", treatment: .init(id: "text-template-133", title: "METAL", surface: .shadow, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.84), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-134", title: "LIVE VEIL", treatment: .init(id: "text-template-134", title: "LIVE VEIL", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.91), face: .oswald, secondary: false, entrance: nil),
        .init(id: "text-template-135", title: "NEXT", treatment: .init(id: "text-template-135", title: "NEXT", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.35), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-136", title: "MINI VLOG с подстрочником", treatment: .init(id: "text-template-136", title: "MINI VLOG с подстрочником", surface: .clear, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.42), face: .caveat, secondary: true, entrance: nil),
        .init(id: "text-template-137", title: "курсорный mini vlog", treatment: .init(id: "text-template-137", title: "курсорный mini vlog", surface: .shadow, ink: 0xffffff, accent: 0xff806c, intensity: 0.49), face: .bitter, secondary: false, entrance: "typewriter"),
        .init(id: "text-template-138", title: "реплика в узкой колонке", treatment: .init(id: "text-template-138", title: "реплика в узкой колонке", surface: .badge, ink: 0x1b1824, accent: 0xffd06a, intensity: 0.56), face: .unbounded, secondary: false, entrance: nil),
        .init(id: "text-template-139", title: "ROCK", treatment: .init(id: "text-template-139", title: "ROCK", surface: .strip, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.63), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-140", title: "уведомление с красной рамкой", treatment: .init(id: "text-template-140", title: "уведомление с красной рамкой", surface: .strip, ink: 0xffffff, accent: 0xef515c, intensity: 0.7), face: .russoone, secondary: false, entrance: nil),
        .init(id: "text-template-141", title: "Really?", treatment: .init(id: "text-template-141", title: "Really?", surface: .shadow, ink: 0xffffff, accent: 0xaef074, intensity: 0.77), face: .montserrat, secondary: false, entrance: nil),
        .init(id: "text-template-142", title: "вопрос на белых строках", treatment: .init(id: "text-template-142", title: "вопрос на белых строках", surface: .outline, ink: 0xffffff, accent: 0xefeff7, intensity: 0.84), face: .playfairdisplay, secondary: true, entrance: nil),
        .init(id: "text-template-143", title: "SCENE", treatment: .init(id: "text-template-143", title: "SCENE", surface: .strip, ink: 0xffffff, accent: 0xff806c, intensity: 0.91), face: .rubik, secondary: false, entrance: nil),
        .init(id: "text-template-144", title: "MINIMALIST", treatment: .init(id: "text-template-144", title: "MINIMALIST", surface: .clear, ink: 0xffffff, accent: 0xffd06a, intensity: 0.35), face: .oswald, secondary: false, entrance: nil),
    ]

    private static let templates7: [TitleTemplateMaterial] = [
        .init(id: "text-template-145", title: "BE YOURSELF на рваной бумаге", treatment: .init(id: "text-template-145", title: "BE YOURSELF на рваной бумаге", surface: .brush, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.42), face: .alumnisans, secondary: false, entrance: nil),
        .init(id: "text-template-146", title: "STARBOY со звездой", treatment: .init(id: "text-template-146", title: "STARBOY со звездой", surface: .outline, ink: 0xffffff, accent: 0xf387b2, intensity: 0.49), face: .caveat, secondary: false, entrance: nil),
        .init(id: "text-template-147", title: "мерцающий финальный титр", treatment: .init(id: "text-template-147", title: "мерцающий финальный титр", surface: .strip, ink: 0xffffff, accent: 0xaef074, intensity: 0.56), face: .bitter, secondary: false, entrance: "dream"),
        .init(id: "text-template-148", title: "дымовой титр", treatment: .init(id: "text-template-148", title: "дымовой титр", surface: .glow, ink: 0xffffff, accent: 0xa08cfe, intensity: 0.63), face: .unbounded, secondary: false, entrance: "smoke"),
        .init(id: "text-template-149", title: "золотой AURA", treatment: .init(id: "text-template-149", title: "золотой AURA", surface: .metal, ink: 0xffffff, accent: 0xffd45c, intensity: 0.7), face: .inter, secondary: false, entrance: nil),
        .init(id: "text-template-150", title: "узкая плашка второго текста", treatment: .init(id: "text-template-150", title: "узкая плашка второго текста", surface: .strip, ink: 0xffffff, accent: 0xffd06a, intensity: 0.77), face: .russoone, secondary: true, entrance: nil),
        .init(id: "text-template-151", title: "вертикальная световая вспышка", treatment: .init(id: "text-template-151", title: "вертикальная световая вспышка", surface: .glow, ink: 0xffffff, accent: 0x69dbfd, intensity: 0.84), face: .montserrat, secondary: false, entrance: "flame-flash"),
        .init(id: "text-template-152", title: "красный MONSTER!", treatment: .init(id: "text-template-152", title: "красный MONSTER!", surface: .clear, ink: 0xffffff, accent: 0xef515c, intensity: 0.91), face: .playfairdisplay, secondary: false, entrance: nil),
    ]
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
    static let defaultIntensity = 0.65
    // Bump when rendering or the default preset changes; regenerate the bundled previews.
    var version: Int { 1 }
    var previewName: String { "\(id)-v\(version)" }

    func previewURL(extension fileExtension: String) -> URL? {
        Bundle.main.url(forResource: previewName, withExtension: fileExtension, subdirectory: "EffectPreviews")
    }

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
    var intensity: Double = VideoEffect.defaultIntensity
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
    var intensity: Double = VideoEffect.defaultIntensity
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
