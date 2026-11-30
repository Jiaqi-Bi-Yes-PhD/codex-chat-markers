import AppKit

private final class SampleRow: NSStackView {
    private let star: StarButton
    private var titleTracking: NSTrackingArea?

    init(star: StarButton, title: NSTextField) {
        self.star = star
        super.init(frame: .zero)
        addArrangedSubview(star)
        addArrangedSubview(title)
    }

    required init?(coder: NSCoder) { fatalError("No archive initializer") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let titleTracking { removeTrackingArea(titleTracking) }
        let region = bounds
        let area = NSTrackingArea(rect: region, options: [.activeAlways, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area)
        titleTracking = area
        if let window { star.titleHovered = region.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }
    override func mouseEntered(with event: NSEvent) { star.titleHovered = true }
    override func mouseExited(with event: NSEvent) { star.titleHovered = false }
}

final class PreviewController: NSWindowController {
    private let stack = NSStackView()
    private let connection = NSTextField(wrappingLabelWithString: "")
    private let connectButton = NSButton()
    private let store: StarStore
    var connect: (() -> Void)?
    private(set) var sampleButtons: [StarButton] = []
    private var sampleLayouts: [(row: NSStackView, size: NSLayoutConstraint)] = []

    init(defaults: UserDefaults = .standard) {
        let key = "sampleStars.v1"
        store = StarStore(defaults: defaults, storageKey: key)
        if !store.hasSavedData {
            store.set(.gold, for: "survey")
            store.set(.blue, for: "interviews")
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 382),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Mark Chats in Codex"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        guard let content = window.contentView else { return }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24)
        ])
        let title = NSTextField(labelWithString: "Try chat markers")
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        stack.addArrangedSubview(title)
        let instructions = NSTextField(wrappingLabelWithString: "Hover over a chat, then click the marker beside its title to choose a color.")
        instructions.textColor = .secondaryLabelColor
        stack.addArrangedSubview(instructions)
        instructions.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let project = NSStackView()
        project.orientation = .vertical
        project.alignment = .leading
        project.spacing = 2
        project.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 11, right: 12)
        project.wantsLayer = true
        project.layer?.cornerRadius = 9
        project.layer?.borderWidth = 1
        project.layer?.borderColor = NSColor.separatorColor.cgColor
        stack.addArrangedSubview(project)
        project.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let folder = NSImageView(image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil)!)
        folder.contentTintColor = .secondaryLabelColor
        let name = NSTextField(labelWithString: "Field notes")
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        let sample = NSTextField(labelWithString: "Sample project")
        sample.font = .systemFont(ofSize: 11)
        sample.textColor = .secondaryLabelColor
        let heading = NSStackView(views: [folder, name, sample])
        heading.spacing = 7
        project.addArrangedSubview(heading)
        project.setCustomSpacing(6, after: heading)
        for (key, title) in [("survey", "Survey design"), ("interviews", "Interview synthesis"),
                             ("revisions", "Revision checklist")] {
            let button = StarButton(color: store.marks[key])
            button.hidesUnusedOutline = true
            button.liveAppearance = true
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.picked = { [weak self, weak button] color in
                self?.store.set(color, for: key)
                button?.color = color
            }
            let width = button.widthAnchor.constraint(equalToConstant: MarkerSize.regular.points)
            width.isActive = true
            button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
            let row = SampleRow(star: button, title: NSTextField(labelWithString: title))
            let padding = (SidebarGeometry.maximumIndent - MarkerSize.regular.points) / 2
            row.edgeInsets.left = padding
            row.spacing = padding
            row.heightAnchor.constraint(equalToConstant: 25).isActive = true
            project.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: project.widthAnchor, constant: -24).isActive = true
            sampleButtons.append(button)
            sampleLayouts.append((row, width))
        }
        let line = NSBox()
        line.boxType = .separator
        stack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.setCustomSpacing(16, after: project)
        stack.setCustomSpacing(12, after: line)
        connection.textColor = .secondaryLabelColor
        stack.addArrangedSubview(connection)
        connection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        connectButton.bezelStyle = .rounded
        connectButton.target = self
        connectButton.action = #selector(connectPressed)
        stack.addArrangedSubview(connectButton)
        updateConnection(requested: false, trusted: false)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("No archive initializer") }

    func updateConnection(requested: Bool, trusted: Bool) {
        if requested && trusted {
            connection.stringValue = "Live markers are on. Hover over a project chat, or choose Show Marker Locations from the menu-bar star."
            connectButton.title = "Turn Off Live Markers"
        } else if requested {
            connection.stringValue = "Allow Mark Chats in Codex in Privacy & Security → Accessibility, then return to a project in Codex."
            connectButton.title = "Open Accessibility Settings…"
        } else {
            connection.stringValue = "To use stars in your own sidebar, allow this app to locate project rows using macOS Accessibility."
            connectButton.title = "Enable Live Markers…"
        }
    }

    @objc private func connectPressed() { connect?() }

    func setMarkerAppearance(_ style: MarkerStyle) {
        for (button, layout) in zip(sampleButtons, sampleLayouts) {
            button.shape = style.shape
            layout.size.constant = style.size.points
            let padding = (SidebarGeometry.maximumIndent - style.size.points) / 2
            layout.row.edgeInsets.left = padding
            layout.row.spacing = padding
        }
    }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
