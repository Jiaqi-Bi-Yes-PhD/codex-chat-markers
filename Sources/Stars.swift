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

// Estimate only the part of a steady gesture that is still in flight.
// The estimate affects presentation, never the stored position or hit test.
struct TrackpadTiming {
    private var previousTime: Double?
    private var previousDelta: CGFloat = 0

    mutating func lead(delta: CGFloat, timestamp: Double, now: Double, refreshRate: Int) -> CGFloat {
        defer {
            previousTime = timestamp
            previousDelta = delta
        }
        guard let previousTime, previousDelta * delta > 0 else { return 0 }
        let elapsed = timestamp - previousTime
        let age = now - timestamp
        guard (0.002...0.035).contains(elapsed), (0...0.035).contains(age) else { return 0 }
        let frame = 1.0 / Double(max(60, refreshRate))
        let horizon = min(frame * 0.5, age + frame * 0.25)
        let travel = min(abs(previousDelta), abs(delta)) * min(1, horizon / elapsed)
        return min(5, travel) * (delta > 0 ? 1 : -1)
    }
}

// Trackpad deltas are in screen points. Keep fractions across events and
// round only when placing the panel. Older AX reads can arrive mid-gesture.
struct MarkerMotion {
    enum Sample: Equatable {
        case measured(CGRect)
        case unavailable
        case hidden
    }

    private(set) var frame: CGRect
    private(set) var visible = true
    private var lastInput = -Double.infinity
    private var lastMeasuredY: CGFloat?
    private var missingSince: Double?
    private var unchangedSince = 0.0
    private var blockedDirection: CGFloat = 0

    init(frame: CGRect) { self.frame = frame }

    func presentationFrame(lead: CGFloat, in viewport: CGRect) -> CGRect {
        guard blockedDirection == 0, viewport.contains(frame) else { return frame }
        let advanced = frame.offsetBy(dx: 0, dy: lead)
        return viewport.contains(advanced) ? advanced : frame
    }

    mutating func advance(by points: CGFloat, now: Double) {
        guard points != 0 else { return }
        lastInput = now
        if blockedDirection * points > 0 { return }
        if blockedDirection != 0 { unchangedSince = now }
        blockedDirection = 0
        frame.origin.y += points
    }

    mutating func receive(_ sample: Sample, sampledAt time: Double) {
        switch sample {
        case .hidden:
            visible = false
            missingSince = nil
        case .unavailable:
            // AX can lose a control briefly while the renderer remounts it.
            // Continue following precise input only through a short gap.
            let since = missingSince ?? time
            missingSince = since
            if time - since >= 0.10 || time - lastInput >= 0.09 { visible = false }
        case .measured(let measured):
            visible = true
            missingSince = nil
            reconcile(measured, sampledAt: time)
        }
    }

    private mutating func reconcile(_ measured: CGRect, sampledAt time: Double) {
        guard time >= lastInput else { return }
        if measured.minY != lastMeasuredY {
            lastMeasuredY = measured.minY
            unchangedSince = time
            blockedDirection = 0
        }
        if time - lastInput >= 0.035 {
            frame = measured
            blockedDirection = 0
        } else if time - unchangedSince >= 0.08 {
            // Momentum can continue against the top or bottom of the list.
            if abs(frame.minY - measured.minY) > 1 { blockedDirection = frame.minY - measured.minY }
            frame = measured
        }
    }
}

struct SidebarScrollMotion {
    private var wheelStartedInSidebar: Bool?
    private var scrollbarPressed = false
    private(set) var draggingScrollbar = false

    mutating func reconcileDrag(leftButtonDown: Bool) {
        // A mouse-up outside the host can miss both event monitors.
        if !leftButtonDown {
            scrollbarPressed = false
            draggingScrollbar = false
        }
    }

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
