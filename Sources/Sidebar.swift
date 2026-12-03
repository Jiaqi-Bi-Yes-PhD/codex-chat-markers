import AppKit
import ApplicationServices

struct ProjectRow {
    let key: String
    let link: CGRect
    let hoverRegion: CGRect
    let badge: CGRect
    let hitPoint: CGPoint
    let listName: String
    let expectedTitles: Set<String>
    let control: AXUIElement?
    let style: MarkerStyle
    let title: String

    var starPoint: CGPoint {
        let p = style.shape.probes.inside[0]
        return CGPoint(x: badge.minX + p.x * badge.width, y: badge.minY + p.y * badge.height)
    }

    func isExposed(in stack: WindowStack, above host: DesktopWindow, badgeOwners: Set<pid_t>) -> Bool {
        stack.exposes(host.id, throughout: badge, badgeOwners: badgeOwners) &&
            stack.exposes(host.id, at: hitPoint, badgeOwners: badgeOwners)
    }
}

// Chromium sometimes hit-tests a text sibling even though the pointer is
// directly over the chat button. Match it to one line in the same AX list.
struct ProjectTitleHit {
    let sameList: Bool
    let aligned: Bool
    let titleMatches: Bool
    let hasText: Bool
    private let tightFit: Bool

    init(row: CGRect, text: CGRect, point: CGPoint, sameList: Bool, expected: Set<String>, actual: [String]) {
        self.sameList = sameList
        let labels = Set(actual.map(normalizedTitle).filter { !$0.isEmpty })
        hasText = !labels.isEmpty
        titleMatches = !expected.isDisjoint(with: labels)
        let overlap = row.intersection(text)
        let yOffset = abs(row.midY - text.midY)
        // Hover actions shrink the button, while Chromium can keep the full
        // title frame. Compare the shared area against the smaller element.
        aligned = !row.isEmpty && !text.isEmpty && row.insetBy(dx: -1, dy: -1).contains(point) &&
            text.insetBy(dx: -1, dy: -1).contains(point) && yOffset <= max(3, min(5, row.height / 4)) &&
            overlap.height >= min(row.height, text.height) * 0.80 &&
            overlap.width >= min(row.width, text.width) * 0.80
        tightFit = abs(row.minX - text.minX) <= 2 && yOffset <= 2 &&
            text.height >= row.height * 0.60 && text.width >= row.width * 0.55 && text.width <= row.width + 2
    }

    var accepted: Bool { sameList && aligned && (titleMatches || (!hasText && tightFit)) }
}

struct SidebarNode<Element> {
    let role: String
    let label: String
    let frame: CGRect?
    let url: URL?
    let children: [Element]
    var aliases: [String] = []
    var titleFrame: CGRect?
    var directKey: String?
    var control: AXUIElement?
    var clipsChildren = false
}

final class ScanCounts {
    var totals: [String: Int] = [:]
    let targetKey: String?
    var target: [String: Any] = [:]
    init(targetKey: String? = nil) { self.targetKey = targetKey }
    func count(_ name: String) { totals[name, default: 0] += 1 }
}

enum ProjectRows {
    static func isProjectList(role: String, label: String) -> Bool {
        role == "AXList" && label.hasPrefix("Chats in ") && label.count > "Chats in ".count
    }

    // Begin at the navigation landmark, carry the visible clip through the
    // tree, and anchor only a uniquely identified chat in a project list.
    static func collect<Element>(
        from root: Element, in sidebar: CGRect, counts: ScanCounts? = nil, catalog: ChatCatalog = ChatCatalog(),
        preferences: MarkerPreferences = MarkerPreferences(),
        read: (Element, Bool) -> SidebarNode<Element>?,
        diagnoseHit: ((Element, ProjectRow) -> [String: Any])? = nil,
        resolveOverlap: ((ProjectRow) -> Bool)? = nil,
        visible: (Element, ProjectRow) -> Bool
    ) -> [ProjectRow] {
        var rows: [ProjectRow] = []
        var seen = Set<String>()
        var pending: [(element: Element, list: String?, clip: CGRect)] = [(root, nil, sidebar)]
        while let next = pending.popLast() {
            guard let node = read(next.element, next.list != nil) else { continue }
            counts?.count("role." + node.role)
            let isProject = isProjectList(role: node.role, label: node.label)
            let list = isProject ? node.label : next.list
            if node.role == "AXList" && !node.label.isEmpty { counts?.count("namedLists") }
            if isProject { counts?.count("projectLists") }
            if node.role == "AXLink" || node.role == "AXButton" {
                guard let list, let link = node.frame else { continue }
                let labels = ([node.label] + node.aliases).filter { !$0.isEmpty }
                if !labels.isEmpty { counts?.count("namedProjectControls") }
                let project = String(list.dropFirst("Chats in ".count))
                let direct = node.directKey ?? node.url.flatMap(ChatIdentity.key(for:))
                let key = direct ?? catalog.match(project: project, labels: labels)
                guard let key, !seen.contains(key) else { continue }
                if let counts, counts.targetKey == key {
                    counts.target["foundInProject"] = true
                    counts.target["rowFrame"] = NSStringFromRect(link)
                    counts.target["clip"] = NSStringFromRect(next.clip)
                }
                let intersection = link.intersection(next.clip)
                guard intersection.width >= 4, intersection.height >= 8 else { continue }
                counts?.count("visibleProjectControls")
                counts?.count(direct == nil ? "catalogMatches" : "directMatches")
                var fallback = link
                fallback.origin.x = max(sidebar.minX + 30, link.minX)
                let anchor = node.titleFrame.flatMap { link.intersects($0) ? $0 : nil } ?? fallback
                if node.titleFrame != nil { counts?.count("textAnchors") }
                let style = preferences.style(for: key)
                guard let badge = SidebarGeometry.badge(for: link, in: sidebar, size: style.size,
                                                       titleStart: anchor.minX, clip: next.clip) else { continue }
                if let counts, counts.targetKey == key { counts.target["badgeFrame"] = NSStringFromRect(badge) }
                let hover = SidebarGeometry.hoverSlot(for: intersection, in: sidebar)
                let expected = catalog.titlesByKey[key] ?? Set(labels.map(normalizedTitle))
                let candidates = SidebarGeometry.hitPoints(in: intersection).map { point in
                    ProjectRow(key: key, link: link, hoverRegion: hover, badge: badge, hitPoint: point,
                               listName: list, expectedTitles: expected, control: node.control, style: style,
                               title: catalog.displayTitles[key] ?? labels.first ?? "")
                }
                let row = candidates.first { visible(next.element, $0) }
                if let counts, counts.targetKey == key, let diagnoseHit, let sample = row ?? candidates.first {
                    counts.target["hitTest"] = diagnoseHit(next.element, sample)
                }
                guard let row else { continue }
                rows.append(row)
                seen.insert(key)
                continue
            }
            if ["AXStaticText", "AXImage", "AXTextField", "AXTextArea", "AXMenu"].contains(node.role) {
                continue
            }
            let clipToList = isProject && node.frame?.isEmpty == false
            let clip = node.clipsChildren || clipToList ? node.frame.map(next.clip.intersection) ?? next.clip : next.clip
            if !clip.isEmpty { pending.append(contentsOf: node.children.reversed().map { ($0, list, clip) }) }
        }
        // A transient layout can leave two mounted chats at the same location.
        // Consult point evidence only to disambiguate these collisions.
        var overlapHits: [String: Bool] = [:]
        return rows.filter { row in
            let occupying = rows.filter { abs($0.badge.midX - row.badge.midX) < 3 && abs($0.badge.midY - row.badge.midY) < 8 }
            guard occupying.count > 1 else { return true }
            if let counts, counts.targetKey == row.key { counts.target["coincidentRows"] = occupying.count }
            guard let resolveOverlap else { return false }
            let confirmed = occupying.filter { candidate in
                if let hit = overlapHits[candidate.key] { return hit }
                let hit = resolveOverlap(candidate)
                overlapHits[candidate.key] = hit
                return hit
            }
            return confirmed.count == 1 && confirmed[0].key == row.key
        }
    }
}

private enum AX {
    static func values(_ element: AXUIElement, _ keys: [String]) -> [AnyObject] {
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &result) == .success,
              let values = result as? [AnyObject], values.count == keys.count else { return [] }
        return values
    }

    static func element(_ object: AnyObject?) -> AXUIElement? {
        guard let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }

    static func frame(position: AnyObject, size: AnyObject) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        let p = position as! AXValue, s = size as! AXValue
        guard AXValueGetType(p) == .cgPoint, AXValueGetType(s) == .cgSize else { return nil }
        var point = CGPoint.zero, dimensions = CGSize.zero
        guard AXValueGetValue(p, .cgPoint, &point), AXValueGetValue(s, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        let pair = values(element, ["AXPosition", "AXSize"])
        return pair.count == 2 ? frame(position: pair[0], size: pair[1]) : nil
    }

    static func hit(_ app: AXUIElement, _ point: CGPoint) -> AXUIElement? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &element) == .success else { return nil }
        return element
    }

    static func firstAncestor(of start: AXUIElement?, matching: (AXUIElement) -> Bool) -> AXUIElement? {
        var current = start
        for _ in 0..<40 {
            guard let node = current else { break }
            if matching(node) { return node }
            current = element(values(node, ["AXParent"]).first)
        }
        return nil
    }

    static func listLabel(_ element: AXUIElement) -> String {
        let names = values(element, ["AXDescription", "AXTitle"])
        return names.compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }

    static func sidebarNode(_ element: AXUIElement, inProject: Bool, viewport: CGRect? = nil) -> SidebarNode<AXUIElement>? {
        let data = values(element, ["AXRole", "AXPosition", "AXSize", "AXChildren", "AXHidden", "AXDOMClassList"])
        guard data.count == 6, data[4] as? Bool != true, let role = data[0] as? String else { return nil }
        let bounds = frame(position: data[1], size: data[2])
        var children = data[3] as? [AXUIElement] ?? []
        let outside = viewport.map { view in bounds.map { !$0.intersects(view) } ?? true } ?? false
        guard inProject, !outside, role == "AXButton" || role == "AXLink" else {
            let label = role == "AXList" ? listLabel(element) : ""
            var clip = role == "AXScrollArea"
            if role == "AXList" || role == "AXScrollArea" {
                let fields = values(element, ["AXVisibleChildren", "AXExpanded"])
                if fields.count == 2 {
                    if role == "AXList", fields[1] as? Bool == false, (bounds?.height ?? 0) < 8 {
                        children = []
                    } else if children.isEmpty, let visible = fields[0] as? [AXUIElement] {
                        children = visible
                    }
                }
            } else if role == "AXGroup", let classes = data[5] as? [String] {
                clip = classes.contains("overflow-y-auto") || classes.contains("overflow-y-scroll") || classes.contains("overflow-auto")
            }
            return SidebarNode(role: role, label: label,
                               frame: bounds, url: nil, children: children, clipsChildren: clip)
        }
        let attrs = values(element, ["AXTitle", "AXDescription", "AXURL", "AXIdentifier", "AXDOMIdentifier", "AXTitleUIElement"])
        guard attrs.count == 6 else { return nil }
        let url = (attrs[2] as? URL) ?? (attrs[2] as? String).flatMap(URL.init(string:))
        let raw = [attrs[0], attrs[1]].compactMap { $0 as? String }.filter { !$0.isEmpty }
        var aliases = raw.flatMap { $0.components(separatedBy: .newlines) }
        var titleFrame: CGRect?
        var candidates = children
        if let title = AX.element(attrs[5]) { candidates.insert(title, at: 0) }
        // Limit this lookup to labels inside one project-row control.
        var cursor = 0
        while cursor < min(candidates.count, 12) {
            let child = candidates[cursor]
            cursor += 1
            let relative = values(child, ["AXRole", "AXValue", "AXChildren"])
            guard relative.count == 3 else { continue }
            if relative[0] as? String == "AXStaticText", let value = relative[1] as? String, !value.isEmpty {
                aliases.append(value)
                if titleFrame == nil { titleFrame = frame(child) }
            } else if relative[0] as? String == "AXGroup" {
                candidates.append(contentsOf: relative[2] as? [AXUIElement] ?? [])
            }
        }
        let direct = [attrs[3], attrs[4]].compactMap { $0 as? String }.compactMap(UUID.init(uuidString:)).first
        return SidebarNode(role: role, label: raw.first ?? "", frame: bounds, url: url, children: children,
                           aliases: Array(Set(aliases)).sorted(), titleFrame: titleFrame,
                           directKey: direct.map(ChatIdentity.localKey), control: element)
    }

    static func isNavigation(_ element: AXUIElement) -> Bool {
        values(element, ["AXRole", "AXSubrole"]).contains { $0 as? String == "AXLandmarkNavigation" }
    }

    // Follow structural containers. A visible sidebar can be missed by point
    // sampling when the window straddles screens or a native surface covers it.
    static func navigation(in window: AXUIElement, bounds: CGRect, counts: ScanCounts?) -> AXUIElement? {
        var queue: [(AXUIElement, AXUIElement?)] = [(window, nil)]
        var cursor = 0
        while cursor < min(queue.count, 420) {
            let (node, ancestor) = queue[cursor]
            cursor += 1
            let data = values(node, ["AXRole", "AXSubrole", "AXChildren", "AXPosition", "AXSize", "AXHidden", "AXDOMClassList"])
            guard data.count == 7, data[5] as? Bool != true, let role = data[0] as? String else { continue }
            counts?.count("navigationRole." + role)
            let subrole = data[1] as? String ?? ""
            let frame = frame(position: data[3], size: data[4])
            let classes = data[6] as? [String] ?? []
            let isSidebar = role == "AXLandmarkNavigation" || subrole == "AXLandmarkNavigation" || classes.contains("sidebar-navigation")
            let inLeftColumn = frame.map { rect in
                rect.width > 80 && rect.width <= max(420, bounds.width * 0.72) &&
                rect.height >= min(180, bounds.height * 0.45) && rect.intersects(bounds) &&
                rect.minX < bounds.minX + min(220, bounds.width * 0.26)
            } ?? false
            if isSidebar && inLeftColumn {
                counts?.count("structuralNavigationRoots")
                return node
            }
            if role == "AXList", ancestor != nil, ProjectRows.isProjectList(role: role, label: listLabel(node)) {
                counts?.count("projectListRoots")
                return ancestor
            }
            guard !["AXStaticText", "AXTextField", "AXTextArea", "AXButton", "AXLink", "AXImage", "AXMenu",
                    "AXToolbar", "AXSheet", "AXDialog"].contains(role),
                  !["AXLandmarkMain", "AXDocumentArticle", "AXApplicationDialog"].contains(subrole) else { continue }
            if let frame, !frame.isEmpty, frame.minX > bounds.minX + min(650, bounds.width * 0.58) { continue }
            let column = ancestor ?? (inLeftColumn ? node : nil)
            var children = data[2] as? [AXUIElement] ?? []
            if children.isEmpty {
                children = values(node, ["AXContents", "AXVisibleChildren"]).compactMap { $0 as? [AXUIElement] }
                    .first { !$0.isEmpty } ?? []
            }
            queue.append(contentsOf: children.map { ($0, column) })
        }
        return nil
    }

    static func modalIsActive(in app: AXUIElement) -> Bool {
        let focused = element(values(app, ["AXFocusedUIElement"]).first)
        return firstAncestor(of: focused) { node in
            let attrs = values(node, ["AXRole", "AXSubrole", "AXModal"])
            guard attrs.count == 3 else { return false }
            let role = attrs[0] as? String ?? ""
            let subrole = attrs[1] as? String ?? ""
            return attrs[2] as? Bool == true || ["AXSheet", "AXDialog", "AXMenu"].contains(role) ||
                ["AXApplicationDialog", "AXSystemDialog", "AXApplicationAlertDialog"].contains(subrole)
        } != nil
    }

    static func titleHit(_ hit: AXUIElement, control: AXUIElement, row: ProjectRow) -> ProjectTitleHit? {
        let fields = values(hit, ["AXRole", "AXPosition", "AXSize", "AXValue", "AXTitle", "AXDescription"])
        guard fields.count == 6, fields[0] as? String == "AXStaticText",
              let rect = frame(position: fields[1], size: fields[2]) else { return nil }
        let isList: (AXUIElement) -> Bool = { node in values(node, ["AXRole"]).first as? String == "AXList" }
        guard let project = firstAncestor(of: control, matching: isList),
              let hitList = firstAncestor(of: hit, matching: isList) else { return nil }
        let labels = fields[3...5].compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }
        return ProjectTitleHit(row: row.link, text: rect, point: row.hitPoint, sameList: CFEqual(project, hitList),
                               expected: row.expectedTitles, actual: labels)
    }

    static func identifiesOverlap(_ row: ProjectRow, in app: AXUIElement) -> Bool {
        guard let control = row.control, let hit = AX.hit(app, row.hitPoint) else { return false }
        if firstAncestor(of: hit, matching: { CFEqual($0, control) }) != nil { return true }
        return titleHit(hit, control: control, row: row)?.accepted == true
    }

    static func hitSummary(_ control: AXUIElement, in app: AXUIElement, row: ProjectRow) -> [String: Any] {
        guard let hit = AX.hit(app, row.hitPoint) else { return ["hit": false] }
        var result: [String: Any] = ["hit": true]
        result["role"] = values(hit, ["AXRole"]).first as? String ?? "unknown"
        if let frame = frame(hit) { result["frame"] = NSStringFromRect(frame) }
        if let title = titleHit(hit, control: control, row: row) {
            result["sameList"] = title.sameList
            result["aligned"] = title.aligned
            result["titleMatches"] = title.titleMatches
            result["hasText"] = title.hasText
            result["titleHitAccepted"] = title.accepted
        }
        return result
    }
}

struct SidebarSnapshot {
    let rows: [ProjectRow]
    let status: String
    var viewport: CGRect?

    func stillContains(_ previous: ProjectRow) -> Bool {
        stillContains(previous, at: nil)
    }

    func stillContains(_ previous: ProjectRow, at click: CGPoint?) -> Bool {
        rows.contains { current in
            guard current.key == previous.key && current.listName == previous.listName,
                  current.style.shape == previous.style.shape, current.style.size == previous.style.size else { return false }
            if let click {
                return previous.style.shape.path(in: previous.badge, flipped: true).contains(click) &&
                    current.style.shape.path(in: current.badge, flipped: true).contains(click)
            }
            return abs(current.badge.midY - previous.badge.midY) <= 3 && abs(current.badge.midX - previous.badge.midX) <= 3
        }
    }
}

// The app serializes polling and the fresh scan used to validate a click.
final class SidebarReader {
    private let badgeOwners: Set<pid_t>
    private let requestsAccessibility: Bool
    private var renderer = RendererAccessibility()
    private var lastPID: pid_t?
    private var lastWindow: AXUIElement?
    private var navigation: AXUIElement?
    private var catalog = ChatCatalog()
    private var lastCatalogRead = -Double.infinity

    init(badgeOwners: Set<pid_t> = [ProcessInfo.processInfo.processIdentifier], requestsAccessibility: Bool = true) {
        self.badgeOwners = badgeOwners
        self.requestsAccessibility = requestsAccessibility
    }

    func disconnect() {
        let application = lastPID.flatMap { pid -> AXUIElement? in
            guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.openai.codex" else { return nil }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            return app
        }
        renderer.disconnect { attribute in
            if let application { AXUIElementSetAttributeValue(application, attribute.rawValue as CFString, kCFBooleanFalse) }
        }
        lastPID = nil
        lastWindow = nil
        navigation = nil
    }

    func scan(pid: pid_t, counts: ScanCounts? = nil, preferences: MarkerPreferences = MarkerPreferences()) -> SidebarSnapshot {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        if pid != lastPID {
            disconnect()
            lastPID = pid
        }
        let now = ProcessInfo.processInfo.systemUptime
        if requestsAccessibility {
            renderer.connect(now: now, enabled: { attribute in
                AX.values(app, [attribute.rawValue]).first as? Bool == true
            }, request: { attribute in
                AXUIElementSetAttributeValue(app, attribute.rawValue as CFString, kCFBooleanTrue)
            })
            for (attribute, result) in renderer.lastResult {
                counts?.totals["rendererRequest." + attribute.rawValue] = Int(result.rawValue)
            }
            if let active = renderer.active { counts?.count("rendererActive." + active.rawValue) }
        }
        if AX.modalIsActive(in: app) { return SidebarSnapshot(rows: [], status: "Waiting for the Codex dialog to close") }
        let stack = WindowStack.current()
        let info = AX.values(app, ["AXFocusedWindow", "AXMainWindow", "AXWindows"])
        guard info.count == 3 else {
            return SidebarSnapshot(rows: [], status: "Waiting for a Codex window")
        }
        var windows: [AXUIElement] = []
        for window in [AX.element(info[0]), AX.element(info[1])].compactMap({ $0 }) + (info[2] as? [AXUIElement] ?? []) {
            if !windows.contains(where: { CFEqual($0, window) }) { windows.append(window) }
        }
        var root: (AXUIElement, CGRect, DesktopWindow)?
        for window in windows {
            guard let bounds = AX.frame(window), bounds.width > 160, bounds.height > 120,
                  let hostWindow = stack.hostWindow(pid: pid, bounds: bounds),
                  AX.values(window, ["AXMinimized"]).first as? Bool != true else { continue }
            counts?.count("candidateWindows")
            if let counts, counts.targetKey != nil { counts.target["hostWindowFrame"] = NSStringFromRect(bounds) }
            let cached = lastWindow.map { CFEqual($0, window) } == true ? navigation : nil
            var nav = cached.flatMap { n in
                AX.values(n, ["AXHidden"]).first as? Bool != true &&
                    AX.frame(n).map { $0.intersects(bounds) } == true ? n : nil
            }
            if nav == nil { nav = AX.navigation(in: window, bounds: bounds, counts: counts) }
            if nav == nil {
                for fraction in [0.3, 0.68, 0.46] {
                    let p = CGPoint(x: bounds.minX + min(90, bounds.width / 4), y: bounds.minY + bounds.height * fraction)
                    nav = AX.firstAncestor(of: AX.hit(app, p), matching: AX.isNavigation)
                    if nav != nil { break }
                }
            }
            guard let nav, let rect = AX.frame(nav) else { continue }
            let visible = rect.intersection(bounds)
            guard visible.width > 64, visible.height > 36 else { continue }
            lastWindow = window
            navigation = nav
            root = (nav, visible, hostWindow)
            if let counts, counts.targetKey != nil { counts.target["sidebarFrame"] = NSStringFromRect(visible) }
            break
        }
        guard let (nav, sidebar, hostWindow) = root else {
            navigation = nil
            let status = renderer.isConnecting(at: now) ? "Connecting to the Codex sidebar" : "Waiting for the project sidebar"
            return SidebarSnapshot(rows: [], status: status)
        }
        if now - lastCatalogRead >= 12 {
            catalog = ChatCatalog.read(from: ChatCatalog.directory)
            lastCatalogRead = now
        }
        let viewport = counts?.targetKey == nil ? sidebar : nil
        let rows = ProjectRows.collect(from: nav, in: sidebar, counts: counts, catalog: catalog, preferences: preferences, read: {
            AX.sidebarNode($0, inProject: $1, viewport: viewport)
        }, diagnoseHit: { control, row in
            var details = AX.hitSummary(control, in: app, row: row)
            details["hostExposedAtStar"] = stack.exposes(hostWindow.id, at: row.starPoint, badgeOwners: self.badgeOwners)
            details["hostExposedAcrossStar"] = stack.exposes(hostWindow.id, throughout: row.badge, badgeOwners: self.badgeOwners)
            details["hostExposedAtRow"] = stack.exposes(hostWindow.id, at: row.hitPoint, badgeOwners: self.badgeOwners)
            return details
        }, resolveOverlap: { AX.identifiesOverlap($0, in: app) }) { _, row in
            row.isExposed(in: stack, above: hostWindow, badgeOwners: badgeOwners)
        }
        let status = rows.isEmpty ? "Expand a project to show eligible chats" :
            "\(rows.count) visible project \(rows.count == 1 ? "chat" : "chats")"
        return SidebarSnapshot(rows: rows, status: status, viewport: sidebar)
    }

}
