import AppKit
import ApplicationServices

struct ProjectRow {
    let key: String
    let link: CGRect
    let hoverRegion: CGRect
    let scrollViewport: CGRect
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

    // Project lists move with their children. The enclosing scroll viewport
    // stays fixed, so a row may travel beyond its list's previous bounds.
    func movingBadge<Element>(for node: SidebarNode<Element>, catalog: ChatCatalog, includeNearby: Bool = false) -> CGRect? {
        guard let frame = node.frame, abs(frame.minX - link.minX) <= 1, abs(frame.height - link.height) <= 1,
              node.chatKey(in: listName, catalog: catalog) == key else { return nil }
        var moved = badge
        moved.origin.y = (frame.midY - badge.height / 2).rounded()
        return includeNearby || scrollViewport.contains(moved) ? moved : nil
    }
}

struct SidebarPositions {
    enum Hit { case match, conflict, unknown }

    private struct Location: Equatable {
        let project: String
        let badge: CGRect
    }

    private var previous: [String: Location] = [:]

    // A window-sized AXGroup tells us nothing about the chat under a point.
    // In that case require two consecutive, separately scanned positions.
    // A conflicting chat or a missing row always discards the old reading.
    mutating func alignedRows(_ rows: [ProjectRow], check: (ProjectRow) -> Hit) -> [ProjectRow] {
        var observed: [String: Location] = [:]
        let aligned = rows.filter { row in
            let hit = check(row)
            guard hit != .conflict else { return false }
            let location = Location(project: row.listName, badge: row.badge)
            observed[row.key] = location
            return hit == .match || previous[row.key] == location
        }
        previous = observed
        return aligned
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
    var textFrames: [(String, CGRect)] = []
    var directKey: String?
    var control: AXUIElement?
    var clipsChildren = false
    var expanded: Bool?

    var labels: [String] { ([label] + aliases).filter { !$0.isEmpty } }
    var identity: String? { directKey ?? url.flatMap(ChatIdentity.key(for:)) }

    func chatKey(in list: String, catalog: ChatCatalog) -> String? {
        guard role == "AXLink" || role == "AXButton" else { return nil }
        return identity ?? catalog.match(project: String(list.dropFirst("Chats in ".count)), labels: labels)
    }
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

    static func clipsChildren(role: String, classes: [String]) -> Bool {
        if role == "AXScrollArea" { return true }
        return role == "AXGroup" && classes.contains {
            ["overflow-y-auto", "overflow-y-scroll", "overflow-auto", "vertical-scroll-fade-mask"].contains($0)
        }
    }

    // Begin at the navigation landmark, carry the visible clip through the
    // tree, and anchor only a uniquely identified chat in a project list.
    static func collect<Element>(
        from root: Element, in sidebar: CGRect, counts: ScanCounts? = nil, catalog: ChatCatalog = ChatCatalog(),
        preferences: MarkerPreferences = MarkerPreferences(),
        nearby: ((ProjectRow) -> Void)? = nil,
        read: (Element, Bool) -> SidebarNode<Element>?,
        diagnoseHit: ((Element, ProjectRow) -> [String: Any])? = nil,
        resolveOverlap: ((ProjectRow) -> Bool)? = nil,
        visible: (Element, ProjectRow) -> Bool
    ) -> [ProjectRow] {
        var rows: [ProjectRow] = []
        var seen = Set<String>()
        let prepareNearby = nearby != nil && !preferences.markers.isEmpty
        let lookupArea = prepareNearby ? sidebar.insetBy(dx: 0, dy: -sidebar.height) : sidebar
        var pending: [(element: Element, list: String?, clip: CGRect, viewport: CGRect)] = [(root, nil, sidebar, sidebar)]
        while let next = pending.popLast() {
            guard let node = read(next.element, next.list != nil) else { continue }
            counts?.count("role." + node.role)
            let isProject = isProjectList(role: node.role, label: node.label)
            let list = isProject ? node.label : next.list
            if node.role == "AXList" && !node.label.isEmpty { counts?.count("namedLists") }
            if isProject { counts?.count("projectLists") }
            // Chromium can report AXExpanded as false on visible project lists.
            // A collapsed list also lacks enough visible height for a marker.
            if node.expanded == false && (node.frame?.height ?? 0) < 8 { continue }
            if node.role == "AXLink" || node.role == "AXButton" {
                guard let list, let link = node.frame else { continue }
                let labels = node.labels
                if !labels.isEmpty { counts?.count("namedProjectControls") }
                guard let key = node.chatKey(in: list, catalog: catalog), !seen.contains(key) else { continue }
                if let counts, counts.targetKey == key {
                    counts.target["foundInProject"] = true
                    counts.target["rowFrame"] = NSStringFromRect(link)
                    counts.target["clip"] = NSStringFromRect(next.clip)
                }
                let visibleClip = next.clip.intersection(next.viewport)
                let prepare = prepareNearby && preferences.markers[key] != nil
                let intersection = link.intersection(prepare ? next.clip : visibleClip)
                guard intersection.width >= 4, intersection.height >= 8 else { continue }
                let expected = catalog.titlesByKey[key] ?? Set(labels.map(normalizedTitle))
                let captions = catalog.titlesByKey[key] ?? Set(node.label.components(separatedBy: .newlines).map(normalizedTitle))
                let titleFrame = node.textFrames.first { text, frame in
                    captions.contains(normalizedTitle(text)) && frame.width >= 4 && frame.height >= 8 &&
                        link.intersects(frame) && abs(link.midY - frame.midY) <= 5
                }?.1
                if titleFrame != nil { counts?.count("textAnchors") }
                let style = preferences.style(for: key)
                guard let badge = SidebarGeometry.badge(for: link, in: lookupArea, size: style.size,
                                                       titleStart: titleFrame?.minX, clip: prepare ? next.clip : visibleClip) else { continue }
                let onScreen = next.viewport.contains(badge)
                let titleArea = onScreen ? intersection.intersection(next.viewport) : intersection
                let hover = SidebarGeometry.hoverSlot(for: titleArea, in: sidebar)
                let candidates = SidebarGeometry.hitPoints(in: titleArea).map { point in
                    ProjectRow(key: key, link: link, hoverRegion: hover, scrollViewport: next.viewport,
                               badge: badge, hitPoint: point,
                               listName: list, expectedTitles: expected, control: node.control, style: style,
                               title: catalog.displayTitles[key] ?? labels.first ?? "")
                }
                if !onScreen {
                    if prepare, let candidate = candidates.first { nearby?(candidate) }
                    continue
                }
                counts?.count("visibleProjectControls")
                counts?.count(node.identity == nil ? "catalogMatches" : "directMatches")
                if let counts, counts.targetKey == key {
                    counts.target["clip"] = NSStringFromRect(visibleClip)
                    counts.target["badgeFrame"] = NSStringFromRect(badge)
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
            let viewport = isProject ? next.clip : next.viewport
            // Keep one screen of mounted project rows available on either
            // side. Only saved marks can enter the noninteractive buffer.
            let region = isProject && prepareNearby ? next.clip.insetBy(dx: 0, dy: -sidebar.height) : next.clip
            let clip = node.clipsChildren || clipToList ? node.frame.map(region.intersection) ?? region : region
            if !clip.isEmpty { pending.append(contentsOf: node.children.reversed().map { ($0, list, clip, viewport) }) }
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

    static func sidebarNode(_ element: AXUIElement, inProject: Bool, viewport: CGRect?,
                            coordinates: SidebarCoordinates, tracking: Bool = false) -> SidebarNode<AXUIElement>? {
        let names = ["AXTitle", "AXDescription", "AXURL", "AXIdentifier", "AXDOMIdentifier"]
        let fields = ["AXRole", "AXPosition", "AXSize", "AXHidden"]
        let data = values(element, fields + (tracking ? names : ["AXChildren", "AXDOMClassList"]))
        guard data.count >= 6, data[3] as? Bool != true, let role = data[0] as? String else { return nil }
        let bounds = frame(position: data[1], size: data[2]).map(coordinates.screenFrame)
        var children = data[4] as? [AXUIElement] ?? []
        let outside = viewport.map { view in bounds.map { !$0.intersects(view) } ?? true } ?? false
        guard inProject, !outside, role == "AXButton" || role == "AXLink" else {
            if tracking { return nil }
            let label = role == "AXList" ? listLabel(element) : ""
            let clip = ProjectRows.clipsChildren(role: role, classes: data[5] as? [String] ?? [])
            var expanded: Bool?
            if role == "AXList" || role == "AXScrollArea" {
                let fields = values(element, ["AXVisibleChildren", "AXExpanded"])
                if fields.count == 2 {
                    if role == "AXList" { expanded = fields[1] as? Bool }
                    if children.isEmpty, let visible = fields[0] as? [AXUIElement] {
                        children = visible
                    }
                }
            }
            return SidebarNode(role: role, label: label,
                               frame: bounds, url: nil, children: children, clipsChildren: clip, expanded: expanded)
        }
        let attrs = tracking ? Array(data.dropFirst(fields.count)) : values(element, names + ["AXTitleUIElement"])
        guard attrs.count >= names.count else { return nil }
        let url = (attrs[2] as? URL) ?? (attrs[2] as? String).flatMap(URL.init(string:))
        let raw = [attrs[0], attrs[1]].compactMap { $0 as? String }.filter { !$0.isEmpty }
        var aliases = raw.flatMap { $0.components(separatedBy: .newlines) }
        var textFrames: [(String, CGRect)] = []
        var candidates = children
        if !tracking, let title = AX.element(attrs[5]) { candidates.insert(title, at: 0) }
        // Limit this lookup to labels inside one project-row control.
        var cursor = 0
        while cursor < min(candidates.count, 12) {
            let child = candidates[cursor]
            cursor += 1
            let relative = values(child, ["AXRole", "AXValue", "AXChildren"])
            guard relative.count == 3 else { continue }
            if relative[0] as? String == "AXStaticText", let value = relative[1] as? String, !value.isEmpty {
                aliases.append(value)
                if let bounds = frame(child) { textFrames.append((value, coordinates.screenFrame(bounds))) }
            } else if relative[0] as? String == "AXGroup" {
                candidates.append(contentsOf: relative[2] as? [AXUIElement] ?? [])
            }
        }
        let direct = [attrs[3], attrs[4]].compactMap { $0 as? String }.compactMap(UUID.init(uuidString:)).first
        return SidebarNode(role: role, label: raw.first ?? "", frame: bounds, url: url, children: children,
                           aliases: Array(Set(aliases)).sorted(), textFrames: textFrames,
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
            let hasSidebarSize = frame.map { rect in
                rect.width > 80 && rect.width <= max(420, bounds.width * 0.72) &&
                rect.height >= min(180, bounds.height * 0.45)
            } ?? false
            let inLeftColumn = hasSidebarSize && (frame.map { rect in
                rect.intersects(bounds) && rect.minX < bounds.minX + min(220, bounds.width * 0.26)
            } ?? false)
            if isSidebar && hasSidebarSize {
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

    static func rendererFrame(above navigation: AXUIElement, in window: AXUIElement) -> CGRect? {
        var current: AXUIElement? = navigation
        for _ in 0..<24 {
            guard let node = current, !CFEqual(node, window) else { break }
            let fields = values(node, ["AXRole", "AXPosition", "AXSize", "AXParent"])
            guard fields.count == 4 else { break }
            if fields[0] as? String == "AXWebArea" { return frame(position: fields[1], size: fields[2]) }
            current = element(fields[3])
        }
        return nil
    }

    static func sidebarProbeFrame(in app: AXUIElement, at point: CGPoint, reportedSidebar: CGRect) -> CGRect? {
        guard let hit = hit(app, point) else { return nil }
        let fields = values(hit, ["AXRole", "AXPosition", "AXSize"])
        guard fields.count == 3, let role = fields[0] as? String,
              ["AXStaticText", "AXButton", "AXLink"].contains(role),
              let rect = frame(position: fields[1], size: fields[2]),
              (4...360).contains(rect.width), (8...48).contains(rect.height), reportedSidebar.intersects(rect) else { return nil }
        return rect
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

    static func titleHit(_ hit: AXUIElement, control: AXUIElement, row: ProjectRow, at point: CGPoint,
                         coordinates: SidebarCoordinates) -> ProjectTitleHit? {
        let fields = values(hit, ["AXRole", "AXPosition", "AXSize", "AXValue", "AXTitle", "AXDescription"])
        guard fields.count == 6, fields[0] as? String == "AXStaticText",
              let rect = frame(position: fields[1], size: fields[2]) else { return nil }
        let isList: (AXUIElement) -> Bool = { node in values(node, ["AXRole"]).first as? String == "AXList" }
        guard let project = firstAncestor(of: control, matching: isList),
              let hitList = firstAncestor(of: hit, matching: isList) else { return nil }
        let labels = fields[3...5].compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }
        return ProjectTitleHit(row: row.link, text: coordinates.screenFrame(rect), point: point, sameList: CFEqual(project, hitList),
                               expected: row.expectedTitles, actual: labels)
    }

    static func identifiesOverlap(_ row: ProjectRow, in app: AXUIElement, coordinates: SidebarCoordinates) -> Bool {
        guard let control = row.control, let hit = AX.hit(app, row.hitPoint) else { return false }
        if firstAncestor(of: hit, matching: { CFEqual($0, control) }) != nil { return true }
        return titleHit(hit, control: control, row: row, at: row.hitPoint, coordinates: coordinates)?.accepted == true
    }

    static func positionHit(for row: ProjectRow, in app: AXUIElement, coordinates: SidebarCoordinates,
                            catalog: ChatCatalog) -> SidebarPositions.Hit {
        guard let control = row.control else { return .unknown }
        let visibleRow = row.link.intersection(row.hoverRegion)
        for point in SidebarGeometry.hitPoints(in: visibleRow) {
            guard let hit = AX.hit(app, point), let bounds = frame(hit), bounds.height <= max(row.link.height * 2, 48),
                  coordinates.screenFrame(bounds).insetBy(dx: -2, dy: -2).contains(point) else { continue }
            let button = firstAncestor(of: hit) { node in
                if CFEqual(node, control) { return true }
                let role = values(node, ["AXRole"]).first as? String
                return role == "AXButton" || role == "AXLink"
            }
            if let button {
                if CFEqual(button, control) { return .match }
                if let other = sidebarNode(button, inProject: true, viewport: visibleRow, coordinates: coordinates),
                   let key = other.chatKey(in: row.listName, catalog: catalog), key != row.key { return .conflict }
            }
            if let title = titleHit(hit, control: control, row: row, at: point, coordinates: coordinates),
               title.aligned, title.hasText {
                return title.accepted ? .match : .conflict
            }
        }
        return .unknown
    }

    static func hitSummary(_ control: AXUIElement, in app: AXUIElement, row: ProjectRow, clip: CGRect,
                           coordinates: SidebarCoordinates) -> [String: Any] {
        let points = [row.hitPoint] + SidebarGeometry.hitPoints(in: row.link.intersection(clip)).filter { $0 != row.hitPoint }
        var fallback: [String: Any] = ["hit": false, "rowPositionConfirmed": false]
        for point in points {
            guard clip.contains(point), let hit = AX.hit(app, point) else { continue }
            var result: [String: Any] = ["hit": true, "point": NSStringFromPoint(point), "rowPositionConfirmed": false]
            result["role"] = values(hit, ["AXRole"]).first as? String ?? "unknown"
            if let frame = frame(hit) {
                result["reportedFrame"] = NSStringFromRect(frame)
                result["frame"] = NSStringFromRect(coordinates.screenFrame(frame))
            }
            if let title = titleHit(hit, control: control, row: row, at: point, coordinates: coordinates) {
                result["sameList"] = title.sameList
                result["aligned"] = title.aligned
                result["titleMatches"] = title.titleMatches
                result["titleHitAccepted"] = title.accepted
                result["rowPositionConfirmed"] = title.accepted && title.titleMatches
            }
            if firstAncestor(of: hit, matching: { CFEqual($0, control) }) != nil {
                result["controlMatches"] = true
                result["rowPositionConfirmed"] = true
            }
            if result["rowPositionConfirmed"] as? Bool == true { return result }
            if fallback["hit"] as? Bool != true { fallback = result }
        }
        return fallback
    }
}

struct SidebarSnapshot {
    let rows: [ProjectRow]
    let status: String
    var viewport: CGRect?
    var tracking: SidebarTracking?
    var pendingPositions = false
    var nearby: [ProjectRow] = []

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

// This immutable snapshot lets motion reads run independently of a full scan.
struct SidebarTracking {
    let host: DesktopWindow
    let coordinates: SidebarCoordinates
    let badgeOwners: Set<pid_t>
    let catalog: ChatCatalog

    func movingBadges(for rows: [ProjectRow]) -> [String: MarkerMotion.Sample] {
        let stack = WindowStack.current()
        guard stack.stillContains(host) else { return [:] }
        var positions: [String: MarkerMotion.Sample] = [:]
        for row in rows {
            guard let control = row.control,
                  let node = AX.sidebarNode(control, inProject: true, viewport: nil,
                                            coordinates: coordinates, tracking: true) else {
                positions[row.key] = .unavailable
                continue
            }
            // Some older controls expose their title only through child text.
            let fullNode = node.identity == nil && node.labels.isEmpty
                ? AX.sidebarNode(control, inProject: true, viewport: row.scrollViewport, coordinates: coordinates) : node
            guard let fullNode, let badge = row.movingBadge(for: fullNode, catalog: catalog, includeNearby: true) else { continue }
            if row.scrollViewport.contains(badge) && !stack.exposes(host.id, throughout: badge, badgeOwners: badgeOwners) {
                continue
            }
            positions[row.key] = .measured(badge)
        }
        return positions
    }
}

// The app serializes polling and the fresh scan used to validate a click.
final class SidebarReader {
    private struct Geometry: Equatable {
        let windowID: Int
        let window: CGRect
        let sidebar: CGRect
        let renderer: CGRect?
    }

    private let badgeOwners: Set<pid_t>
    private let requestsAccessibility: Bool
    private var renderer = RendererAccessibility()
    private var lastPID: pid_t?
    private var lastWindow: AXUIElement?
    private var navigation: AXUIElement?
    private var alignment: (geometry: Geometry, coordinates: SidebarCoordinates)?
    private var scrollContext: (revision: Int, windowID: Int)?
    private var scrollPositions = SidebarPositions()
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
        alignment = nil
        scrollContext = nil
        scrollPositions = SidebarPositions()
    }

    func scan(pid: pid_t, counts: ScanCounts? = nil, preferences: MarkerPreferences = MarkerPreferences(),
              afterScroll scroll: Int? = nil) -> SidebarSnapshot {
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
        var root: (AXUIElement, CGRect, DesktopWindow, SidebarCoordinates)?
        var awaitingAlignment = false
        for window in windows {
            guard let bounds = AX.frame(window), bounds.width > 160, bounds.height > 120,
                  let hostWindow = stack.hostWindow(pid: pid, bounds: bounds),
                  AX.values(window, ["AXMinimized"]).first as? Bool != true else { continue }
            counts?.count("candidateWindows")
            if let counts, counts.targetKey != nil { counts.target["hostWindowFrame"] = NSStringFromRect(hostWindow.frame) }
            let cached = lastWindow.map { CFEqual($0, window) } == true ? navigation : nil
            var nav = cached.flatMap { n in
                AX.values(n, ["AXHidden"]).first as? Bool != true && AX.frame(n)?.isEmpty == false ? n : nil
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
            let geometry = Geometry(windowID: hostWindow.id, window: hostWindow.frame, sidebar: rect,
                                    renderer: AX.rendererFrame(above: nav, in: window))
            if let counts, counts.targetKey != nil {
                counts.target["reportedSidebarFrame"] = NSStringFromRect(rect)
                if let frame = geometry.renderer { counts.target["rendererFrame"] = NSStringFromRect(frame) }
            }
            let cachedCoordinates = alignment.flatMap { $0.geometry == geometry ? $0.coordinates : nil }
            let coordinates = cachedCoordinates ?? SidebarCoordinates.resolve(window: hostWindow.frame, sidebar: rect,
                renderer: geometry.renderer) { point in
                    guard stack.exposes(hostWindow.id, at: point, badgeOwners: badgeOwners) else { return nil }
                    return AX.sidebarProbeFrame(in: app, at: point, reportedSidebar: rect)
                }
            guard let coordinates else { awaitingAlignment = true; continue }
            let visible = coordinates.screenFrame(rect).intersection(hostWindow.frame)
            guard visible.width > 64, visible.height > 36 else { continue }
            lastWindow = window
            navigation = nav
            alignment = (geometry, coordinates)
            root = (nav, visible, hostWindow, coordinates)
            if let counts, counts.targetKey != nil {
                counts.target["sidebarFrame"] = NSStringFromRect(visible)
                counts.target["rendererOffsetX"] = coordinates.offset.width
                counts.target["rendererOffsetY"] = coordinates.offset.height
            }
            break
        }
        guard let (nav, sidebar, hostWindow, coordinates) = root else {
            if awaitingAlignment { return SidebarSnapshot(rows: [], status: "Waiting for the Codex sidebar to align") }
            navigation = nil
            alignment = nil
            let status = renderer.isConnecting(at: now) ? "Connecting to the Codex sidebar" : "Waiting for the project sidebar"
            return SidebarSnapshot(rows: [], status: status)
        }
        if now - lastCatalogRead >= 12 {
            catalog = ChatCatalog.read(from: ChatCatalog.directory)
            lastCatalogRead = now
        }
        let lookup = preferences.markers.isEmpty ? sidebar : sidebar.insetBy(dx: 0, dy: -sidebar.height)
        let viewport = counts?.targetKey == nil ? lookup : nil
        var nearby: [ProjectRow] = []
        var coveredRows = false
        let rows = ProjectRows.collect(from: nav, in: sidebar, counts: counts, catalog: catalog, preferences: preferences,
                                       nearby: { nearby.append($0) }, read: {
            AX.sidebarNode($0, inProject: $1, viewport: viewport, coordinates: coordinates)
        }, diagnoseHit: { control, row in
            var details = AX.hitSummary(control, in: app, row: row, clip: sidebar.intersection(row.hoverRegion),
                                        coordinates: coordinates)
            details["hostExposedAtStar"] = stack.exposes(hostWindow.id, at: row.starPoint, badgeOwners: self.badgeOwners)
            details["hostExposedAcrossStar"] = stack.exposes(hostWindow.id, throughout: row.badge, badgeOwners: self.badgeOwners)
            details["hostExposedAtRow"] = stack.exposes(hostWindow.id, at: row.hitPoint, badgeOwners: self.badgeOwners)
            return details
        }, resolveOverlap: { AX.identifiesOverlap($0, in: app, coordinates: coordinates) }) { _, row in
            let exposed = row.isExposed(in: stack, above: hostWindow, badgeOwners: badgeOwners)
            if !exposed { coveredRows = true }
            return exposed
        }
        let alignedRows: [ProjectRow]
        if let scroll {
            if scrollContext?.revision != scroll || scrollContext?.windowID != hostWindow.id {
                scrollContext = (scroll, hostWindow.id)
                scrollPositions = SidebarPositions()
            }
            alignedRows = scrollPositions.alignedRows(rows) {
                AX.positionHit(for: $0, in: app, coordinates: coordinates, catalog: catalog)
            }
            counts?.totals["positionsConfirmedAfterScroll"] = alignedRows.count
            counts?.totals["candidatesAfterScroll"] = rows.count
        } else {
            alignedRows = rows
        }
        let status: String
        if alignedRows.isEmpty {
            if !rows.isEmpty {
                status = "Waiting for the sidebar to finish scrolling"
            } else {
                status = coveredRows ? "Project chats are out of view" : "Expand a project to show eligible chats"
            }
        } else {
            status = "\(alignedRows.count) visible project \(alignedRows.count == 1 ? "chat" : "chats")"
        }
        let tracking = SidebarTracking(host: hostWindow, coordinates: coordinates, badgeOwners: badgeOwners, catalog: catalog)
        let visibleKeys = Set(rows.map(\.key))
        let unique = Dictionary(grouping: nearby, by: \.key).compactMap { key, matches in
            matches.count == 1 && !visibleKeys.contains(key) ? matches.first : nil
        }
        return SidebarSnapshot(rows: alignedRows, status: status, viewport: sidebar, tracking: tracking,
                               pendingPositions: alignedRows.count < rows.count, nearby: unique)
    }

}
