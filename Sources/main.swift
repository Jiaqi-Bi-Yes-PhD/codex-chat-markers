import AppKit

let app = NSApplication.shared
if let i = CommandLine.arguments.firstIndex(of: "--locate-chat") {
    guard CommandLine.arguments.indices.contains(i + 1), let uuid = UUID(uuidString: CommandLine.arguments[i+1]) else { exit(2) }
    app.setActivationPolicy(.prohibited)
    let result = StarLocator.locate(uuid)
    if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
        print(String(decoding: data, as: UTF8.self))
    }
    exit(result["displayed"] as? Bool == true ? 0 : 1)
}
if CommandLine.arguments.contains("--check-sidebar") {
    var report: [String: Any] = ["accessibility": AXIsProcessTrusted(), "visibleProjectChats": 0]
    let front = NSWorkspace.shared.frontmostApplication
    report["codexInFront"] = front?.bundleIdentifier == "com.openai.codex"
    if AXIsProcessTrusted(), let front, front.bundleIdentifier == "com.openai.codex" {
        if let url = front.bundleURL {
            report["codexVersion"] = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        }
        let requestedID = CommandLine.arguments.compactMap(UUID.init(uuidString:)).first
        let siblings = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL &&
                      $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        let reader = SidebarReader(badgeOwners: Set(siblings.map(\.processIdentifier)),
                                   requestsAccessibility: siblings.isEmpty)
        defer { reader.disconnect() }
        let preferences = StarStore().preferences
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        var counts = ScanCounts(targetKey: requestedID.map(ChatIdentity.localKey))
        var snapshot = reader.scan(pid: front.processIdentifier, counts: counts, preferences: preferences)
        while snapshot.viewport == nil && ProcessInfo.processInfo.systemUptime < deadline &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier == front.processIdentifier {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            counts = ScanCounts(targetKey: requestedID.map(ChatIdentity.localKey))
            snapshot = reader.scan(pid: front.processIdentifier, counts: counts, preferences: preferences)
        }
        if requestedID != nil { report["target"] = counts.target }
        report["structureCounts"] = counts.totals
        report["visibleProjectChats"] = snapshot.rows.count
        let refreshed = reader.scan(pid: front.processIdentifier, preferences: preferences)
        report["validatedTargets"] = snapshot.rows.filter(refreshed.stillContains).count
        if CommandLine.arguments.contains("--after-scroll"), let tracking = refreshed.tracking {
            // Exercise the same tracking and recovery paths on the visible
            // controls without injecting input or changing the sidebar.
            let pid = front.processIdentifier
            let positions = tracking.movingBadges(for: refreshed.rows)
            report["trackedRows"] = refreshed.rows.filter { positions[$0.key] == .measured($0.badge) }.count
            let initial = reader.scan(pid: pid, preferences: preferences, afterScroll: 1)
            report["firstScrollScan"] = initial.rows.count
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            let settled = reader.scan(pid: pid, preferences: preferences, afterScroll: 1)
            let stable = refreshed.rows.filter { snapshot.stillContains($0) }
            report["restoredTargets"] = stable.filter(settled.stillContains).count
            report["restoredMarkedChats"] = stable.filter {
                preferences.markers[$0.key] != nil && settled.stillContains($0)
            }.count
        }
        if let row = snapshot.rows.first {
            let suite = "org.codexprojectstars.check." + UUID().uuidString
            if let prefs = UserDefaults(suiteName: suite) {
                let store = StarStore(defaults: prefs)
                let button = StarButton()
                button.picked = { color in store.set(color, for: row.key); button.color = color }
                func select(_ name: String) -> Bool {
                    guard let item = button.colorMenu().item(withTitle: name), let action = item.action else { return false }
                    return NSApp.sendAction(action, to: item.target, from: item)
                }
                report["isolatedPickerRoundTrip"] = select("Blue") &&
                    StarStore(defaults: prefs).marks[row.key] == .blue &&
                    select("Remove Star") && StarStore(defaults: prefs).marks.isEmpty
                button.picked = nil
                prefs.removePersistentDomain(forName: suite)
            }
        }
        report["status"] = snapshot.status
    }
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
        print(String(decoding: data, as: UTF8.self))
    }
    exit(0)
}
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
