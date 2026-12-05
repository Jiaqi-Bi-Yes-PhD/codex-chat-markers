import CoreGraphics

// Web content can keep reporting rectangles relative to a former window origin.
// Normalize all of its frames before clipping, drawing or validating clicks.
struct SidebarCoordinates: Equatable {
    let offset: CGSize
    static let screen = SidebarCoordinates(offset: .zero)

    func screenFrame(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: offset.width, dy: offset.height) }

    static func matchesWindowSize(_ frame: CGRect, _ window: CGRect) -> Bool {
        abs(frame.width - window.width) <= 3 && abs(frame.height - window.height) <= 3
    }

    static func resolve(window: CGRect, sidebar: CGRect, renderer: CGRect?,
                        hitFrame: (CGPoint) -> CGRect?) -> SidebarCoordinates? {
        let proposed = renderer.flatMap { frame -> SidebarCoordinates? in
            guard matchesWindowSize(frame, window) else { return nil }
            let offset = CGSize(width: window.minX - frame.minX, height: window.minY - frame.minY)
            return abs(offset.width) <= 1 && abs(offset.height) <= 1 ? .screen : SidebarCoordinates(offset: offset)
        }
        // A full-height sidebar shares the renderer's bottom edge. If only
        // that window's former bounds can contain it, the origins give the
        // translation even when point tests return generic groups.
        if let renderer, let proposed, proposed != .screen,
           abs(renderer.maxY - sidebar.maxY) <= 3, renderer.insetBy(dx: -3, dy: -3).contains(sidebar),
           !window.insetBy(dx: -8, dy: -8).contains(sidebar),
           window.insetBy(dx: -3, dy: -3).contains(proposed.screenFrame(sidebar)) { return proposed }

        let proposedSidebar = proposed?.screenFrame(sidebar).intersection(window)
        let leftColumn = CGRect(x: window.minX, y: window.minY, width: min(window.width / 2, 300), height: window.height)
        let area = proposedSidebar.flatMap { $0.width > 60 && $0.height > 80 ? $0 : nil } ?? leftColumn
        var samples: [(point: CGPoint, frame: CGRect)] = []
        for fraction in [0.28, 0.44, 0.60, 0.76, 0.86, 0.36, 0.52, 0.68, 0.21] {
            let point = CGPoint(x: area.minX + min(100, area.width * 0.5), y: area.minY + area.height * fraction)
            guard let frame = hitFrame(point), !samples.contains(where: { $0.frame == frame }) else { continue }
            samples.append((point, frame))
        }
        func votes(for coordinates: SidebarCoordinates) -> Int {
            samples.filter { sample in
                coordinates.screenFrame(sample.frame).insetBy(dx: -2, dy: -2).contains(sample.point)
            }.count
        }
        if !samples.isEmpty, votes(for: .screen) == samples.count { return .screen }
        if let proposed, votes(for: proposed) >= 2, votes(for: proposed) == samples.count { return proposed }
        if samples.isEmpty {
            guard window.insetBy(dx: -8, dy: -8).contains(sidebar), proposed == nil || proposed == .screen else { return nil }
            return .screen
        }

        // If the web area is inset or its size is unavailable, locate the
        // edges of a small, independently hit-tested element to recover the origin.
        let horizontallyAligned = samples.allSatisfy { $0.point.x >= $0.frame.minX && $0.point.x <= $0.frame.maxX }
        let verticallyAligned = samples.allSatisfy { $0.point.y >= $0.frame.minY && $0.point.y <= $0.frame.maxY }
        for (point, frame) in samples.prefix(3) {
            let dx = measuredOffset(at: point, reported: frame, within: window, horizontal: true, hitFrame: hitFrame)
            let dy = measuredOffset(at: point, reported: frame, within: window, horizontal: false, hitFrame: hitFrame)
            guard let x = dx ?? (horizontallyAligned ? 0 : nil),
                  let y = dy ?? (verticallyAligned ? 0 : nil) else { continue }
            let measured = SidebarCoordinates(offset: CGSize(width: x, height: y))
            if votes(for: measured) >= 2, votes(for: measured) == samples.count { return measured }
        }
        return nil
    }

    private static func measuredOffset(at point: CGPoint, reported frame: CGRect, within window: CGRect,
                                       horizontal: Bool, hitFrame: (CGPoint) -> CGRect?) -> CGFloat? {
        let center = horizontal ? point.x : point.y
        let length = horizontal ? frame.width : frame.height
        func location(_ value: CGFloat) -> CGPoint {
            horizontal ? CGPoint(x: value, y: point.y) : CGPoint(x: point.x, y: value)
        }
        func edge(toward limit: CGFloat) -> CGFloat? {
            let outsidePoint = location(limit)
            guard window.contains(outsidePoint), hitFrame(outsidePoint) != frame else { return nil }
            var outside = limit
            var inside = center
            for _ in 0..<10 {
                let middle = (inside + outside) / 2
                if hitFrame(location(middle)) == frame { inside = middle } else { outside = middle }
            }
            return (inside + outside) / 2
        }
        let minimum = horizontal ? window.minX : window.minY
        let maximum = horizontal ? window.maxX : window.maxY
        guard let lower = edge(toward: max(minimum + 1, center - length - 3)),
              let upper = edge(toward: min(maximum - 1, center + length + 3)),
              abs(upper - lower - length) <= 2.5 else { return nil }
        let reportedCenter = horizontal ? frame.midX : frame.midY
        return ((lower + upper) / 2 - reportedCenter).rounded()
    }
}
