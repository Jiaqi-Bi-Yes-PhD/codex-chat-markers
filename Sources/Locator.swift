import AppKit

struct VisibilityStreak {
    private(set) var freshScans = 0
    private var firstVisible: Double?

    mutating func recordScan(foundTarget: Bool) {
        if foundTarget { freshScans += 1 } else { self = VisibilityStreak() }
    }

    mutating func isSustained(onScreen: Bool, now: Double) -> Bool {
        guard onScreen else { self = VisibilityStreak(); return false }
        guard freshScans > 0 else { return false }
        if firstVisible == nil { firstVisible = now }
        return freshScans >= 5 && secondsVisible(at: now) >= 5
    }

    func secondsVisible(at now: Double) -> Double { firstVisible.map { max(0, now - $0) } ?? 0 }
}

// Ask the already-running companion to show one real control. No preferences
// are changed. The reply describes that control's visibility in WindowServer.
enum StarLocator {
    static let request = Notification.Name("org.codexprojectstars.locate.request")
    private static let response = Notification.Name("org.codexprojectstars.locate.response")

    static func reply(to token: String, report: [String: Any]) {
        let center = DistributedNotificationCenter.default()
        center.postNotificationName(response, object: token, userInfo: report, deliverImmediately: true)
    }

    static func locate(_ id: UUID) -> [String: Any] {
        let center = DistributedNotificationCenter.default()
        let token = UUID().uuidString
        var result: [String: Any]?
        let observer = center.addObserver(forName: response, object: token, queue: .main) { notification in
            result = notification.userInfo as? [String: Any]
        }
        defer { center.removeObserver(observer) }
        center.postNotificationName(request, object: token, userInfo: ["key": ChatIdentity.localKey(id)],
                                    deliverImmediately: true)
        let deadline = Date().addingTimeInterval(19)
        while result == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.07)) }
        return result ?? ["displayed": false, "status": "The running companion did not respond"]
    }
}

final class BadgePanel: NSPanel {
    let star = StarButton()

    init() {
        let rect = CGRect(x: 0, y: 0, width: MarkerSize.regular.points, height: MarkerSize.regular.points)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .floating
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let surface = NSView(frame: rect)
        star.frame = surface.bounds
        star.autoresizingMask = [.width, .height]
        star.liveAppearance = true
        star.hidesUnusedOutline = true
        surface.addSubview(star)
        contentView = surface
    }

    override var canBecomeKey: Bool { false }

    var samplePoints: (inside: [CGPoint], outside: [CGPoint]) {
        func local(_ p: CGPoint) -> CGPoint {
            CGPoint(x: star.bounds.width * p.x, y: star.bounds.height * (star.isFlipped ? p.y : 1 - p.y))
        }
        let probes = star.shape.probes
        return (probes.inside.map(local), probes.outside.map(local))
    }

    func pickerHitReport(above pid: pid_t, titlePoint: CGPoint) -> [String: Any] {
        let hostIDs = Set(WindowStack.current().windows.filter { $0.pid == pid && $0.id != windowNumber }.map(\.id))
        func recipient(at local: CGPoint) -> Int {
            NSWindow.windowNumber(at: convertPoint(toScreen: local), belowWindowWithWindowNumber: 0)
        }
        let samples = samplePoints
        let hits = samples.inside.filter { point in
            let local = star.convert(point, to: nil)
            return recipient(at: local) == windowNumber && contentView?.hitTest(local) === star
        }.count
        let misses = samples.outside.filter { point in
            hostIDs.contains(recipient(at: star.convert(point, to: nil)))
        }.count
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let title = CGPoint(x: titlePoint.x, y: top - titlePoint.y)
        let titleGoesToHost = hostIDs.contains(NSWindow.windowNumber(at: title, belowWindowWithWindowNumber: 0))
        return ["markerShape": star.shape.rawValue, "markerSize": star.bounds.width, "clickablePoints": hits, "pointsTested": samples.inside.count,
                "outsidePointsToCodex": misses, "outsidePointsTested": samples.outside.count,
                "titleClickGoesToCodex": titleGoesToHost,
                "shapeRoutingValid": hits == samples.inside.count && misses == samples.outside.count && titleGoesToHost]
    }

    func visibilityReport(above pid: pid_t, expected: CGRect) -> [String: Any] {
        let id = windowNumber
        let anchor = star.shape.probes.inside[0]
        let point = CGPoint(x: expected.minX + anchor.x * expected.width, y: expected.minY + anchor.y * expected.height)
        let covering = WindowStack.current().windows.filter { $0.frame.contains(point) }
        let own = covering.firstIndex { $0.id == id }
        let host = covering.firstIndex { $0.pid == pid && $0.id != id }
        let above = own.flatMap { i in host.map { i < $0 } } ?? false
        displayIfNeeded()
        var ink = 0
        if !star.bounds.isEmpty, let bitmap = star.bitmapImageRepForCachingDisplay(in: star.bounds) {
            star.cacheDisplay(in: star.bounds, to: bitmap)
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.6 { ink += 1 }
            }
        }
        return ["panelOnScreen": own != nil, "aboveCodex": above, "frontmostAtStar": own == 0,
                "painted": ink >= 12, "badgeFrame": NSStringFromRect(expected), "display": screen?.localizedName ?? ""]
    }
}
