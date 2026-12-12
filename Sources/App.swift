import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let preview = PreviewController()
    private let store = StarStore()
    private lazy var settings = MarkerSettingsController(store: store)
    private var visibleChatNames: [String: String] = [:]
    private var knownChatNames: [String: String] = [:]
    private let reader = SidebarReader()
    private let worker = DispatchQueue(label: "project-stars.accessibility", qos: .userInitiated)
    private let motionWorker = DispatchQueue(label: "project-stars.motion", qos: .userInteractive)
    private let targetID = "com.openai.codex"
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var scrollMonitor: Any?
    private var localScrollMonitor: Any?
    private var scrollTap: CFMachPort?
    private let panel = BadgePanel()
    private var buttons: [String: StarButton] = [:]
    private var rows: [ProjectRow] = []
    private var sidebarViewport: CGRect?
    private var tracking: SidebarTracking?
    private var currentPID: pid_t? {
        didSet { if currentPID != oldValue { observeScrolls(for: currentPID) } }
    }
    private var lastScan = 0.0
    private var lastMotionInput = 0.0
    private var scrollingUntil = 0.0
    private var scrollMotion = SidebarScrollMotion()
    private var scrollRevision: Int?
    private var followingScroll = false
    private var readingMotion = false
    private var movingMarkers: [String: MarkerMotion] = [:]
    private var trackpadUpdates = 0
    private var trackpadUpdateTime = 0.0
    private var trackpadTiming = TrackpadTiming()
    private var presentationLead: CGFloat = 0
    private var refreshRate = 60
    private var revision = 0
    private var scanning = false
    private var choosing = false
    private var lastTrustCheck = 0.0
    private var trusted = false
    private var status = "Live markers are off"
    private var locateKey: String?
    private var locateToken: String?
    private var locateDeadline = 0.0
    private var revealUntil = 0.0
    private var latestTrace: [String: Any] = [:]
    private var visibilityStreak = VisibilityStreak()
    private var requested: Bool {
        get { UserDefaults.standard.bool(forKey: "enableLiveStars") }
        set { UserDefaults.standard.set(newValue, forKey: "enableLiveStars") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "star", accessibilityDescription: "Mark Chats in Codex")
        statusItem.button?.toolTip = "Mark Chats in Codex"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(locate(_:)),
                                                            name: StarLocator.request, object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        preview.connect = { [weak self] in self?.changeConnection() }
        settings.connect = preview.connect
        store.changed = { [weak self] in
            guard let self else { return }
            self.revision += 1
            self.lastScan = 0
        }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(foregroundChanged),
                           name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(foregroundChanged),
                           name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foregroundChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let sidebarEvents: NSEvent.EventTypeMask = [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: sidebarEvents) { [weak self] event in
            guard let self else { return }
            if event.type == .scrollWheel, self.usingScrollTap { return }
            self.sidebarInput(event)
        }
        localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: sidebarEvents) { [weak self] event in
            self?.sidebarInput(event)
            return event
        }
        let poll = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.tick() }
        poll.tolerance = 0.035
        RunLoop.main.add(poll, forMode: .common)
        timer = poll
        refreshTrust()
        showSettings()
        tick()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        observeScrolls(for: nil)
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        if let localScrollMonitor { NSEvent.removeMonitor(localScrollMonitor) }
        worker.sync { reader.disconnect() }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    private var usingScrollTap: Bool {
        guard let scrollTap else { return false }
        return CFMachPortIsValid(scrollTap) && CGEvent.tapIsEnabled(tap: scrollTap)
    }

    // Observe only scroll events being delivered to the foreground Codex
    // process. The AppKit monitor covers Macs where this tap is unavailable.
    private func observeScrolls(for pid: pid_t?) {
        if let scrollTap { CFMachPortInvalidate(scrollTap) }
        scrollTap = nil
        guard let pid, requested, trusted else { return }
        let wheelMask: CGEventMask = 1 << CGEventType.scrollWheel.rawValue
        let tap = CGEvent.tapCreateForPid(pid: pid, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: wheelMask, callback: { _, type, event, context in
            if type == .scrollWheel, let context, let wheel = NSEvent(cgEvent: event) {
                let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
                delegate.sidebarInput(wheel)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap, let source = CFMachPortCreateRunLoopSource(nil, tap, -1) else { return }
        scrollTap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let label = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        menu.addItem(label)
        menu.addItem(.separator())
        add("Marker Settings…", #selector(showSettings), to: menu)
        menu.items.last?.keyEquivalent = ","
        add("Show Sample Project…", #selector(showPreview), to: menu)
        if !requested {
            add("Enable Live Markers…", #selector(changeConnection), to: menu)
        } else {
            if trusted { add("Show Marker Locations", #selector(revealStars), to: menu) }
            if !trusted { add("Open Accessibility Settings…", #selector(privacySettings), to: menu) }
            add("Turn Off Live Markers", #selector(turnOff), to: menu)
        }
        menu.addItem(.separator())
        add("Quit Mark Chats in Codex", #selector(quit), to: menu)
    }

    private func add(_ title: String, _ action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func showSettings() {
        settings.setChats(visible: visibleChatNames, titles: knownChatNames)
        settings.present()
        let missing = Set(store.preferences.markers.keys).subtracting(knownChatNames.keys)
        if !missing.isEmpty {
            worker.async {
                let titles = ChatCatalog.read(from: ChatCatalog.directory).displayTitles.filter { missing.contains($0.key) }
                DispatchQueue.main.async {
                    self.knownChatNames.merge(titles) { old, _ in old }
                    self.settings.setChats(visible: self.visibleChatNames, titles: self.knownChatNames)
                }
            }
        }
    }
    @objc private func showPreview() {
        preview.setMarkerAppearance(store.preferences.standard)
        preview.present()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func revealStars() {
        locateKey = nil
        revealUntil = ProcessInfo.processInfo.systemUptime + 25
        lastScan = 0
    }

    @objc private func locate(_ note: Notification) {
        guard let token = note.object as? String, UUID(uuidString: token) != nil,
              let key = note.userInfo?["key"] as? String, key.count == 64,
              key.allSatisfy({ $0.isHexDigit }) else { return }
        if let old = locateToken { StarLocator.reply(to: old, report: ["displayed": false, "status": "A new locate request started"]) }
        locateToken = token
        locateKey = key
        latestTrace = [:]
        visibilityStreak = VisibilityStreak()
        let now = ProcessInfo.processInfo.systemUptime
        locateDeadline = now + 15
        revealUntil = now + 60
        lastScan = 0
        tick()
    }

    private func reportLocation(now: Double) {
        guard let token = locateToken, let key = locateKey else { return }
        var report = latestTrace
        report["status"] = status
        report["scrollSource"] = usingScrollTap ? "Codex scroll events" : "AppKit monitor"
        if trackpadUpdates > 0 {
            report["lastTrackpadUpdates"] = trackpadUpdates
            report["meanTrackpadHandlerMs"] = 1000 * trackpadUpdateTime / Double(trackpadUpdates)
        }
        let positionConfirmed = (report["hitTest"] as? [String: Any])?["rowPositionConfirmed"] as? Bool == true
        var onScreen = false
        let target = rows.first { $0.key == key }
        if let pid = currentPID, let row = target, let button = buttons[key] {
            let visible = panel.visibilityReport(for: button, above: pid, expected: row.badge)
            report.merge(visible) { _, new in new }
            onScreen = visible["frontmostAtStar"] as? Bool == true &&
                visible["aboveCodex"] as? Bool == true && visible["painted"] as? Bool == true
        }
        let sustained = visibilityStreak.isSustained(onScreen: onScreen, now: now)
        var pickerReady = false
        if sustained, positionConfirmed, let row = target, let pid = currentPID, let button = buttons[key] {
            let hitReport = panel.pickerHitReport(for: button, above: pid, titlePoint: row.hitPoint)
            report.merge(hitReport) { _, new in new }
            pickerReady = hitReport["shapeRoutingValid"] as? Bool == true && canPick(row, pid: pid)
        }
        report["freshTargetScans"] = visibilityStreak.freshScans
        report["continuousVisibleSeconds"] = visibilityStreak.secondsVisible(at: now)
        report["pickerTargetValid"] = pickerReady
        report["displayed"] = sustained && pickerReady
        guard sustained && pickerReady || now >= locateDeadline else { return }
        StarLocator.reply(to: token, report: report)
        locateToken = nil
    }
    @objc private func privacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func changeConnection() {
        if requested {
            if AXIsProcessTrusted() { turnOff() } else { privacySettings() }
            return
        }
        requested = true
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        refreshTrust()
        tick()
        if trusted { preview.close() }
    }

    @objc private func turnOff() {
        requested = false
        currentPID = nil
        clearRows()
        worker.async { [reader] in reader.disconnect() }
        refreshTrust()
        status = "Live markers are off"
    }

    private func refreshTrust() {
        let previous = trusted
        trusted = AXIsProcessTrusted()
        lastTrustCheck = ProcessInfo.processInfo.systemUptime
        preview.updateConnection(requested: requested, trusted: trusted)
        settings.updateConnection(requested: requested, trusted: trusted)
        if requested && !previous && trusted && preview.window?.isVisible == true { preview.close() }
    }

    @objc private func foregroundChanged() {
        guard !choosing else { return }
        clearRows()
        currentPID = nil
        tick()
    }

    private func sidebarInput(_ event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        guard requested, trusted, let pid = currentPID, !choosing, let viewport = sidebarViewport,
              let top = NSScreen.screens.first?.frame.maxY else { return }
        let point = event.cgEvent?.location ?? CGPoint(x: NSEvent.mouseLocation.x, y: top - NSEvent.mouseLocation.y)
        let moved: Bool
        if event.type == .scrollWheel {
            moved = scrollMotion.wheel(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, point: point,
                                       viewport: viewport, phase: event.phase, momentum: event.momentumPhase)
        } else {
            moved = scrollMotion.mouse(event.type, point: point, viewport: viewport)
        }
        guard moved else {
            if followingScroll, event.type == .scrollWheel, presentationLead != 0,
               event.phase.contains(.ended) || event.phase.contains(.cancelled) ||
               event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                presentationLead = 0
                trackpadTiming = TrackpadTiming()
                placeMovingMarkers()
            }
            return
        }
        if !followingScroll {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            followingScroll = true
            revision += 1
            scrollRevision = revision
            lastScan = 0
            trackpadUpdates = 0
            trackpadUpdateTime = 0
            trackpadTiming = TrackpadTiming()
            presentationLead = 0
            refreshRate = panel.screen?.maximumFramesPerSecond ?? 60
            visibilityStreak = VisibilityStreak()
            movingMarkers.removeAll(keepingCapacity: true)
            for (key, button) in buttons {
                let revealed = now < revealUntil && (locateKey == nil || locateKey == key)
                if store.preferences.markers[key] != nil || revealed {
                    movingMarkers[key] = MarkerMotion(frame: panel.screenFrame(of: button, primaryTop: top))
                } else {
                    button.isHidden = true
                }
            }
        }
        lastMotionInput = now
        scrollingUntil = now + 0.09
        if event.type == .scrollWheel, event.hasPreciseScrollingDeltas, event.scrollingDeltaY != 0,
           !movingMarkers.isEmpty {
            // Move immediately in the event callback. Do not wait for an AX
            // round trip or for the next background scan of the sidebar.
            presentationLead = trackpadTiming.lead(delta: event.scrollingDeltaY, timestamp: event.timestamp,
                                                   now: now, refreshRate: refreshRate)
            for row in rows { movingMarkers[row.key]?.advance(by: event.scrollingDeltaY, now: now) }
            placeMovingMarkers()
            trackpadUpdates += 1
            trackpadUpdateTime += ProcessInfo.processInfo.systemUptime - now
        }
        followScroll(pid: pid)
    }

    private func placeMovingMarkers() {
        var shifted = false
        for row in rows {
            guard let button = buttons[row.key], let movement = movingMarkers[row.key] else { continue }
            if !shifted && movement.visible {
                let drawn = movement.presentationFrame(lead: presentationLead, in: row.scrollViewport)
                panel.scroll(to: drawn.minY - row.badge.minY)
                shifted = true
            }
            panel.track(button, movement: movement, in: row.scrollViewport, lead: presentationLead)
        }
        panel.presentScroll()
    }

    private func followScroll(pid: pid_t) {
        guard !readingMotion, let tracking else { return }
        let marked = rows.filter { movingMarkers[$0.key] != nil }
        guard !marked.isEmpty else { return }
        readingMotion = true
        let generation = revision
        let interval = trackpadUpdates > 0 ? 0.024 : 0.008
        motionWorker.asyncAfter(deadline: .now() + interval) { [weak self] in
            guard let self else { return }
            let sampledAt = ProcessInfo.processInfo.systemUptime
            let positions = tracking.movingBadges(for: marked)
            DispatchQueue.main.async {
                self.readingMotion = false
                guard self.followingScroll, self.revision == generation, self.currentPID == pid,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                for row in marked {
                    let sample = positions[row.key] ?? .hidden
                    self.movingMarkers[row.key]?.receive(sample, sampledAt: sampledAt)
                }
                if sampledAt - self.lastMotionInput >= 0.03 { self.presentationLead = 0 }
                self.placeMovingMarkers()
                if ProcessInfo.processInfo.systemUptime < self.scrollingUntil {
                    self.followScroll(pid: pid)
                }
            }
        }
    }

    private func clearRows(keepingSidebar: Bool = false) {
        revision += 1
        followingScroll = false
        movingMarkers.removeAll()
        if !keepingSidebar {
            sidebarViewport = nil
            scrollMotion = SidebarScrollMotion()
            scrollRevision = nil
            scrollingUntil = 0
        }
        tracking = nil
        visibilityStreak = VisibilityStreak()
        rows.removeAll()
        panel.orderOut(nil)
        for button in buttons.values { button.removeFromSuperview() }
        buttons.removeAll()
        lastScan = 0
    }

    private func tick() {
        guard !choosing else { return }
        let now = ProcessInfo.processInfo.systemUptime
        defer { reportLocation(now: now) }
        if now - lastTrustCheck > (requested ? 2 : 15) { refreshTrust() }
        guard requested, trusted else {
            if currentPID != nil { currentPID = nil; clearRows() }
            status = requested ? "Waiting for Accessibility permission" : "Live markers are off"
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == targetID else {
            if currentPID != nil { currentPID = nil; clearRows() }
            status = "Waiting for Codex to come forward"
            return
        }
        let pid = app.processIdentifier
        if currentPID != pid { clearRows(); currentPID = pid }
        scrollMotion.reconcileDrag(leftButtonDown: NSEvent.pressedMouseButtons & 1 != 0)
        guard now >= scrollingUntil, !scrollMotion.draggingScrollbar else { return }
        // Drawing the cached pre-scroll rows here would briefly snap markers back.
        if scrollRevision == nil { showBadges(pid: pid) }
        let interval = scrollRevision != nil && now < scrollingUntil + 2 ? 0.1 : 0.7
        guard !scanning, now - lastScan >= interval else { return }
        followingScroll = false
        scanning = true
        lastScan = now
        let generation = revision
        let scroll = scrollRevision
        let movingKeys = Set(movingMarkers.keys.filter { buttons[$0]?.isHidden == false })
        let request = locateToken
        let keyToTrace = request == nil ? nil : locateKey
        let preferences = store.preferences
        worker.async { [weak self] in
            guard let self else { return }
            let initialCounts = keyToTrace.map { ScanCounts(targetKey: $0) }
            let first = self.reader.scan(pid: pid, counts: initialCounts, preferences: preferences, afterScroll: scroll)
            let snapshot: SidebarSnapshot
            let counts: ScanCounts?
            if first.pendingPositions || !movingKeys.isSubset(of: first.rows.map(\.key)) {
                // Keep the moving panels in place while a second reading
                // resolves inconclusive point hits, avoiding a blank frame.
                counts = keyToTrace.map { ScanCounts(targetKey: $0) }
                snapshot = self.reader.scan(pid: pid, counts: counts, preferences: preferences, afterScroll: scroll)
            } else {
                counts = initialCounts
                snapshot = first
            }
            DispatchQueue.main.async {
                self.scanning = false
                guard self.requested, !self.choosing, generation == self.revision, self.currentPID == pid,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                self.movingMarkers.removeAll(keepingCapacity: true)
                if snapshot.viewport != nil && !snapshot.pendingPositions { self.scrollRevision = nil }
                self.rows = snapshot.rows + snapshot.nearby
                self.tracking = snapshot.tracking
                if snapshot.viewport != nil {
                    let grouped = Dictionary(grouping: snapshot.rows, by: \.title)
                    let names = Dictionary(uniqueKeysWithValues: snapshot.rows.filter { !$0.title.isEmpty }.map { row in
                        let duplicate = (grouped[row.title]?.count ?? 0) > 1
                        let project = String(row.listName.dropFirst("Chats in ".count))
                        return (row.key, duplicate ? "\(row.title) · \(project)" : row.title)
                    })
                    if names != self.visibleChatNames {
                        self.visibleChatNames = names
                        self.knownChatNames.merge(names) { _, current in current }
                        self.settings.setChats(visible: names, titles: self.knownChatNames)
                    }
                }
                self.sidebarViewport = snapshot.viewport
                self.status = snapshot.status
                if let counts, self.locateKey == keyToTrace, self.locateToken == request {
                    self.latestTrace = counts.target
                    self.latestTrace["structureCounts"] = counts.totals
                    self.latestTrace["eligibleRows"] = snapshot.rows.count
                    self.latestTrace["nearbyMarkers"] = snapshot.nearby.count
                    self.visibilityStreak.recordScan(foundTarget: snapshot.rows.contains { $0.key == keyToTrace })
                }
                self.showBadges(pid: pid)
            }
        }
    }

    private func showBadges(pid: pid_t) {
        guard let primaryTop = NSScreen.screens.first?.frame.maxY else { return }
        if let tracking, !WindowStack.current().stillContains(tracking.host) {
            clearRows()
            return
        }
        let pointer = NSEvent.mouseLocation
        if let viewport = sidebarViewport {
            panel.prepare(for: rows.map(\.badge), in: viewport, primaryTop: primaryTop)
        }
        var visible = Set<String>()
        for row in rows {
            let entry = store.preferences.markers[row.key]
            let style = store.preferences.style(for: row.key)
            let color = entry == nil ? nil : style.color
            let hover = SidebarGeometry.appKit(row.hoverRegion, primaryTop: primaryTop)
            let revealing = ProcessInfo.processInfo.systemUptime < revealUntil && (locateKey == nil || locateKey == row.key)
            visible.insert(row.key)
            let button = buttons[row.key] ?? panel.makeButton()
            if buttons[row.key] == nil {
                buttons[row.key] = button
                button.menuStateChanged = { [weak self] open in self?.choosing = open }
                button.picked = { [weak self, weak button] color in
                    self?.store.set(color, for: row.key)
                    button?.color = color
                }
                button.useAppColor = { [weak self] in self?.store.useDefaultColor(for: row.key) }
            }
            button.mayOpen = { [weak self, weak panel] in
                let foregroundPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let event = NSApp.currentEvent
                let ownClick = foregroundPID == ProcessInfo.processInfo.processIdentifier &&
                    panel != nil && event?.window === panel
                let front = foregroundPID == pid || ownClick
                var click: CGPoint?
                if let event, let panel, event.window === panel, event.type == .leftMouseDown {
                    let point = panel.convertPoint(toScreen: event.locationInWindow)
                    click = CGPoint(x: point.x, y: primaryTop - point.y)
                }
                // Changing NSWindow.ignoresMouseEvents during a scroll makes
                // transparent corners intercept clicks after it ends.
                guard self?.followingScroll == false, self?.movingMarkers[row.key] == nil else { return false }
                guard front && self?.canPick(row, pid: pid, at: click) == true else {
                    self?.clearRows(keepingSidebar: true)
                    return false
                }
                return true
            }
            if button.color != color { button.color = color }
            button.shape = row.style.shape
            button.appColor = store.preferences.standard.color
            button.inheritsColor = entry != nil && entry?.color == nil
            button.titleHovered = hover.contains(pointer) || revealing
            panel.place(button, at: row.badge, hidden: !row.scrollViewport.contains(row.badge))
        }
        for key in Array(buttons.keys) where !visible.contains(key) {
            buttons.removeValue(forKey: key)?.removeFromSuperview()
        }
        if buttons.isEmpty {
            if panel.isVisible { panel.orderOut(nil) }
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func canPick(_ row: ProjectRow, pid: pid_t, at click: CGPoint? = nil) -> Bool {
        let preferences = store.preferences
        let scroll = scrollRevision
        return worker.sync {
            reader.scan(pid: pid, preferences: preferences, afterScroll: scroll).stillContains(row, at: click)
        }
    }
}
