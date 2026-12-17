import AppKit
import SQLite3

// The fixture contains repeated chat titles, an unrelated link, an occluded
// chat, a collapsed project, and a second appearance of a chat in Pinned.
var checks = 0
func check(_ ok: @autoclosure () -> Bool, _ label: String) {
    guard ok() else { fputs("FAIL  \(label)\n", stderr); exit(1) }
    checks += 1
    print("PASS  \(label)")
}

var renderer = RendererAccessibility()
var rendererRequests: [RendererAccessibility.Attribute] = []
func requestChromium(_ attribute: RendererAccessibility.Attribute) -> AXError {
    rendererRequests.append(attribute)
    return attribute == .manual ? .attributeUnsupported : .success
}
renderer.connect(now: 10, enabled: { _ in false }, request: requestChromium)
renderer.connect(now: 10.8, enabled: { _ in false }, request: requestChromium)
check(rendererRequests == [.manual, .enhanced] && renderer.active == .enhanced &&
      renderer.isConnecting(at: 10.8) && !renderer.isConnecting(at: 13),
      "A replacement Chromium renderer gets one enhanced accessibility request and time to load")
var rendererReleases: [RendererAccessibility.Attribute] = []
renderer.disconnect { rendererReleases.append($0) }
renderer.disconnect { rendererReleases.append($0) }
check(rendererReleases == [.enhanced], "Disconnecting releases only the request acquired by the companion")
renderer.connect(now: 14, enabled: { $0 == .manual }, request: requestChromium)
renderer.disconnect { rendererReleases.append($0) }
check(rendererRequests == [.manual, .enhanced] && rendererReleases == [.enhanced],
      "A renderer already enabled by another client is observed without a new request")
rendererRequests.removeAll()
func requestElectron(_ attribute: RendererAccessibility.Attribute) -> AXError {
    rendererRequests.append(attribute)
    return rendererRequests.count == 1 ? .cannotComplete : .success
}
renderer.connect(now: 20, enabled: { _ in false }, request: requestElectron)
renderer.connect(now: 21, enabled: { _ in false }, request: requestElectron)
renderer.connect(now: 23, enabled: { _ in false }, request: requestElectron)
check(rendererRequests == [.manual, .manual] && renderer.active == .manual,
      "A briefly unavailable Electron renderer reconnects with its original request")
renderer.disconnect { rendererReleases.append($0) }
check(rendererReleases == [.enhanced, .manual], "Restarting resets detection for the next desktop process")
rendererRequests.removeAll()
func requestUnavailable(_ attribute: RendererAccessibility.Attribute) -> AXError {
    rendererRequests.append(attribute)
    return .attributeUnsupported
}
renderer.connect(now: 30, enabled: { _ in false }, request: requestUnavailable)
renderer.connect(now: 60, enabled: { _ in false }, request: requestUnavailable)
check(rendererRequests == [.manual, .enhanced] && renderer.active == nil && !renderer.isConnecting(at: 60),
      "A standard accessibility tree can still be read when both optional requests are unsupported")

let uuidA = "00000000-0000-4000-8000-000000000001"
let uuidB = "00000000-0000-4000-8000-000000000002"
let base = "app://-/local/"
func key(_ url: String) -> String? { ChatIdentity.key(for: URL(string: url)!) }
let keyA = key(base + uuidA)!
let keyB = key(base + uuidB)!
check(keyA.count == 64 && keyA != keyB, "Stable and distinct chat keys")
check(key("app://-/index.html#/local/" + uuidA) == keyA, "Hash-router and path links identify the same chat")
check(key(base + uuidA + "?surface=code-review") == keyA, "A view parameter does not split a chat")
check(key(base + uuidA + "?hostId=another") != keyA, "Host-specific chats remain distinct")
check(key("app://-/c/" + uuidA) != keyA, "Route kinds remain distinct")
check(key("https://chatgpt.com/g/g-p-sample/c/" + uuidA) == key("https://chatgpt.com/c/" + uuidA),
      "A project URL and plain URL agree for a ChatGPT chat")
check(key("app://-/settings") == nil && key(base + "not-a-chat") == nil, "Unrelated links are ineligible")

let suite = "org.codexprojectstars.tests." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let store = StarStore(defaults: defaults)
store.set(.gold, for: keyA)
store.set(.blue, for: keyB)
store.set(.violet, for: keyA)
let restored = StarStore(defaults: defaults)
check(restored.marks == [keyA: .violet, keyB: .blue], "Separate colors survive a fresh store")
restored.set(nil, for: keyA)
check(StarStore(defaults: defaults).marks == [keyB: .blue], "Removing one star preserves the other")

let sidebar = CGRect(x: 0, y: 50, width: 250, height: 230)
let oldWindow = CGRect(x: 0, y: 29, width: 1440, height: 903)
let oldSidebar = CGRect(x: 57, y: 80, width: 262, height: 852)
let reportedRows = (0..<22).map { index in
    CGRect(x: 101, y: 155 + index * 34, width: 198, height: 23)
}
func rowHit(at point: CGPoint, offset: CGSize) -> CGRect? {
    reportedRows.first { $0.offsetBy(dx: offset.width, dy: offset.height).contains(point) }
}
let movedWindow = oldWindow.offsetBy(dx: 0, dy: 175)
let movedOffset = CGSize(width: 0, height: 175)
let aligned = SidebarCoordinates.resolve(window: movedWindow, sidebar: oldSidebar, renderer: oldWindow) {
    rowHit(at: $0, offset: movedOffset)
}
check(aligned?.offset == movedOffset, "A 175-point window move is corrected while Chromium still reports the old frame")
let misplacedRow = CGRect(x: 101, y: 459, width: 198, height: 23)
let correctedRow = aligned!.screenFrame(misplacedRow)
check(SidebarGeometry.badge(for: correctedRow, in: aligned!.screenFrame(oldSidebar), size: .medium) ==
      CGRect(x: 71, y: 638, width: 16, height: 16),
      "The corrected star sits in the moved row's left gutter")
let secondaryOffset = CGSize(width: -1600, height: -42)
let secondaryWindow = oldWindow.offsetBy(dx: secondaryOffset.width, dy: secondaryOffset.height)
check(SidebarCoordinates.resolve(window: secondaryWindow, sidebar: oldSidebar, renderer: oldWindow) {
    rowHit(at: $0, offset: secondaryOffset)
}?.offset == secondaryOffset, "Window coordinates realign across nonoverlapping displays on both axes")
check(SidebarCoordinates.resolve(window: oldWindow, sidebar: oldSidebar, renderer: oldWindow) {
    rowHit(at: $0, offset: .zero)
} == .screen, "Current sidebar coordinates are used without shifting them again")
check(SidebarCoordinates.resolve(window: movedWindow, sidebar: oldSidebar, renderer: movedWindow) {
    rowHit(at: $0, offset: movedOffset)
}?.offset == movedOffset, "Hit-tested row edges recover stale sidebar coordinates even when a wrapper has already moved")
check(SidebarCoordinates.resolve(window: movedWindow, sidebar: oldSidebar, renderer: oldWindow) { _ in nil }?.offset == movedOffset,
      "A sidebar that still fills the old renderer window aligns even without compact accessibility hits")
let floatingSidebar = oldSidebar.insetBy(dx: 0, dy: 40)
check(SidebarCoordinates.resolve(window: movedWindow, sidebar: floatingSidebar, renderer: oldWindow) { _ in nil } == nil,
      "An unverified window offset does not draw markers over unrelated rows")
check(SidebarCoordinates.resolve(window: movedWindow, sidebar: oldSidebar, renderer: nil) { _ in nil } == nil,
      "Missing renderer evidence does not justify drawing in a sidebar extending beyond its native window")
check(SidebarCoordinates.resolve(window: oldWindow, sidebar: oldSidebar, renderer: oldWindow) { _ in nil } == .screen,
      "A generic accessibility group does not hide markers in an aligned window")

func rowRect(_ y: CGFloat) -> CGRect { CGRect(x: 36, y: y, width: 170, height: 24) }
func node(_ role: String, _ label: String = "", frame: CGRect? = nil, url: String? = nil,
          children: [Int] = []) -> SidebarNode<Int> {
    SidebarNode(role: role, label: label, frame: frame, url: url.flatMap(URL.init(string:)), children: children)
}
var tree = [
    0: node("AXGroup", frame: sidebar, children: [1, 3, 9, 10]),
    1: node("AXList", "Pinned", children: [2]),
    2: node("AXLink", "Notes", frame: rowRect(55), url: base + uuidA),
    3: node("AXList", "Chats in Field notes", children: [4, 5, 6, 7, 8]),
    4: node("AXLink", "Notes", frame: rowRect(100), url: base + uuidA),
    5: node("AXLink", "Notes", frame: rowRect(132), url: base + uuidB),
    6: node("AXLink", "Settings", frame: rowRect(164), url: "app://-/settings"),
    7: node("AXLink", "Covered chat", frame: rowRect(196), url: base + "00000000-0000-4000-8000-000000000003"),
    8: node("AXLink", "Outside the viewport", frame: rowRect(300), url: base + uuidA),
    9: node("AXList", "Chats in Empty folder"),
    10: node("AXList", "Recent chats", children: [11]),
    11: node("AXLink", "Notes", frame: rowRect(228), url: base + uuidA)
]
func collect() -> [ProjectRow] {
    ProjectRows.collect(from: 0, in: sidebar, read: { id, _ in tree[id] }, visible: { id, _ in id != 7 })
}
let rows = collect()
check(rows.map(\.key) == [keyA, keyB], "Only visible project rows qualify, in their original order")
check(rows.map(\.link) == [rowRect(100), rowRect(132)], "Pinned and recent duplicates never receive a badge")
check(rows.allSatisfy { $0.badge.maxX <= $0.link.minX && sidebar.contains($0.badge) },
      "Stars fit in the project's left gutter")
check(rows.allSatisfy { $0.hoverRegion.contains($0.badge) &&
    $0.hoverRegion.contains(CGPoint(x: $0.link.minX + 28, y: $0.link.midY)) &&
    $0.hoverRegion.contains(CGPoint(x: $0.link.maxX - 4, y: $0.link.midY)) &&
    !$0.hoverRegion.contains(CGPoint(x: $0.link.midX, y: $0.link.maxY + 8)) },
      "The whole chat row reveals its left star without spilling into adjacent rows")
var sidebarMotion = SidebarScrollMotion()
let sidebarPointer = CGPoint(x: 60, y: 100)
let contentPointer = CGPoint(x: 400, y: 100)
check(!sidebarMotion.wheel(dx: 0, dy: 0, point: sidebarPointer, viewport: sidebar, phase: [], momentum: []) &&
      !sidebarMotion.wheel(dx: 0, dy: 8, point: contentPointer, viewport: sidebar, phase: [], momentum: []) &&
      sidebarMotion.wheel(dx: 0, dy: 8, point: sidebarPointer, viewport: sidebar, phase: [], momentum: []),
      "Only wheel motion over the sidebar clears its controls")
check(sidebarMotion.wheel(dx: 0, dy: 5, point: sidebarPointer, viewport: sidebar, phase: .began, momentum: []) &&
      sidebarMotion.wheel(dx: 0, dy: 4, point: contentPointer, viewport: sidebar, phase: .changed, momentum: []) &&
      sidebarMotion.wheel(dx: 0, dy: 3, point: contentPointer, viewport: sidebar, phase: [], momentum: .began) &&
      !sidebarMotion.wheel(dx: 0, dy: 0, point: contentPointer, viewport: sidebar, phase: [], momentum: .ended),
      "A sidebar gesture and its momentum continue after the pointer leaves the sidebar")
check(!sidebarMotion.wheel(dx: 0, dy: 5, point: contentPointer, viewport: sidebar, phase: .began, momentum: []) &&
      !sidebarMotion.wheel(dx: 0, dy: 3, point: sidebarPointer, viewport: sidebar, phase: [], momentum: .began),
      "Momentum from scrolling chat messages leaves sidebar markers visible")
let scrollbarPointer = CGPoint(x: sidebar.maxX - 5, y: sidebar.midY)
check(!sidebarMotion.mouse(.leftMouseDown, point: scrollbarPointer, viewport: sidebar) &&
      sidebarMotion.mouse(.leftMouseDragged, point: contentPointer, viewport: sidebar) && sidebarMotion.draggingScrollbar &&
      sidebarMotion.mouse(.leftMouseUp, point: contentPointer, viewport: sidebar) && !sidebarMotion.draggingScrollbar,
      "Dragging the sidebar scrollbar suppresses markers until release even outside the track")
check(!sidebarMotion.mouse(.leftMouseDown, point: sidebarPointer, viewport: sidebar) &&
      !sidebarMotion.mouse(.leftMouseDragged, point: scrollbarPointer, viewport: sidebar),
      "A drag that starts on a chat title is independent of the scrollbar")
_ = sidebarMotion.mouse(.leftMouseDown, point: scrollbarPointer, viewport: sidebar)
_ = sidebarMotion.mouse(.leftMouseDragged, point: sidebarPointer, viewport: sidebar)
sidebarMotion.reconcileDrag(leftButtonDown: true)
check(sidebarMotion.draggingScrollbar, "A held scrollbar keeps tracking the gesture")
sidebarMotion.reconcileDrag(leftButtonDown: false)
check(!sidebarMotion.draggingScrollbar, "A missing mouse-up cannot leave markers suspended")
let originalMarker = CGRect(x: 14, y: 322, width: 16, height: 16)
var cadence = TrackpadTiming()
check(cadence.lead(delta: -8, timestamp: 1, now: 1.002, refreshRate: 120) == 0,
      "The first trackpad event uses its exact displacement")
let lead = cadence.lead(delta: -8, timestamp: 1.01, now: 1.012, refreshRate: 120)
check(lead < 0 && lead >= -4, "A steady gesture gets at most half a frame of movement at 120 Hz")
check(cadence.lead(delta: 6, timestamp: 1.02, now: 1.021, refreshRate: 120) == 0,
      "A direction reversal cancels the previous velocity immediately")
check(cadence.lead(delta: 400, timestamp: 1.03, now: 1.031, refreshRate: 60) <= 5 &&
      cadence.lead(delta: 400, timestamp: 1.04, now: 1.044, refreshRate: 60) == 5,
      "Fast trackpad input cannot move the presentation more than five points ahead")
check(cadence.lead(delta: 4, timestamp: 1.18, now: 1.181, refreshRate: 60) == 0 &&
      cadence.lead(delta: 4, timestamp: 1.19, now: 1.28, refreshRate: 60) == 0,
      "A pause or an old event discards the estimate")
let motionBounds = CGRect(x: 0, y: 320, width: 250, height: 80)
let sampleMovement = MarkerMotion(frame: originalMarker)
check(sampleMovement.presentationFrame(lead: -5, in: motionBounds) == originalMarker &&
      sampleMovement.presentationFrame(lead: 3, in: motionBounds) == originalMarker.offsetBy(dx: 0, dy: 3) &&
      sampleMovement.frame == originalMarker,
      "Visual compensation cannot hide a row at the edge or change its recorded position")
var motion = MarkerMotion(frame: originalMarker)
motion.advance(by: -7.25, now: 1)
check(motion.frame == originalMarker.offsetBy(dx: 0, dy: -7.25),
      "The first precise trackpad event moves the marker without an accessibility read")
motion.advance(by: -2.75, now: 1.01)
motion.receive(.measured(originalMarker), sampledAt: 1.005)
check(motion.frame.minY == 312, "Late position reads cannot rewind newer trackpad movement")
motion.receive(.measured(originalMarker.offsetBy(dx: 0, dy: -9)), sampledAt: 1.02)
check(motion.frame.minY == 312, "A lagging accessibility update leaves precise movement uninterrupted")
motion.receive(.measured(originalMarker.offsetBy(dx: 0, dy: -9)), sampledAt: 1.06)
check(motion.frame.minY == 313, "A settled marker snaps to the measured row after momentum")
for i in 0..<12 {
    motion.advance(by: -2, now: 1.07 + Double(i) * 0.01)
    motion.receive(.measured(originalMarker.offsetBy(dx: 0, dy: -9)), sampledAt: 1.071 + Double(i) * 0.01)
}
check(motion.frame.minY == 313, "Momentum against a stationary list edge cannot keep pushing markers")
motion.advance(by: 4, now: 1.2)
check(motion.frame.minY == 317, "Reversing direction at a scroll limit takes effect immediately")
var wheelMotion = MarkerMotion(frame: originalMarker)
wheelMotion.receive(.measured(originalMarker.offsetBy(dx: 0, dy: 34)), sampledAt: 1)
check(wheelMotion.frame.minY == 356, "Coarse wheels and scrollbar drags follow the measured row")
var transient = MarkerMotion(frame: originalMarker)
transient.advance(by: 0.5, now: 2)
transient.receive(.unavailable, sampledAt: 2.01)
transient.advance(by: 0.5, now: 2.02)
check(transient.visible && transient.frame.minY == 323, "A single missing control does not interrupt precise scrolling")
transient.receive(.unavailable, sampledAt: 2.13)
check(!transient.visible, "An unverified marker cannot linger after input stops")
transient.receive(.measured(originalMarker), sampledAt: 2.14)
check(transient.visible && transient.frame == originalMarker, "A recovered control reuses the same marker")
transient.advance(by: -5, now: 2.15)
transient.receive(.hidden, sampledAt: 2.16)
check(!transient.visible, "Explicit clipping or an identity conflict hides a marker immediately")
var scroll = node("AXScrollArea", frame: CGRect(x: 0, y: 130, width: 250, height: 70), children: [3])
scroll.clipsChildren = true
tree[12] = scroll
let clippedRows = ProjectRows.collect(from: 12, in: sidebar, read: { id, _ in tree[id] }, visible: { _, _ in true })
check(clippedRows.map(\.key).contains(keyB) && !clippedRows.map(\.key).contains(keyA),
      "A project scroller clips its offscreen chat and its star")
var fadedScroll = node("AXGroup", frame: scroll.frame, children: [3])
fadedScroll.clipsChildren = ProjectRows.clipsChildren(role: "AXGroup", classes: ["vertical-scroll-fade-mask"])
tree[12] = fadedScroll
let fadedRows = ProjectRows.collect(from: 12, in: sidebar, read: { id, _ in tree[id] }, visible: { _, _ in true })
check(fadedRows.map(\.key) == [keyB], "The new sidebar's fade viewport clips offscreen markers when exposed as a group")
let bufferedTree = [
    0: node("AXGroup", frame: sidebar, children: [1, 2]),
    1: node("AXList", "Chats in Field notes", frame: CGRect(x: 0, y: 290, width: 250, height: 80), children: [3, 4]),
    2: node("AXList", "Pinned", children: [5]),
    3: node("AXLink", "Saved", frame: rowRect(300), url: base + uuidA),
    4: node("AXLink", "Plain", frame: rowRect(334), url: base + uuidB),
    5: node("AXLink", "Pinned", frame: rowRect(66), url: base + uuidA)
]
var bufferedMarks = MarkerPreferences()
bufferedMarks.markers[keyA] = MarkerOverrides(color: .blue)
var nearby: [ProjectRow] = []
let onScreen = ProjectRows.collect(from: 0, in: sidebar, preferences: bufferedMarks, nearby: { nearby.append($0) },
                                   read: { id, _ in bufferedTree[id] }, visible: { _, _ in true })
check(onScreen.isEmpty && nearby.map(\.key) == [keyA] && nearby[0].scrollViewport == sidebar,
      "Only the marked project chat just beyond the viewport is prepared and it stays outside click targets")
var entering = MarkerMotion(frame: nearby[0].badge)
entering.advance(by: -48, now: 1)
check(sidebar.contains(entering.frame) && entering.frame.midY == rowRect(252).midY,
      "An incoming marker can join its chat on the same scroll event before the next scan")

var collapsedMount = node("AXList", "Chats in Field notes", frame: CGRect(x: 0, y: 98, width: 250, height: 4), children: [4, 5])
collapsedMount.expanded = false
tree[13] = collapsedMount
check(ProjectRows.collect(from: 13, in: sidebar, read: { id, _ in tree[id] }, visible: { _, _ in true }).isEmpty,
      "Collapsed projects hide markers while their rows remain mounted")
var visibleList = node("AXList", "Chats in Field notes", frame: sidebar, children: [4, 5])
visibleList.expanded = false
tree[13] = visibleList
let visibleMount = ProjectRows.collect(from: 13, in: sidebar, read: { id, _ in tree[id] }, visible: { _, _ in true })
check(visibleMount.map(\.key) == [keyA, keyB], "Visible project rows keep their markers when Chromium reports AXExpanded as false")

let roomyRow = tree[4]
tree[4] = node("AXLink", "Notes", frame: CGRect(x: 9, y: 100, width: 170, height: 24), url: base + uuidA)
check(collect().first?.badge.width == 9 && collect().first?.badge.maxX == 9,
      "Markers shrink to the available gutter in a compact sidebar")
tree[4] = node("AXLink", "Notes", frame: CGRect(x: 6, y: 100, width: 170, height: 24), url: base + uuidA)
check(collect().map(\.key) == [keyB], "A gutter too narrow for the marker leaves the chat title clear")
tree[4] = roomyRow

tree[4] = node("AXLink", "Renamed chat", frame: rowRect(108), url: base + uuidA)
check(collect().first?.key == keyA && collect().first?.link == rowRect(108),
      "Renaming and moving a row preserve its star identity")
tree[3] = node("AXList", "Chats in Field notes")
check(collect().isEmpty, "Collapsing a project removes its visible star controls")
let catalogDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: catalogDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: catalogDir) }
var db: OpaquePointer?
let fixtureDB = catalogDir.appendingPathComponent("state_5.sqlite")
check(sqlite3_open(fixtureDB.path, &db) == SQLITE_OK, "Creates isolated catalog fixture")
let sql = """
CREATE TABLE threads(id TEXT, name TEXT, title TEXT, cwd TEXT, archived INTEGER);
INSERT INTO threads VALUES ('\(uuidA)','Notes','Old notes','/fixture/a',0),
                           ('\(uuidB)','Notes','Notes','/fixture/b/subfolder',0),
                           ('00000000-0000-4000-8000-000000000003','Archived','Archived','/fixture/a',1);
"""
check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "Constructs a pre-project-ID database")
sqlite3_close(db)
let metadata: [String: Any] = ["local-projects": [
    "a": ["name": "Field notes", "rootPaths": ["/fixture/a"]],
    "b": ["name": "Another project", "rootPaths": ["/fixture/b"]]
], "thread-project-assignments": [uuidA: ["projectId": "a"]]]
try JSONSerialization.data(withJSONObject: metadata).write(to: catalogDir.appendingPathComponent(".codex-global-state.json"))
var catalog = ChatCatalog.read(from: catalogDir)
check(catalog.match(project: "Field notes", labels: ["Notes"]) == keyA &&
      catalog.match(project: "Another project", labels: ["Notes"]) == keyB,
      "Buttons with identical titles in different projects resolve to the correct IDs")
check(catalog.match(project: "Field notes", labels: ["Archived"]) == nil, "Archived catalog entries are excluded")
check(catalog.match(project: "Field notes", labels: ["Notes, Unread"]) == keyA,
      "A decorated accessibility label resolves through an exact title component")
tree[3] = node("AXList", "Chats in Field notes", children: [4])
tree[4] = node("AXButton", "Notes", frame: rowRect(100))
let buttonRows = ProjectRows.collect(from: 0, in: sidebar, catalog: catalog, read: { id, _ in tree[id] },
                                     visible: { _, _ in true })
check(buttonRows.map(\.key) == [keyA] && buttonRows.first?.listName == "Chats in Field notes",
      "A native project-row button works without a URL")

// Attached chats can inherit the parent title in both threads and the
// session index. Only the parent has a project button in this fixture.
let attachedA = "00000000-0000-4000-8000-000000000004"
let attachedB = "00000000-0000-4000-8000-000000000005"
let attachmentsSQL = """
ALTER TABLE threads ADD COLUMN attached_thread_parent_id TEXT;
INSERT INTO threads VALUES ('\(attachedA)','Notes','','/fixture/a',0,'\(uuidA)'),
                           ('\(attachedB)','Notes','','/fixture/a',0,'\(uuidA)');
"""
check(sqlite3_open(fixtureDB.path, &db) == SQLITE_OK && sqlite3_exec(db, attachmentsSQL, nil, nil, nil) == SQLITE_OK,
      "Creates two attached chats that share the project chat's title")
sqlite3_close(db)
let sessionIndex = """
{"id":"\(attachedA)","thread_name":"Notes"}
{"id":"\(attachedB)","thread_name":"Attached notes"}
"""
try sessionIndex.write(to: catalogDir.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)
let attachedCatalog = ChatCatalog.read(from: catalogDir)
check(attachedCatalog.match(project: "Field notes", labels: ["Notes"]) == keyA &&
      attachedCatalog.match(project: "Another project", labels: ["Notes"]) == keyB,
      "Attached chats with inherited names leave both projects' parent buttons identifiable")
check(attachedCatalog.match(project: "Field notes", labels: ["Attached notes"]) == nil,
      "The session index cannot reintroduce a child as a project button")
check(attachedCatalog.displayTitles[key(base + attachedA)!] == "Notes" &&
      node("AXLink", "Notes", url: base + attachedA).chatKey(in: "Chats in Field notes", catalog: attachedCatalog) == key(base + attachedA),
      "An explicit attached chat ID retains its own title and identity")
let unmarkedRows = ProjectRows.collect(from: 0, in: sidebar, catalog: attachedCatalog,
    read: { id, _ in tree[id] }, visible: { _, _ in true })
check(unmarkedRows.map(\.key) == [keyA] && unmarkedRows.first?.hoverRegion.contains(buttonRows[0].starPoint) == true,
      "An unmarked parent still has a hover control when two attached chats share its name")
let savedStyle = MarkerOverrides(shape: .heart, size: .regular, color: .blue)
let restoredRows = ProjectRows.collect(from: 0, in: sidebar, catalog: attachedCatalog,
    preferences: MarkerPreferences(markers: [keyA: savedStyle]), read: { id, _ in tree[id] }, visible: { _, _ in true })
check(restoredRows.map(\.key) == [keyA] && restoredRows.first?.style == savedStyle.resolved(using: MarkerStyle()),
      "A saved parent marker keeps its appearance when attached chats are added")
check(restoredRows.first?.movingBadge(for: tree[4]!, catalog: attachedCatalog) == restoredRows.first?.badge,
      "A parent with attached chats stays identifiable during scroll tracking")
let detachSQL = "UPDATE threads SET attached_thread_parent_id = NULL WHERE id = '\(attachedA)'"
check(sqlite3_open(fixtureDB.path, &db) == SQLITE_OK && sqlite3_exec(db, detachSQL, nil, nil, nil) == SQLITE_OK,
      "Converts an attached chat to a separate project chat with the same title")
sqlite3_close(db)
check(ChatCatalog.read(from: catalogDir).match(project: "Field notes", labels: ["Notes"]) == nil,
      "Two separate same-title project chats still require a direct ID")

let titleRow = CGRect(x: 44, y: 98, width: 187, height: 22)
let titleText = CGRect(x: 44, y: 100, width: 175, height: 18)
let primaryPoint = CGPoint(x: titleRow.midX, y: titleRow.midY)
func titleHit(_ name: String, rect: CGRect = titleText, sameList: Bool = true) -> ProjectTitleHit {
    ProjectTitleHit(row: titleRow, text: rect, point: primaryPoint, sameList: sameList,
                    expected: ["Notes", "Old notes"], actual: [name])
}
check(titleHit("Notes").accepted, "A visible title sibling counts as a hit on its own chat")
let actionRow = CGRect(x: titleRow.minX, y: titleRow.minY, width: 125, height: titleRow.height)
let actionPoint = CGPoint(x: actionRow.midX, y: actionRow.midY)
func hitWithActions(_ title: String, sameList: Bool = true) -> ProjectTitleHit {
    ProjectTitleHit(row: actionRow, text: titleText, point: actionPoint,
                    sameList: sameList, expected: ["Notes"], actual: [title])
}
check(hitWithActions("Notes").accepted, "A 175-point title stays visible over its 125-point hover button")
check(!hitWithActions("Unrelated").accepted && !hitWithActions("Notes", sameList: false).accepted,
      "A narrower button still requires the correct title and project")
check(!titleHit("A different chat").accepted, "Coincident readable text for another chat is rejected")
check(!titleHit("Notes", sameList: false).accepted, "A matching title in another project cannot win a hit")
check(!titleHit("Notes", rect: titleText.offsetBy(dx: 0, dy: 22)).accepted, "A neighboring line cannot validate this chat")
check(titleHit("").accepted && !titleHit("", rect: titleText.insetBy(dx: 20, dy: 0)).accepted,
      "Unlabelled text must tightly fit the same leading title area")
check(SidebarGeometry.hitPoints(in: titleRow).contains { titleRow.contains($0) && !titleText.contains($0) },
      "The hit test also samples the button outside its overlaid text")
tree[4] = node("AXButton", "Notes, Unread", frame: titleRow)
let siblings = ProjectRows.collect(from: 0, in: sidebar, catalog: catalog, read: { id, _ in tree[id] }) { id, row in
    id == 4 && ProjectTitleHit(row: row.link, text: titleText, point: row.hitPoint, sameList: true,
                               expected: row.expectedTitles, actual: ["Notes"]).accepted
}
check(siblings.map(\.key) == [keyA], "The project traversal resolves a decorated button through its sibling title")
var decorated = node("AXButton", "Notes", frame: titleRow)
decorated.textFrames = [("5m", CGRect(x: 174, y: 100, width: 20, height: 18)), ("Notes", titleText)]
tree[4] = decorated
let decoratedRows = ProjectRows.collect(from: 0, in: sidebar, catalog: catalog, read: { id, _ in tree[id] },
                                        visible: { _, _ in true })
check(decoratedRows.first?.badge == siblings.first?.badge,
      "A timestamp exposed before the title does not pull the marker across the row")
var hoverPasses = 0
let trailingPointer = CGPoint(x: titleRow.maxX - 4, y: titleRow.midY)
for frame in [titleRow, actionRow, titleRow, actionRow, titleRow, actionRow] {
    tree[4] = node("AXButton", "Notes", frame: frame)
    let scanned = ProjectRows.collect(from: 0, in: sidebar, catalog: catalog, read: { id, _ in tree[id] }) { id, row in
        id == 4 && ProjectTitleHit(row: row.link, text: titleText, point: row.hitPoint, sameList: true,
                                   expected: row.expectedTitles, actual: ["Notes"]).accepted
    }
    if let result = scanned.first, result.key == keyA, result.badge == siblings.first?.badge,
       result.hoverRegion.contains(trailingPointer) && result.hoverRegion.contains(result.badge) { hoverPasses += 1 }
}
check(hoverPasses == 6, "The same star stays anchored and reachable across alternating normal and hover widths")

let desktop = DesktopWindow(id: 100, pid: 10, layer: 0, frame: CGRect(x: 0, y: 0, width: 1440, height: 903))
let slot = SidebarGeometry.badge(for: actionRow, in: sidebar)!
check(slot == CGRect(x: 16, y: 103, width: 12, height: 12) && slot.maxX < actionRow.minX,
      "The 12-point star stays centered in the existing indentation")
let shortIndent = CGRect(x: 28, y: 90, width: 120, height: 30)
let shallowClip = CGRect(x: 0, y: 96, width: 250, height: 20)
check(SidebarGeometry.badge(for: shortIndent, in: sidebar, clip: shallowClip) ==
      CGRect(x: 8, y: 99, width: 12, height: 12),
      "A narrower indentation keeps the complete star centered in the visible row")
check(SidebarGeometry.badge(for: actionRow.offsetBy(dx: 30, dy: 22), in: sidebar)!.minY > slot.maxY &&
      !slot.contains(CGPoint(x: actionRow.minX + 1, y: actionRow.midY)),
      "Neighboring row and title clicks stay outside the star")
let badgeWindow = DesktopWindow(id: 101, pid: 11, layer: DesktopWindow.markerLevel.rawValue, frame: sidebar)
let exposed = WindowStack(windows: [badgeWindow, desktop])
let center = CGPoint(x: slot.midX, y: slot.midY)
let repositioned = DesktopWindow(id: desktop.id, pid: desktop.pid, layer: desktop.layer,
                                 frame: desktop.frame.offsetBy(dx: 0, dy: 175))
check(exposed.stillContains(desktop) && !WindowStack(windows: [repositioned]).stillContains(desktop),
      "Cached marker geometry expires when the same native window moves")
check(exposed.hostWindow(pid: 10, bounds: desktop.frame.offsetBy(dx: 0.5, dy: -0.5))?.id == desktop.id &&
      exposed.hostWindow(pid: 11, bounds: desktop.frame) == nil &&
      exposed.hostWindow(pid: 10, bounds: desktop.frame.offsetBy(dx: 50, dy: 0)) == nil,
      "Window matching checks the host PID, regular window level and screen geometry")
check(exposed.exposes(desktop.id, at: center, badgeOwners: [11]) &&
      !exposed.exposes(desktop.id, at: center, badgeOwners: []) &&
      !exposed.exposes(desktop.id, at: CGPoint(x: -1, y: 0), badgeOwners: [11]),
      "Only the companion's marker column is transparent to the host visibility check")
for (pid, label) in [(pid_t(10), "Another window from Codex"), (pid_t(11), "The companion sample"), (pid_t(12), "Another app")] {
    let covering = DesktopWindow(id: 102, pid: pid, layer: 0, frame: sidebar)
    let stack = WindowStack(windows: [badgeWindow, covering, desktop])
    check(!stack.exposes(desktop.id, at: center, badgeOwners: [11]),
          "\(label) covering the row blocks both display and selection")
}

func mountedRows(_ controls: [Int: SidebarNode<Int>], project: String = "Field notes", listFrame: CGRect = sidebar,
                 stack: WindowStack = exposed, sampledRole: String = "AXGroup", trace: ScanCounts? = nil,
                 preferences: MarkerPreferences = MarkerPreferences(),
                 resolve: ((ProjectRow) -> Bool)? = nil) -> SidebarSnapshot {
    var mount = controls
    mount[0] = node("AXGroup", frame: sidebar, children: [1])
    mount[1] = node("AXList", "Chats in " + project, frame: listFrame, children: controls.keys.sorted())
    let found = ProjectRows.collect(from: 0, in: sidebar, counts: trace, catalog: catalog, preferences: preferences, read: { id, _ in mount[id] },
        diagnoseHit: { _, _ in ["role": sampledRole] }, resolveOverlap: resolve) { _, row in
        row.isExposed(in: stack, above: desktop, badgeOwners: [11])
    }
    return SidebarSnapshot(rows: found, status: "")
}
let editable = mountedRows([4: node("AXButton", "Notes", frame: titleRow)]).rows[0]
// A floating Codex surface can fill a display while clicks go directly
// through to the regular window underneath it.
let screenOverlay = DesktopWindow(id: 103, pid: desktop.pid, layer: NSWindow.Level.floating.rawValue,
                                  frame: CGRect(x: 0, y: 0, width: 1440, height: 930), spansDisplay: true)
let overlayStack = [badgeWindow, screenOverlay, desktop]
let passing = WindowStack(windows: overlayStack) { _, _ in desktop.id }
let overlayRows = mountedRows([4: node("AXButton", "Notes", frame: titleRow)], stack: passing)
check(overlayRows.stillContains(editable, at: editable.starPoint) &&
      overlayRows.rows.first?.hoverRegion.contains(editable.hitPoint) == true,
      "A pass-through Codex overlay preserves the project marker and hover control")
let underMarker = WindowStack(windows: overlayStack) { point, below in
    if below == 0 && slot.contains(point) { return badgeWindow.id }
    return below == 0 || below == badgeWindow.id ? desktop.id : 0
}
check(underMarker.exposes(desktop.id, throughout: slot, badgeOwners: [11]) &&
      underMarker.exposes(desktop.id, at: center, badgeOwners: [11]),
      "An existing marker checks the click destination below its own column")
let blocking = WindowStack(windows: overlayStack) { _, below in below == 0 ? badgeWindow.id : screenOverlay.id }
check(!blocking.exposes(desktop.id, at: center, badgeOwners: [11]) &&
      !blocking.exposes(desktop.id, throughout: slot, badgeOwners: [11]),
      "A Codex overlay that accepts clicks below the marker blocks it")
let edgeCovered = WindowStack(windows: overlayStack) { point, _ in
    point.x > slot.maxX - 1 && point.y < slot.minY + 1 ? screenOverlay.id : desktop.id
}
check(edgeCovered.exposes(desktop.id, at: center, badgeOwners: [11]) &&
      !edgeCovered.exposes(desktop.id, throughout: slot, badgeOwners: [11]),
      "A covered corner blocks the marker even when its center is clear")
let titleCovered = WindowStack(windows: overlayStack) { point, _ in titleRow.contains(point) ? screenOverlay.id : desktop.id }
check(mountedRows([4: node("AXButton", "Notes", frame: titleRow)], stack: titleCovered).rows.isEmpty,
      "An interactive overlay covering only the title prevents a misplaced marker")
check(!WindowStack(windows: overlayStack).exposes(desktop.id, at: center, badgeOwners: [11]) &&
      !WindowStack(windows: overlayStack, hitWindow: { _, _ in 0 }).exposes(desktop.id, at: center, badgeOwners: [11]),
      "Missing window evidence cannot certify a transparent overlay")
let otherOverlay = DesktopWindow(id: 104, pid: 12, layer: screenOverlay.layer, frame: screenOverlay.frame, spansDisplay: true)
let smallPanel = DesktopWindow(id: 105, pid: desktop.pid, layer: screenOverlay.layer, frame: sidebar)
let regularCover = DesktopWindow(id: 106, pid: desktop.pid, layer: 0, frame: screenOverlay.frame, spansDisplay: true)
for window in [otherOverlay, smallPanel, regularCover] {
    let stack = WindowStack(windows: [window, desktop]) { _, _ in desktop.id }
    check(!stack.exposes(desktop.id, at: center, badgeOwners: [11]),
          "A different app, smaller panel or regular Codex window still obscures the sidebar (\(window.id))")
}
let layered = WindowStack(windows: [badgeWindow, screenOverlay, smallPanel, desktop]) { _, _ in desktop.id }
check(!layered.exposes(desktop.id, throughout: slot, badgeOwners: [11]),
      "A transparent surface never hides an intervening panel from the visibility check")
var ordinaryHits = 0
let ordinaryStack = WindowStack(windows: [badgeWindow, desktop]) { _, _ in ordinaryHits += 1; return 0 }
check(ordinaryStack.exposes(desktop.id, throughout: slot, badgeOwners: [11]) && ordinaryHits == 0,
      "Ordinary unobstructed windows need no native hit queries")
var scrolledPositions = SidebarPositions()
check(scrolledPositions.alignedRows([editable]) { _ in .unknown }.isEmpty,
      "A scroll cannot restore a marker from an unconfirmed row rectangle")
check(scrolledPositions.alignedRows([editable]) { _ in .unknown }.map(\.key) == [editable.key],
      "Two stable reads restore a visible marker even when every point reports the whole window")
check(scrolledPositions.alignedRows([editable]) { _ in .match }.map(\.key) == [editable.key] &&
      scrolledPositions.alignedRows([editable]) { _ in .unknown }.map(\.key) == [editable.key],
      "A confirmed marker stays visible if a later hit only reports a generic group")
let movedAfterScroll = mountedRows([4: node("AXButton", "Notes", frame: titleRow.offsetBy(dx: 0, dy: 30))]).rows[0]
check(scrolledPositions.alignedRows([movedAfterScroll]) { _ in .unknown }.isEmpty &&
      scrolledPositions.alignedRows([movedAfterScroll]) { _ in .match }.first?.badge == movedAfterScroll.badge,
      "A project row that moves requires a fresh confirmation at its new position")
check(scrolledPositions.alignedRows([movedAfterScroll]) { _ in .conflict }.isEmpty &&
      scrolledPositions.alignedRows([movedAfterScroll]) { _ in .conflict }.isEmpty &&
      scrolledPositions.alignedRows([movedAfterScroll]) { _ in .unknown }.isEmpty,
      "Repeated coordinates cannot override evidence of a different chat under the marker")
_ = scrolledPositions.alignedRows([]) { _ in .match }
check(scrolledPositions.alignedRows([movedAfterScroll]) { _ in .unknown }.isEmpty,
      "Scrolling out of view and back requires a new position check")
scrolledPositions = SidebarPositions()
check(scrolledPositions.alignedRows([movedAfterScroll]) { _ in .unknown }.isEmpty,
      "A subsequent scroll expires confirmations from the previous gesture")
let batch = mountedRows(Dictionary(uniqueKeysWithValues: (0..<5).map { index in
    let url = base + String(format: "00000000-0000-4000-8000-%012d", 10 + index)
    return (index + 4, node("AXLink", "Scroll test", frame: rowRect(62 + 34 * CGFloat(index)), url: url))
})).rows
let initialBatch = scrolledPositions.alignedRows(batch) { $0.key == batch.first?.key ? .match : .unknown }
let settledBatch = scrolledPositions.alignedRows(batch) { _ in .unknown }
check(batch.count == 5 && initialBatch.count == 1 && settledBatch.map(\.key) == batch.map(\.key),
      "Every row returns when macOS can directly identify only one chat after scrolling")
let scrollingRow = mountedRows([4: node("AXButton", "Notes", frame: titleRow)], listFrame: titleRow).rows[0]
let shiftedControl = node("AXButton", "Notes", frame: titleRow.offsetBy(dx: 0, dy: 30))
check(scrollingRow.movingBadge(for: shiftedControl, catalog: catalog) == movedAfterScroll.badge,
      "A marked control follows its measured movement beyond the old project list bounds")
let offscreenControl = node("AXButton", "Notes", frame: titleRow.offsetBy(dx: 0, dy: 200))
check(scrollingRow.movingBadge(for: offscreenControl, catalog: catalog) == nil &&
      scrollingRow.movingBadge(for: node("AXLink", "Notes", frame: titleRow, url: base + uuidB), catalog: catalog) == nil,
      "A recycled or offscreen chat control loses the previous marker during motion")
var stableFrames = 0
var overlapQueries = 0
for index in 0..<32 {
    let frame = index.isMultiple(of: 2) ? actionRow : titleRow
    let role = ["AXGroup", "AXStaticText", "AXButton", "AXGroup"][index % 4]
    let trace = ScanCounts(targetKey: keyA)
    let scan = mountedRows([4 + index: node("AXButton", "Notes", frame: frame)], sampledRole: role, trace: trace) { _ in
        overlapQueries += 1
        return false
    }
    let hit = trace.target["hitTest"] as? [String: Any]
    if scan.rows.count == 1, scan.rows[0].badge == editable.badge, scan.stillContains(editable),
       hit?["role"] as? String == role { stableFrames += 1 }
}
check(stableFrames == 32 && overlapQueries == 0,
      "A remounted chat keeps its badge and click target while point hits alternate between title, button and whole window")
let otherRow = node("AXLink", "Notes", frame: actionRow, url: base + uuidB)
let sameRow = node("AXLink", "Notes", frame: actionRow, url: base + uuidA)
check(!mountedRows([4: otherRow]).stillContains(editable) &&
      !mountedRows([4: sameRow], project: "Another project").stillContains(editable) &&
      !mountedRows([4: node("AXButton", "Notes", frame: actionRow.offsetBy(dx: 0, dy: 12))]).stillContains(editable),
      "A replacement chat, changed project or scrolled position invalidates a pending click")
let clippedList = CGRect(x: sidebar.minX, y: actionRow.maxY + 1, width: sidebar.width, height: 48)
check(mountedRows([4: sameRow], listFrame: clippedList).rows.isEmpty,
      "A mounted chat outside its own project's visible bounds has no star")
let obscurer = DesktopWindow(id: 102, pid: 12, layer: 0, frame: slot)
let obscured = WindowStack(windows: [badgeWindow, obscurer, desktop])
check(!mountedRows([4: sameRow], stack: obscured).stillContains(editable),
      "Covering the left star alone invalidates the old click target")
let cornerCover = DesktopWindow(id: 103, pid: 12, layer: 0, frame: CGRect(x: slot.minX, y: slot.minY, width: 5, height: 5))
check(!mountedRows([4: sameRow], stack: WindowStack(windows: [badgeWindow, cornerCover, desktop])).stillContains(editable),
      "An obstruction covering part of the star blocks the control")
let shift = mountedRows([4: node("AXButton", "Notes", frame: actionRow.offsetBy(dx: 0, dy: 5))])
check(shift.stillContains(editable, at: CGPoint(x: slot.midX, y: slot.midY)) &&
      !shift.stillContains(editable, at: CGPoint(x: slot.midX, y: slot.minY + 2)) &&
      !mountedRows([4: sameRow]).stillContains(editable, at: CGPoint(x: slot.minX+1, y: slot.minY+1)) &&
      !shift.stillContains(editable, at: actionPoint),
      "A click must lie inside the star silhouette before and after a row moves")
check(mountedRows([4: sameRow, 5: otherRow]).rows.isEmpty &&
      mountedRows([4: sameRow, 5: otherRow], resolve: { _ in true }).rows.isEmpty,
      "Two different chats mounted at one position require a unique positive hit")
var queries: [String] = []
let unambiguous = mountedRows([4: sameRow, 5: otherRow]) { row in
    queries.append(row.key)
    return row.key == keyB
}
check(unambiguous.rows.map(\.key) == [keyB] && queries.sorted() == [keyA, keyB].sorted(),
      "Overlapping chats use one consistent hit result per candidate")

var streak = VisibilityStreak()
check(!streak.isSustained(onScreen: true, now: 0), "A cached panel cannot certify a new locate request")
streak.recordScan(foundTarget: true)
check(!streak.isSustained(onScreen: true, now: 1), "One painted frame cannot certify visibility")
for _ in 0..<3 { streak.recordScan(foundTarget: true) }
check(!streak.isSustained(onScreen: true, now: 6.1), "Elapsed time cannot substitute for five fresh scans")
streak.recordScan(foundTarget: true)
check(streak.isSustained(onScreen: true, now: 6.2),
      "A locate succeeds after five fresh scans and five continuous seconds on screen")
check(!streak.isSustained(onScreen: false, now: 6.3) && streak.freshScans == 0,
      "A hidden panel resets the sustained-visibility check")
streak.recordScan(foundTarget: true)
streak.recordScan(foundTarget: false)
check(!streak.isSustained(onScreen: true, now: 9) && streak.freshScans == 0,
      "A missed target on a fresh scan also clears stale visibility")
catalog.add(id: uuidB, titles: ["Notes"], projects: ["Field notes"])
check(catalog.match(project: "Field notes", labels: ["Notes"]) == nil,
      "An ambiguous button never receives another chat's star")
check(SidebarGeometry.appKit(CGRect(x: -600, y: -240, width: 18, height: 18), primaryTop: 900)
      == CGRect(x: -600, y: 1122, width: 18, height: 18), "Quartz coordinates translate on a secondary display")

_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
let badgePanel = BadgePanel()
let fixtureStar = badgePanel.makeButton()
let hostWindow = NSWindow(contentRect: CGRect(x: 80, y: 100, width: 120, height: 76),
                          styleMask: [.borderless], backing: .buffered, defer: false)
hostWindow.isReleasedWhenClosed = false
hostWindow.orderFrontRegardless()
let primaryTop = NSScreen.screens.first!.frame.maxY
let fixtureViewport = SidebarGeometry.appKit(hostWindow.frame, primaryTop: primaryTop)
func placeFixtureStar(size: CGSize) {
    let slotFrame = CGRect(origin: CGPoint(x: 90, y: 124), size: size)
    let region = SidebarGeometry.appKit(slotFrame, primaryTop: primaryTop)
    badgePanel.prepare(for: [region], in: fixtureViewport, primaryTop: primaryTop)
    badgePanel.place(fixtureStar, at: region)
}
placeFixtureStar(size: slot.size)
fixtureStar.titleHovered = true
badgePanel.orderFrontRegardless()
RunLoop.current.run(until: Date().addingTimeInterval(0.16))
let quartz = badgePanel.screenFrame(of: fixtureStar, primaryTop: primaryTop)
let visibility = badgePanel.visibilityReport(for: fixtureStar, above: ProcessInfo.processInfo.processIdentifier, expected: quartz)
check(fixtureStar.frame.size == CGSize(width: 12, height: 12) &&
      badgePanel.backgroundColor.alphaComponent == 0 && !badgePanel.hasShadow,
      "The icon is 12 points across on a clear, shadowless panel")
check(visibility["painted"] as? Bool == true, "The genuine overlay paints a visible empty star")
check(visibility["aboveCodex"] as? Bool == true && visibility["panelOnScreen"] as? Bool == true,
      "WindowServer orders the real badge above a host window at the intended coordinates")
for appearance in [NSAppearance.Name.aqua, .darkAqua] {
    badgePanel.appearance = NSAppearance(named: appearance)
    for color: StarColor? in [nil, .blue] {
        let star = fixtureStar
        star.color = color
        badgePanel.displayIfNeeded()
        let bitmap = star.bitmapImageRepForCachingDisplay(in: star.bounds)!
        star.cacheDisplay(in: star.bounds, to: bitmap)
        let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
        let corners = [(0,0), (0,h-1), (w-1,0), (w-1,h-1)]
        let transparent = corners.allSatisfy { bitmap.colorAt(x: $0.0, y: $0.1)!.alphaComponent == 0 }
        let middle = bitmap.colorAt(x: w/2, y: h/2)!.alphaComponent
        check(transparent && (color == nil ? middle < 0.02 : middle > 0.95),
              "The \(color == nil ? "outline" : "filled star") renders with transparent corners in \(appearance.rawValue)")
    }
}
badgePanel.appearance = nil
fixtureStar.color = nil
badgePanel.displayIfNeeded()
let liveStack = WindowStack.current()
let testPID = ProcessInfo.processInfo.processIdentifier
let hostQuartz = SidebarGeometry.appKit(hostWindow.frame, primaryTop: NSScreen.screens.first!.frame.maxY)
let badgePoint = CGPoint(x: quartz.midX, y: quartz.midY)
let fixtureWindows = WindowStack(windows: liveStack.windows.filter {
    $0.id == badgePanel.windowNumber || $0.id == hostWindow.windowNumber
})
check(fixtureWindows.hostWindow(pid: testPID, bounds: hostQuartz)?.id == hostWindow.windowNumber &&
      fixtureWindows.exposes(hostWindow.windowNumber, at: badgePoint, badgeOwners: [testPID]),
      "The macOS WindowServer reports the real badge over the correct test window")
let fixtureExposed = liveStack.exposes(hostWindow.windowNumber, at: badgePoint, badgeOwners: [testPID])
let obstructed = liveStack.windows.prefix { $0.id != hostWindow.windowNumber }.contains {
    $0.id != badgePanel.windowNumber && $0.frame.contains(badgePoint)
}
check(fixtureExposed == !obstructed, "Any other window above the test fixture blocks its click target")
if CommandLine.arguments.contains("--require-exposed-fixture") {
    check(fixtureExposed, "The test star is exposed on the current desktop")
    let titleSample = CGPoint(x: quartz.maxX + 5, y: quartz.midY)
    let routing = badgePanel.pickerHitReport(for: fixtureStar, above: testPID, titlePoint: titleSample)
    check(routing["clickablePoints"] as? Int == 6 && routing["outsidePointsToCodex"] as? Int == 11 &&
          routing["shapeRoutingValid"] as? Bool == true,
          "macOS routes the center and arms to the star and all eleven surrounding points and the title to the host (\(routing))")
    fixtureStar.titleHovered = false
    badgePanel.displayIfNeeded()
    let idleRouting = badgePanel.pickerHitReport(for: fixtureStar, above: testPID, titlePoint: titleSample)
    check(idleRouting["shapeRoutingValid"] as? Bool == true,
          "Only the star shape accepts a first click before hover draws the outline")
    let startingID = badgePanel.windowNumber
    var travel = MarkerMotion(frame: quartz)
    var lostFrames = 0
    fixtureStar.color = .blue
    for i in 0..<48 {
        let time = Double(i) / 120
        travel.advance(by: i < 24 ? -0.5 : 0.5, now: time)
        if i == 8 { travel.receive(.unavailable, sampledAt: time) }
        if i == 13 { travel.receive(.measured(travel.frame), sampledAt: time) }
        badgePanel.scroll(to: travel.frame.minY - quartz.minY)
        badgePanel.track(fixtureStar, movement: travel, in: hostQuartz)
        if !badgePanel.isVisible || fixtureStar.isHidden || badgePanel.windowNumber != startingID { lostFrames += 1 }
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.08))
    check(lostFrames == 0 && badgePanel.screenFrame(of: fixtureStar, primaryTop: primaryTop) == quartz,
          "A moving native marker stays mounted through a missed read and a direction reversal")
    let afterMotion = badgePanel.pickerHitReport(for: fixtureStar, above: testPID, titlePoint: titleSample)
    check(afterMotion["shapeRoutingValid"] as? Bool == true,
          "The star keeps its click silhouette after scrolling, including all eleven outside points")
    let secondStar = badgePanel.makeButton()
    secondStar.color = .blue
    secondStar.shape = .heart
    let secondBadge = quartz.offsetBy(dx: 0, dy: -28)
    badgePanel.place(secondStar, at: secondBadge)
    let fixedColumn = badgePanel.frame
    let originalPositions = [fixtureStar.frame, secondStar.frame]
    for step in [7, -4, 3, -1, 0] {
        let shift = CGFloat(step)
        badgePanel.scroll(to: shift)
        let expectedStar = quartz.offsetBy(dx: 0, dy: shift)
        let expectedHeart = secondBadge.offsetBy(dx: 0, dy: shift)
        badgePanel.track(fixtureStar, movement: MarkerMotion(frame: expectedStar), in: hostQuartz)
        badgePanel.track(secondStar, movement: MarkerMotion(frame: expectedHeart), in: hostQuartz)
        badgePanel.presentScroll()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        check(badgePanel.frame == fixedColumn && [fixtureStar.frame, secondStar.frame] == originalPositions &&
              badgePanel.screenFrame(of: fixtureStar, primaryTop: primaryTop) == expectedStar &&
              badgePanel.screenFrame(of: secondStar, primaryTop: primaryTop) == expectedHeart,
              "A single offset moves a star and heart together without moving either local frame (\(step) pt)")
        let starHit = badgePanel.pickerHitReport(for: fixtureStar, above: testPID, titlePoint: titleSample)
        let heartHit = badgePanel.pickerHitReport(for: secondStar, above: testPID, titlePoint: titleSample)
        let gap = CGPoint(x: expectedStar.midX, y: primaryTop - (expectedStar.minY + expectedHeart.maxY) / 2)
        check(starHit["shapeRoutingValid"] as? Bool == true && heartHit["shapeRoutingValid"] as? Bool == true &&
              NSWindow.windowNumber(at: gap, belowWindowWithWindowNumber: 0) == hostWindow.windowNumber,
              "Both silhouettes and the transparent space between rows route correctly (\(step) pt)")
    }
    badgePanel.track(secondStar, movement: MarkerMotion(frame: secondBadge.offsetBy(dx: 0, dy: -100)), in: hostQuartz)
    check(secondStar.isHidden && !fixtureStar.isHidden && badgePanel.isVisible, "Clipping one row leaves the other marker visible")
    let outsideFrame = secondBadge.offsetBy(dx: 0, dy: -30)
    badgePanel.place(secondStar, at: outsideFrame, hidden: true)
    var returning = MarkerMotion(frame: outsideFrame)
    returning.advance(by: 30, now: 1)
    badgePanel.scroll(to: 30)
    badgePanel.track(secondStar, movement: returning, in: hostQuartz)
    check(!secondStar.isHidden && badgePanel.screenFrame(of: secondStar, primaryTop: primaryTop) == secondBadge,
          "A prepared marker becomes visible when its row enters the scroll area")
    badgePanel.scroll(to: 0)
    secondStar.removeFromSuperview()
    fixtureStar.color = nil
}
var mountedAtClick = mountedRows([4: otherRow])
var offeredColors: [String] = []
var trackingStates: [Bool] = []
fixtureStar.mayOpen = { mountedAtClick.stillContains(editable) }
fixtureStar.menuStateChanged = { trackingStates.append($0) }
let menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
    guard let menu = note.object as? NSMenu, menu.title == "Chat marker" else { return }
    offeredColors = menu.items.compactMap { $0.representedObject as? String }
    let dismiss = Timer(timeInterval: 0.06, repeats: false) { _ in menu.cancelTrackingWithoutAnimation() }
    RunLoop.main.add(dismiss, forMode: .eventTracking)
}
fixtureStar.performClick(nil)
check(trackingStates.isEmpty && offeredColors.isEmpty, "Clicking a star whose row has been replaced cannot open a picker")
mountedAtClick = mountedRows([6: sameRow])
let menuTimeout = Timer(timeInterval: 4, repeats: false) { _ in
    fputs("FAIL  Native color menu tracking timed out\n", stderr)
    exit(1)
}
RunLoop.main.add(menuTimeout, forMode: .eventTracking)
fixtureStar.performClick(nil)
check(trackingStates == [true, false] && offeredColors == StarColor.allCases.map(\.rawValue),
      "Clicking the live badge after its row remounts opens the six-color native menu")
fixtureStar.titleHovered = false
func pressFixture(_ point: CGPoint) {
    let location = fixtureStar.convert(point, to: nil)
    let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: badgePanel.windowNumber,
                                  context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    badgePanel.sendEvent(down)
}
for point in badgePanel.samplePoints(for: fixtureStar).inside {
    let count = trackingStates.count
    pressFixture(point)
    check(trackingStates.count == count + 2 && offeredColors == StarColor.allCases.map(\.rawValue),
          "Clicking the star at (\(Int(point.x)), \(Int(point.y))) opens all six colors")
}
let beforeOutside = trackingStates.count
for point in badgePanel.samplePoints(for: fixtureStar).outside { pressFixture(point) }
check(trackingStates.count == beforeOutside, "No click in a transparent corner, notch or margin opens the menu")

let editorSuite = "org.codexprojectstars.editor-test." + UUID().uuidString
let editorDefaults = UserDefaults(suiteName: editorSuite)!
defer { editorDefaults.removePersistentDomain(forName: editorSuite) }
editorDefaults.set([keyA: "blue"], forKey: "projectChatStars.v1")
let editorStore = StarStore(defaults: editorDefaults)
let editor = MarkerSettingsController(store: editorStore)
editor.setChats(visible: [keyA: "Field notes", keyB: "Revision checklist"], titles: [:])
func selectInEditor(_ picker: NSPopUpButton, _ value: String) {
    guard let item = picker.itemArray.first(where: { $0.representedObject as? String == value }),
          let action = picker.action else { fatalError("Missing settings option \(value)") }
    picker.select(item)
    guard NSApp.sendAction(action, to: picker.target, from: picker) else { fatalError("Settings action failed") }
}
check(editorStore.preferences.standard == MarkerStyle() && editorStore.preferences.markers[keyA] == MarkerOverrides(color: .blue),
      "Existing saved colors migrate with the original 12-point star")
selectInEditor(editor.shapePicker, "heart")
selectInEditor(editor.sizePicker, "16")
selectInEditor(editor.colorPicker, "rose")
check(editorStore.preferences.standard == MarkerStyle(shape: .heart, size: .medium, color: .rose) &&
      editorStore.preferences.style(for: keyA) == MarkerStyle(shape: .heart, size: .medium, color: .blue),
      "Standalone controls set defaults while preserving a previously chosen chat color")
selectInEditor(editor.scopePicker, keyA)
selectInEditor(editor.shapePicker, "moon")
selectInEditor(editor.sizePicker, "20")
editor.colorWell.color = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 0.2)
_ = NSApp.sendAction(editor.colorWell.action!, to: editor.colorWell.target, from: editor.colorWell)
let customMoon = MarkerStyle(shape: .moon, size: .large, color: .custom(0x336699))
check(editorStore.preferences.style(for: keyA) == customMoon && editor.previewMarker.color?.tint.alphaComponent == 1 &&
      StarStore(defaults: editorDefaults).preferences == editorStore.preferences,
      "Chat-specific moon, size and opaque custom sRGB color persist after reopening")
let customized = mountedRows([4: sameRow, 5: node("AXLink", "Other", frame: rowRect(140), url: base + uuidB)],
                            preferences: editorStore.preferences)
check(customized.rows.map(\.style) == [customMoon, editorStore.preferences.standard] &&
      !customized.stillContains(editable, at: center),
      "Two chats can have distinct shapes and sizes, and a stale star target cannot open the moon’s menu")
selectInEditor(editor.shapePicker, "")
check(editorStore.preferences.style(for: keyA) == MarkerStyle(shape: .heart, size: .large, color: .custom(0x336699)),
      "Resetting one field inherits the default without disturbing other overrides")
selectInEditor(editor.scopePicker, keyB)
check(editorStore.preferences.markers[keyB] == nil, "Looking at an unmarked chat in Settings leaves it unmarked")
editor.markButton.performClick(nil)
check(editorStore.preferences.markers[keyB] == MarkerOverrides(), "Adding a marker in the app follows all three defaults")
selectInEditor(editor.colorPicker, "violet")
selectInEditor(editor.scopePicker, "")
check(editorStore.preferences.style(for: keyB).color == .violet && editorStore.preferences.standard.color == .rose,
      "A chat color chosen in the companion stays separate from the default")
selectInEditor(editor.scopePicker, keyA)
editor.markButton.performClick(nil)
check(StarStore(defaults: editorDefaults).preferences.markers[keyA] == nil &&
      StarStore(defaults: editorDefaults).marks[keyB] == .violet,
      "Removing a migrated marker in Settings does not restore its old record")
selectInEditor(editor.scopePicker, "")

for shape in MarkerShape.allCases {
    selectInEditor(editor.shapePicker, shape.rawValue)
    for size in MarkerSize.allCases {
        selectInEditor(editor.sizePicker, String(size.rawValue))
        let snapshot = mountedRows([4: sameRow], preferences: editorStore.preferences)
        let row = snapshot.rows[0]
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        check(row.style.shape == shape && row.badge.width == size.points &&
              editor.previewMarker.shape == shape && editor.previewMarker.frame.size == row.badge.size,
              "Settings preview and production row agree for \(shape.name) at \(size.name)")
        func accepts(_ p: CGPoint) -> Bool {
            snapshot.stillContains(row, at: CGPoint(x: row.badge.minX + row.badge.width * p.x,
                                                   y: row.badge.minY + row.badge.height * p.y))
        }
        check(shape.probes.inside.allSatisfy(accepts) && !shape.probes.outside.contains(where: accepts),
              "Click validation follows the \(shape.name) silhouette at \(size.name)")
        fixtureStar.shape = row.style.shape
        fixtureStar.titleHovered = true
        placeFixtureStar(size: row.badge.size)
        fixtureStar.mayOpen = { true }
        for color: StarColor? in [nil, .violet] {
            fixtureStar.color = color
            badgePanel.displayIfNeeded()
            if CommandLine.arguments.contains("--require-exposed-fixture") {
                RunLoop.current.run(until: Date().addingTimeInterval(0.04))
                let q = badgePanel.screenFrame(of: fixtureStar, primaryTop: primaryTop)
                let routing = badgePanel.pickerHitReport(for: fixtureStar, above: testPID, titlePoint: CGPoint(x: q.maxX + 8, y: q.midY))
                check(routing["shapeRoutingValid"] as? Bool == true,
                      "Native routing for \(color == nil ? "outlined" : "filled") \(shape.name) at \(size.name) (\(routing))")
            }
        }
        if size == .regular {
            menuTimeout.fireDate = Date().addingTimeInterval(4)
            let before = trackingStates.count
            pressFixture(badgePanel.samplePoints(for: fixtureStar).inside[0])
            for point in badgePanel.samplePoints(for: fixtureStar).outside { pressFixture(point) }
            check(trackingStates.count == before + 2, "Only a press on \(shape.name) opens the real menu")
        }
    }
}
check(SidebarGeometry.badge(for: CGRect(x: 16, y: 100, width: 150, height: 14), in: sidebar, size: .large)?.size ==
      CGSize(width: 14, height: 14), "An oversized marker fits a compact row without reaching its neighbors")
let inheritedButton = StarButton()
inheritedButton.appColor = .rose
inheritedButton.useAppColor = { editorStore.useDefaultColor(for: keyB) }
let defaultItem = inheritedButton.colorMenu().item(withTitle: "Use app color (Rose)")!
_ = NSApp.sendAction(defaultItem.action!, to: defaultItem.target, from: defaultItem)
check(editorStore.preferences.markers[keyB]?.color == nil && editorStore.marks[keyB] == .rose,
      "The sidebar's app-color action uses the same inheritable style as Settings")
menuTimeout.invalidate()
NotificationCenter.default.removeObserver(menuObserver)
badgePanel.orderOut(nil)
hostWindow.orderOut(nil)
let preview = PreviewController(defaults: defaults)
let button = preview.sampleButtons[0]
preview.window?.contentView?.layoutSubtreeIfNeeded()
check(button.frame.size == slot.size && button.colorMenu().minimumWidth >= 160,
      "The sample uses the same 12-point star and native six-color menu")
check(preview.sampleButtons.allSatisfy { $0.hidesUnusedOutline }, "The sample reserves an empty hover slot per row")
func choose(_ title: String, on button: StarButton) {
    guard let item = button.colorMenu().item(withTitle: title), let action = item.action,
          NSApp.sendAction(action, to: item.target, from: item) else {
        fputs("FAIL  No menu action for \(title)\n", stderr)
        exit(1)
    }
}
check(button.colorMenu().items.compactMap { $0.representedObject as? String } == StarColor.allCases.map(\.rawValue),
      "The native picker offers every color")
for color in StarColor.allCases {
    choose(color.name, on: button)
    check(button.color == color && button.colorMenu().item(withTitle: color.name)?.state == .on,
          "Native menu applies \(color.name)")
}
check(PreviewController(defaults: defaults).sampleButtons[0].color == .violet,
      "Reopening the sample restores the selected color")
choose("Remove Star", on: button)
check(button.color == nil && button.colorMenu().item(withTitle: "Remove Star") == nil,
      "Native removal returns the outline")
check(StarStore(defaults: defaults).marks == [keyB: .blue], "Sample actions never write to the real-star collection")
let fresh = PreviewController(defaults: defaults)
check(fresh.sampleButtons[0].color == nil && fresh.sampleButtons[1].color == .blue,
      "Removal persists and neighboring sample rows keep their color")
if let index = CommandLine.arguments.firstIndex(of: "--preview-png"), index + 1 < CommandLine.arguments.count {
    selectInEditor(editor.shapePicker, "heart")
    selectInEditor(editor.sizePicker, "16")
    selectInEditor(editor.colorPicker, "rose")
    guard let view = editor.window?.contentView else { exit(1) }
    view.appearance = NSAppearance(named: .aqua)
    view.layoutSubtreeIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let background = NSGraphicsContext(bitmapImageRep: bitmap) else { exit(1) }
    background.cgContext.setBlendMode(.destinationOver)
    background.cgContext.setFillColor(CGColor(gray: 0.96, alpha: 1))
    background.cgContext.fill(CGRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
    guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
    try data.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
}
print("\(checks) checks passed")
