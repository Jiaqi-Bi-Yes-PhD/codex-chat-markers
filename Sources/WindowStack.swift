import AppKit

struct DesktopWindow {
    // Reserve a distinct level for this app's transparent marker column so
    // its settings, preview and color panels still count as obstructions.
    static let markerLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    let id: Int
    let pid: pid_t
    let layer: Int
    let frame: CGRect

    func isStarButton(ownedBy owners: Set<pid_t>) -> Bool {
        owners.contains(pid) && layer == Self.markerLevel.rawValue
    }
}

// Front-to-back geometry only. Window names and images are unnecessary.
struct WindowStack {
    let windows: [DesktopWindow]

    static func current() -> WindowStack {
        let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return WindowStack(windows: entries.compactMap { entry in
            guard let id = entry[kCGWindowNumber as String] as? Int,
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer >= 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.04,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), !bounds.isEmpty else { return nil }
            return DesktopWindow(id: id, pid: pid, layer: layer, frame: bounds)
        })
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
        windows.first { $0.frame.contains(point) && !$0.isStarButton(ownedBy: badgeOwners) }?.id == hostID
    }

    func exposes(_ hostID: Int, throughout area: CGRect, badgeOwners: Set<pid_t>) -> Bool {
        guard let front = windows.first(where: {
            !$0.frame.intersection(area).isEmpty && !$0.isStarButton(ownedBy: badgeOwners)
        }) else { return false }
        return front.id == hostID && front.frame.contains(area)
    }
}
