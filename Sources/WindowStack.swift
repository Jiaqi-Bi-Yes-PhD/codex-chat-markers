import AppKit

struct DesktopWindow {
    // Reserve a distinct level for this app's transparent marker column so
    // its settings, preview and color panels still count as obstructions.
    static let markerLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    let id: Int
    let pid: pid_t
    let layer: Int
    let frame: CGRect
    var spansDisplay = false

    func isStarButton(ownedBy owners: Set<pid_t>) -> Bool {
        owners.contains(pid) && layer == Self.markerLevel.rawValue
    }
}

// Use window geometry and click destinations, without reading names or images.
struct WindowStack {
    let windows: [DesktopWindow]
    private let hitWindow: ((CGPoint, Int) -> Int)?

    init(windows: [DesktopWindow], hitWindow: ((CGPoint, Int) -> Int)? = nil) {
        self.windows = windows
        self.hitWindow = hitWindow
    }

    private static func spansDisplay(_ bounds: CGRect) -> Bool {
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        guard CGGetDisplaysWithPoint(center, 1, &display, &count) == .success, count == 1 else { return false }
        return bounds == CGDisplayBounds(display)
    }

    static func current() -> WindowStack {
        let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return WindowStack(windows: entries.compactMap { entry in
            guard let id = entry[kCGWindowNumber as String] as? Int,
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer >= 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.04,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), !bounds.isEmpty else { return nil }
            let full = layer == NSWindow.Level.floating.rawValue && spansDisplay(bounds)
            return DesktopWindow(id: id, pid: pid, layer: layer, frame: bounds, spansDisplay: full)
        }) { point, below in
            // Quartz uses a top-left origin. AppKit uses the primary display's
            // bottom-left origin even when the chat is on a different screen.
            let location = CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).maxY - point.y)
            return NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: below)
        }
    }

    func hostWindow(pid: pid_t, bounds: CGRect) -> DesktopWindow? {
        windows.first { w in
            w.pid == pid && w.layer == 0 &&
                abs(w.frame.minX - bounds.minX) <= 4 && abs(w.frame.minY - bounds.minY) <= 4 &&
                abs(w.frame.width - bounds.width) <= 6 && abs(w.frame.height - bounds.height) <= 6
        }
    }

    func stillContains(_ window: DesktopWindow) -> Bool {
        windows.contains { $0.id == window.id && $0.pid == window.pid && $0.frame == window.frame }
    }

    func exposes(_ hostID: Int, at point: CGPoint, badgeOwners: Set<pid_t>) -> Bool {
        exposes(hostID, at: point, badge: nil, badgeOwners: badgeOwners)
    }

    func exposes(_ hostID: Int, throughout area: CGRect, badgeOwners: Set<pid_t>) -> Bool {
        guard !area.isEmpty else { return false }
        return exposes(hostID, at: CGPoint(x: area.midX, y: area.midY), badge: area, badgeOwners: badgeOwners)
    }

    private func exposes(_ hostID: Int, at point: CGPoint, badge: CGRect?, badgeOwners: Set<pid_t>) -> Bool {
        guard let host = windows.first(where: { $0.id == hostID }), host.frame.contains(point),
              badge.map({ host.frame.contains($0) }) ?? true else { return false }
        var needsHitTest = false
        for window in windows {
            if window.id == hostID { break }
            if window.isStarButton(ownedBy: badgeOwners) { continue }
            let overlaps = badge.map { !window.frame.intersection($0).isEmpty } ?? window.frame.contains(point)
            if !overlaps { continue }
            // Codex can put a transparent floating window over an entire
            // display. Keep checking for real windows underneath it.
            guard window.pid == host.pid, window.layer == NSWindow.Level.floating.rawValue,
                  window.spansDisplay else { return false }
            needsHitTest = true
        }
        guard needsHitTest else { return true }
        guard let hitWindow else { return false }
        func reachesHost(_ sample: CGPoint) -> Bool {
            let first = hitWindow(sample, 0)
            if first == hostID { return true }
            // A marker already drawn above the overlay can receive the first
            // hit. Only look through the companion's own marker column.
            guard windows.contains(where: {
                $0.id == first && $0.isStarButton(ownedBy: badgeOwners) && $0.frame.contains(sample)
            }) else { return false }
            return hitWindow(sample, first) == hostID
        }
        guard reachesHost(point) else { return false }
        guard let badge else { return true }
        let edges = badge.insetBy(dx: 0.5, dy: 0.5)
        return [CGPoint(x: edges.minX, y: edges.minY), CGPoint(x: edges.minX, y: edges.maxY),
                CGPoint(x: edges.maxX, y: edges.minY), CGPoint(x: edges.maxX, y: edges.maxY)].allSatisfy(reachesHost)
    }
}
