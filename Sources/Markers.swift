import AppKit

enum StarColor: Hashable, CaseIterable, RawRepresentable {
    case gold, orange, rose, green, blue, violet
    case custom(UInt32)

    static let allCases: [Self] = [.gold, .orange, .rose, .green, .blue, .violet]

    init?(rawValue: String) {
        if let named = Self.allCases.first(where: { $0.rawValue == rawValue }) { self = named; return }
        guard rawValue.count == 7, rawValue.first == "#",
              rawValue.dropFirst().allSatisfy(\.isHexDigit),
              let rgb = UInt32(rawValue.dropFirst(), radix: 16) else { return nil }
        self = .custom(rgb)
    }

    init?(color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((255 * min(1, max(0, value))).rounded()) }
        self = .custom(byte(rgb.redComponent) << 16 | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent))
    }

    var rawValue: String {
        switch self {
        case .gold: return "gold"
        case .orange: return "orange"
        case .rose: return "rose"
        case .green: return "green"
        case .blue: return "blue"
        case .violet: return "violet"
        case .custom(let rgb): return String(format: "#%06X", rgb)
        }
    }
    var name: String { rawValue.hasPrefix("#") ? rawValue : rawValue.capitalized }

    var tint: NSColor {
        switch self {
        case .gold: return .systemYellow
        case .orange: return .systemOrange
        case .rose: return .systemPink
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .violet: return .systemPurple
        case .custom(let rgb):
            return NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
}

enum MarkerSize: Int, CaseIterable {
    case compact = 10, regular = 12, medium = 16, large = 20
    var points: CGFloat { CGFloat(rawValue) }
    var name: String { "\(rawValue) pt" }
}

enum MarkerShape: String, CaseIterable {
    case star, heart, moon, diamond, circle, bookmark
    var name: String { self == .moon ? "Crescent moon" : rawValue.capitalized }
    var symbol: String { rawValue + ".fill" }

    // These unit paths face up in screen coordinates. The same transformed
    // path supplies the paint, transparent input mask and fresh click check.
    private static let unitPaths = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.makeUnitPath()) })

    func path(in rect: CGRect, flipped: Bool) -> CGPath {
        let side = min(rect.width, rect.height)
        var transform = CGAffineTransform(a: side, b: 0, c: 0, d: flipped ? side : -side,
                                          tx: rect.midX - side / 2, ty: rect.midY + (flipped ? -side : side) / 2)
        return Self.unitPaths[self]!.copy(using: &transform)!
    }

    private func makeUnitPath() -> CGPath {
        let path = CGMutablePath()
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func polygon(_ points: [CGPoint]) {
            path.addLines(between: points)
            path.closeSubpath()
        }
        switch self {
        case .star:
            polygon((0..<10).map { i in
                let angle = -Double.pi / 2 + Double(i) * Double.pi / 5
                let r: CGFloat = i.isMultiple(of: 2) ? 0.49 : 0.225
                return p(0.5 + r * cos(angle), 0.5 + r * sin(angle))
            })
        case .heart:
            path.move(to: p(0.50, 0.94))
            path.addCurve(to: p(0.04, 0.34), control1: p(0.39, 0.81), control2: p(0.04, 0.59))
            path.addCurve(to: p(0.50, 0.23), control1: p(0.04, 0.02), control2: p(0.36, 0.00))
            path.addCurve(to: p(0.96, 0.34), control1: p(0.64, 0.00), control2: p(0.96, 0.02))
            path.addCurve(to: p(0.50, 0.94), control1: p(0.96, 0.59), control2: p(0.61, 0.81))
            path.closeSubpath()
        case .moon:
            path.move(to: p(0.66, 0.035))
            path.addCurve(to: p(0.04, 0.51), control1: p(0.32, -0.025), control2: p(0.04, 0.21))
            path.addCurve(to: p(0.52, 0.97), control1: p(0.04, 0.77), control2: p(0.24, 0.97))
            path.addCurve(to: p(0.96, 0.66), control1: p(0.72, 0.97), control2: p(0.90, 0.84))
            path.addCurve(to: p(0.42, 0.39), control1: p(0.71, 0.76), control2: p(0.42, 0.66))
            path.addCurve(to: p(0.66, 0.035), control1: p(0.42, 0.23), control2: p(0.51, 0.10))
            path.closeSubpath()
        case .diamond:
            polygon([p(0.5, 0.02), p(0.98, 0.5), p(0.5, 0.98), p(0.02, 0.5)])
        case .circle:
            path.addEllipse(in: CGRect(x: 0.04, y: 0.04, width: 0.92, height: 0.92))
        case .bookmark:
            polygon([p(0.15, 0.04), p(0.85, 0.04), p(0.85, 0.96), p(0.5, 0.70), p(0.15, 0.96)])
        }
        return path
    }

    // Probe well inside each filled region and cutout; edge antialiasing is
    // display-dependent. The two gutter samples apply to every shape.
    var probes: (inside: [CGPoint], outside: [CGPoint]) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        let corners = [p(0.04,0.04),p(0.96,0.04),p(0.04,0.96),p(0.96,0.96),p(-0.30,0.50),p(1.30,0.50)]
        switch self {
        case .star: return ([p(0.50,0.50),p(0.50,0.24),p(0.76,0.42),p(0.66,0.71),p(0.34,0.71),p(0.24,0.42)],
                            corners + [p(0.24,0.16),p(0.76,0.16),p(0.10,0.67),p(0.90,0.67),p(0.50,0.92)])
        case .heart: return ([p(0.50,0.50),p(0.28,0.32),p(0.72,0.32),p(0.50,0.73)], corners + [p(0.50,0.035)])
        case .moon: return ([p(0.24,0.50),p(0.28,0.30),p(0.34,0.74),p(0.60,0.82)],
                            corners + [p(0.64,0.38),p(0.80,0.53)])
        case .diamond: return ([p(0.50,0.50),p(0.50,0.25),p(0.71,0.50),p(0.50,0.72)], corners)
        case .circle: return ([p(0.50,0.50),p(0.23,0.50),p(0.70,0.34),p(0.50,0.78)], corners)
        case .bookmark: return ([p(0.50,0.40),p(0.27,0.22),p(0.73,0.64)], corners + [p(0.50,0.94)])
        }
    }
}

struct MarkerStyle: Equatable {
    var shape: MarkerShape = .star
    var size: MarkerSize = .regular
    var color: StarColor = .gold
}

struct MarkerOverrides: Equatable {
    var shape: MarkerShape?
    var size: MarkerSize?
    var color: StarColor?

    init(shape: MarkerShape? = nil, size: MarkerSize? = nil, color: StarColor? = nil) {
        self.shape = shape
        self.size = size
        self.color = color
    }
    init(saved: [String: String]) {
        shape = saved["shape"].flatMap(MarkerShape.init(rawValue:))
        size = saved["size"].flatMap(Int.init).flatMap(MarkerSize.init(rawValue:))
        color = saved["color"].flatMap(StarColor.init(rawValue:))
    }
    var saved: [String: String] {
        var data: [String: String] = [:]
        data["shape"] = shape?.rawValue
        data["size"] = size.map { String($0.rawValue) }
        data["color"] = color?.rawValue
        return data
    }
    func resolved(using base: MarkerStyle) -> MarkerStyle {
        MarkerStyle(shape: shape ?? base.shape, size: size ?? base.size, color: color ?? base.color)
    }
}

struct MarkerPreferences: Equatable {
    var standard = MarkerStyle()
    var markers: [String: MarkerOverrides] = [:]
    func style(for key: String) -> MarkerStyle { markers[key]?.resolved(using: standard) ?? standard }
}

final class StarStore {
    private let defaults: UserDefaults
    private let key: String
    private(set) var preferences = MarkerPreferences()
    private(set) var hasSavedData: Bool
    var changed: (() -> Void)?
    var marks: [String: StarColor] { preferences.markers.mapValues { $0.color ?? preferences.standard.color } }

    init(defaults: UserDefaults = .standard, storageKey: String = "projectChatStars.v1") {
        self.defaults = defaults
        key = storageKey.hasSuffix(".v1") ? String(storageKey.dropLast(3)) + ".v2" : storageKey + ".v2"
        let current = defaults.dictionary(forKey: key)
        let legacy = defaults.dictionary(forKey: storageKey)
        hasSavedData = current != nil || legacy != nil
        if let current {
            preferences.standard = MarkerOverrides(saved: current["default"] as? [String: String] ?? [:]).resolved(using: MarkerStyle())
            let entries = current["markers"] as? [String: Any] ?? [:]
            preferences.markers = entries.compactMapValues { ($0 as? [String: String]).map(MarkerOverrides.init(saved:)) }
        } else if let legacy {
            preferences.markers = legacy.compactMapValues { value in
                (value as? String).flatMap(StarColor.init(rawValue:)).map { MarkerOverrides(color: $0) }
            }
        }
    }

    func setDefault(_ style: MarkerStyle) {
        guard preferences.standard != style else { return }
        preferences.standard = style
        save()
    }
    func setMarker(_ entry: MarkerOverrides?, for chat: String) {
        guard preferences.markers[chat] != entry else { return }
        preferences.markers[chat] = entry
        save()
    }
    func set(_ color: StarColor?, for chat: String) {
        guard let color else { setMarker(nil, for: chat); return }
        var entry = preferences.markers[chat] ?? MarkerOverrides()
        entry.color = color
        setMarker(entry, for: chat)
    }
    func useDefaultColor(for chat: String) {
        var entry = preferences.markers[chat] ?? MarkerOverrides()
        entry.color = nil
        setMarker(entry, for: chat)
    }
    private func save() {
        let style = preferences.standard
        defaults.set(["default": MarkerOverrides(shape: style.shape, size: style.size, color: style.color).saved,
                      "markers": preferences.markers.mapValues(\.saved)] as [String: Any], forKey: key)
        hasSavedData = true
        changed?()
    }
}
