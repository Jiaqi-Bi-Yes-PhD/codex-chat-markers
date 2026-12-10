import AppKit
import CryptoKit

enum ChatIdentity {
    // Electron can expose either a path or a hash-router link to Accessibility.
    static func key(for url: URL) -> String? {
        guard let outer = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let route: URLComponents
        if let fragment = outer.fragment, fragment.hasPrefix("/"),
           let inner = URLComponents(string: fragment) {
            route = inner
        } else {
            route = outer
        }
        let parts = route.path.split(separator: "/").map(String.init)
        let kind: String
        let id: String
        switch parts.count {
        case 2 where ["local", "c", "ca"].contains(parts[0]):
            (kind, id) = (parts[0], parts[1])
        case 4 where parts[0] == "g" && parts[2] == "c":
            (kind, id) = ("c", parts[3])
        default: return nil
        }
        guard let uuid = UUID(uuidString: id) else { return nil }
        let host = route.queryItems?.first { $0.name == "hostId" }?.value ?? ""
        return hash(kind: kind, host: host, uuid: uuid)
    }

    static func localKey(_ uuid: UUID) -> String { hash(kind: "local", host: "", uuid: uuid) }

    private static func hash(kind: String, host: String, uuid: UUID) -> String {
        let bytes = Data([kind, host, uuid.uuidString].joined(separator: "\u{0}").utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

enum SidebarGeometry {
    static let maximumIndent: CGFloat = 44

    static func hitPoints(in row: CGRect) -> [CGPoint] {
        let inset = min(3, row.width / 4)
        return [CGPoint(x: row.midX, y: row.midY),
                CGPoint(x: row.minX + inset, y: row.midY),
                CGPoint(x: row.maxX - inset, y: row.midY),
                CGPoint(x: row.midX, y: row.minY + min(1, row.height / 4))]
    }
    static func appKit(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }

    static func badge(for row: CGRect, in sidebar: CGRect, size requested: MarkerSize = .regular,
                      titleStart: CGFloat? = nil, clip: CGRect? = nil) -> CGRect? {
        let right = min(sidebar.maxX, titleStart ?? row.minX).rounded(.down)
        let left = max(sidebar.minX.rounded(.up), right - maximumIndent)
        let viewport = sidebar.intersection(clip ?? sidebar)
        let size = min(requested.points, (right - left).rounded(.down), row.height.rounded(.down))
        guard size >= 8 else { return nil }
        let frame = CGRect(x: ((left + right - size) / 2).rounded(), y: (row.midY - size / 2).rounded(),
                           width: size, height: size)
        guard sidebar.contains(frame),
              frame.minY >= viewport.minY && frame.maxY <= viewport.maxY else { return nil }
        return frame
    }

    static func hoverSlot(for visibleRow: CGRect, in sidebar: CGRect) -> CGRect {
        CGRect(x: sidebar.minX, y: visibleRow.minY, width: sidebar.width, height: visibleRow.height)
    }
}

struct SidebarScrollMotion {
    private var wheelStartedInSidebar: Bool?
    private var scrollbarPressed = false
    private(set) var draggingScrollbar = false

    mutating func wheel(dx: CGFloat, dy: CGFloat, point: CGPoint, viewport: CGRect,
                        phase: NSEvent.Phase, momentum: NSEvent.Phase) -> Bool {
        if momentum.isEmpty && (phase.isEmpty || phase.contains(.began) || wheelStartedInSidebar == nil) {
            wheelStartedInSidebar = viewport.contains(point)
        }
        let moved = (dx != 0 || dy != 0) && wheelStartedInSidebar == true
        if momentum.contains(.ended) || momentum.contains(.cancelled) || phase.contains(.cancelled) {
            wheelStartedInSidebar = nil
        }
        return moved
    }

    mutating func mouse(_ type: NSEvent.EventType, point: CGPoint, viewport: CGRect) -> Bool {
        switch type {
        case .leftMouseDown:
            scrollbarPressed = viewport.contains(point) && point.x >= viewport.maxX - 14
            draggingScrollbar = false
            return false
        case .leftMouseDragged:
            draggingScrollbar = scrollbarPressed
            return draggingScrollbar
        case .leftMouseUp:
            let moved = draggingScrollbar
            scrollbarPressed = false
            draggingScrollbar = false
            return moved
        default:
            return false
        }
    }
}

final class StarButton: NSButton {
    var picked: ((StarColor?) -> Void)?
    var useAppColor: (() -> Void)?
    var appColor: StarColor = .gold
    var inheritsColor = false
    var allowsRemoval = true
    var shape: MarkerShape = .star { didSet { if oldValue != shape { updateAppearance() } } }
    var mayOpen: (() -> Bool)?
    var menuStateChanged: ((Bool) -> Void)?
    var color: StarColor? { didSet { updateAppearance() } }
    var hidesUnusedOutline = false { didSet { needsDisplay = true } }
    var liveAppearance = false { didSet { needsDisplay = true } }
    var titleHovered = false { didSet { if oldValue != titleHovered { needsDisplay = true } } }
    private var hoverTracking: NSTrackingArea?
    private var hovering = false

    init(color: StarColor? = nil) {
        self.color = color
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        focusRingType = .default
        setButtonType(.momentaryChange)
        target = self
        action = #selector(choose)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("No archive initializer") }

    override var alignmentRectInsets: NSEdgeInsets {
        liveAppearance ? NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) : super.alignmentRectInsets
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
        if let window {
            hovering = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let view = super.hitTest(point) else { return nil }
        guard liveAppearance else { return view }
        return shape.path(in: bounds, flipped: isFlipped).contains(convert(point, from: superview)) ? view : nil
    }
    override func mouseDown(with event: NSEvent) {
        guard liveAppearance else { super.mouseDown(with: event); return }
        let point = convert(event.locationInWindow, from: nil)
        if isEnabled && shape.path(in: bounds, flipped: isFlipped).contains(point) { choose() }
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }
    override func draw(_ dirtyRect: NSRect) {
        let keyboardFocus = window?.isKeyWindow == true && window?.firstResponder === self
        let showOutline = !hidesUnusedOutline || hovering || titleHovered || keyboardFocus
        guard liveAppearance else {
            if color != nil || showOutline { super.draw(dirtyRect) }
            return
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let path = shape.path(in: bounds, flipped: isFlipped)
        context.saveGState()
        defer { context.restoreGState() }
        // WindowServer uses pixel alpha for input. One alpha step keeps even
        // the hollow center clickable, while the space around the shape is clear.
        context.setFillColor((color?.tint ?? NSColor(white: 0.5, alpha: 1.0 / 255)).cgColor)
        context.addPath(path)
        context.fillPath()
        if color == nil && showOutline {
            context.addPath(path)
            context.clip()
            context.setLineWidth(max(1.6, min(2.5, bounds.width * 0.16)))
            context.setLineJoin(.round)
            context.setStrokeColor(NSColor.systemGray.cgColor)
            context.addPath(path)
            context.strokePath()
        }
    }

    private func updateAppearance() {
        let label = color.map { "\($0.name) \(shape.name.lowercased()). Change or remove marker" } ?? "Choose a color for the \(shape.name.lowercased())"
        let symbol = color == nil ? shape.rawValue : shape.symbol
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        contentTintColor = color?.tint ?? .secondaryLabelColor
        setAccessibilityLabel(label)
        toolTip = label
        needsDisplay = true
    }

    func colorMenu() -> NSMenu {
        let menu = NSMenu(title: "Chat marker")
        menu.minimumWidth = 160
        if useAppColor != nil {
            let item = NSMenuItem(title: "Use app color (\(appColor.name))", action: #selector(chooseAppColor), keyEquivalent: "")
            item.target = self
            item.state = inheritsColor ? .on : .off
            menu.addItem(item)
            menu.addItem(.separator())
        }
        var options = StarColor.allCases
        if let color, !options.contains(color) { options.append(color) }
        for option in options {
            let item = NSMenuItem(title: option.name, action: #selector(selectColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            let style = NSImage.SymbolConfiguration(paletteColors: [option.tint])
            let icon = NSImage(systemSymbolName: shape.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(style)
            icon?.isTemplate = false
            item.image = icon
            item.state = option == color && !inheritsColor ? .on : .off
            menu.addItem(item)
        }
        if color != nil && allowsRemoval {
            menu.addItem(.separator())
            let remove = NSMenuItem(title: shape == .star ? "Remove Star" : "Remove Marker", action: #selector(selectColor(_:)), keyEquivalent: "")
            remove.target = self
            menu.addItem(remove)
        }
        return menu
    }

    @objc private func choose() {
        guard mayOpen?() ?? true else { return }
        menuStateChanged?(true)
        defer { menuStateChanged?(false) }
        colorMenu().popUp(positioning: nil, at: NSPoint(x: bounds.maxX + 3, y: bounds.maxY), in: self)
    }

    @objc private func selectColor(_ item: NSMenuItem) {
        let choice = (item.representedObject as? String).flatMap(StarColor.init(rawValue:))
        picked?(choice)
    }

    @objc private func chooseAppColor() { useAppColor?() }
}
