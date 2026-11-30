import AppKit

final class MarkerSettingsController: NSWindowController, NSWindowDelegate {
    let scopePicker = NSPopUpButton()
    let shapePicker = NSPopUpButton()
    let sizePicker = NSPopUpButton()
    let colorPicker = NSPopUpButton()
    let colorWell = NSColorWell()
    let previewMarker = StarButton()
    let markButton = NSButton()
    private let previewTitle = NSTextField(labelWithString: "Project chat")
    private let connection = NSTextField(labelWithString: "")
    private let connectionButton = NSButton()
    private let store: StarStore
    private var previewWidth: NSLayoutConstraint!
    private var visibleChats: [String: String] = [:]
    private var knownTitles: [String: String] = [:]
    private var listedKeys = Set<String>()
    private var updating = false
    var connect: (() -> Void)?

    init(store: StarStore) {
        self.store = store
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 506, height: 338),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Mark Chats in Codex"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 16
        root.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24)
        ])

        let heading = NSTextField(labelWithString: "Marker settings")
        heading.font = .systemFont(ofSize: 22, weight: .semibold)
        root.addArrangedSubview(heading)
        for (picker, label, action) in [(scopePicker, "Apply to", #selector(scopeChanged)),
                                        (shapePicker, "Shape", #selector(shapeChanged)),
                                        (sizePicker, "Size", #selector(sizeChanged)),
                                        (colorPicker, "Color", #selector(colorChanged))] {
            picker.target = self
            picker.action = action
            picker.setAccessibilityLabel(label)
            picker.menu?.autoenablesItems = false
            picker.cell?.lineBreakMode = .byTruncatingTail
            picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        markButton.bezelStyle = .rounded
        markButton.target = self
        markButton.action = #selector(toggleMarker)
        let scopeRow = NSStackView(views: [scopePicker, markButton])
        scopeRow.distribution = .fill
        scopeRow.spacing = 8
        scopePicker.setContentHuggingPriority(.defaultLow, for: .horizontal)
        markButton.setContentHuggingPriority(.required, for: .horizontal)
        markButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        for picker in [shapePicker, sizePicker, colorPicker] {
            picker.widthAnchor.constraint(equalToConstant: 182).isActive = true
        }
        colorWell.target = self
        colorWell.action = #selector(customColorChanged)
        colorWell.setAccessibilityLabel("Custom marker color")
        colorWell.toolTip = "Choose a custom color"
        if #available(macOS 14.0, *) { colorWell.supportsAlpha = false }
        colorWell.widthAnchor.constraint(equalToConstant: 40).isActive = true
        let customLabel = NSTextField(labelWithString: "Custom")
        customLabel.font = .systemFont(ofSize: 11)
        customLabel.textColor = .secondaryLabelColor
        let colorRow = NSStackView(views: [colorPicker, colorWell, customLabel])
        colorRow.spacing = 8
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Apply to"), scopeRow],
            [NSTextField(labelWithString: "Shape"), shapePicker],
            [NSTextField(labelWithString: "Size"), sizePicker],
            [NSTextField(labelWithString: "Color"), colorRow]
        ])
        grid.columnSpacing = 16
        grid.rowSpacing = 10
        grid.yPlacement = .center
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 0).width = 74
        grid.column(at: 1).xPlacement = .leading
        grid.cell(atColumnIndex: 1, rowIndex: 0).xPlacement = .fill
        root.addArrangedSubview(grid)
        grid.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        let previewRow = NSStackView()
        previewRow.distribution = .fill
        previewRow.spacing = 10
        previewRow.edgeInsets = NSEdgeInsets(top: 9, left: 11, bottom: 9, right: 11)
        previewRow.wantsLayer = true
        previewRow.layer?.cornerRadius = 7
        previewRow.layer?.borderWidth = 1
        previewRow.layer?.borderColor = NSColor.separatorColor.cgColor
        let previewLabel = NSTextField(labelWithString: "Preview")
        previewLabel.font = .systemFont(ofSize: 11)
        previewLabel.textColor = .secondaryLabelColor
        previewMarker.liveAppearance = true
        previewMarker.allowsRemoval = false
        previewMarker.picked = { [weak self] color in
            if let color { self?.chooseColor(color) }
        }
        previewWidth = previewMarker.widthAnchor.constraint(equalToConstant: 12)
        NSLayoutConstraint.activate([previewWidth, previewMarker.heightAnchor.constraint(equalTo: previewMarker.widthAnchor)])
        previewTitle.lineBreakMode = .byTruncatingTail
        previewTitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        previewTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewRow.addArrangedSubview(previewMarker)
        previewRow.addArrangedSubview(previewTitle)
        previewRow.addArrangedSubview(previewLabel)
        previewLabel.setContentHuggingPriority(.required, for: .horizontal)
        root.addArrangedSubview(previewRow)
        previewRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        previewRow.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let divider = NSBox()
        divider.boxType = .separator
        root.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        let bottom = NSStackView(views: [connection, connectionButton])
        connection.font = .systemFont(ofSize: 12)
        connection.textColor = .secondaryLabelColor
        connectionButton.bezelStyle = .rounded
        connectionButton.target = self
        connectionButton.action = #selector(connectionPressed)
        bottom.distribution = .equalSpacing
        root.addArrangedSubview(bottom)
        bottom.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        updateConnection(requested: false, trusted: false)
        setChats(visible: [:], titles: [:])
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("No archive initializer") }

    private var selectedKey: String? {
        guard let key = scopePicker.selectedItem?.representedObject as? String, !key.isEmpty else { return nil }
        return key
    }

    private func item(_ picker: NSPopUpButton, _ title: String, value: String, symbol: String? = nil,
                      tint: NSColor? = nil) {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.representedObject = value
        if let symbol {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            if let tint {
                entry.image = image?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [tint]))
                entry.image?.isTemplate = false
            } else { entry.image = image }
        }
        picker.menu?.addItem(entry)
    }
    private func select(_ value: String, in picker: NSPopUpButton) {
        picker.select(picker.itemArray.first { $0.representedObject as? String == value })
    }
    private func label(for key: String) -> String {
        visibleChats[key] ?? knownTitles[key] ?? "Saved marker \(key.prefix(8))"
    }
    func setChats(visible: [String: String], titles: [String: String]) {
        visibleChats = visible
        knownTitles.merge(titles) { _, new in new }
        rebuildScopes()
        refresh()
    }
    private func rebuildScopes() {
        let previous = selectedKey
        scopePicker.removeAllItems()
        item(scopePicker, "Default appearance", value: "")
        listedKeys = Set(store.preferences.markers.keys)
        let visibleOnly = Set(visibleChats.keys).subtracting(listedKeys)
        for (heading, keys) in [("Marked chats", listedKeys), ("Visible project chats", visibleOnly)] where !keys.isEmpty {
            scopePicker.menu?.addItem(.separator())
            let header = NSMenuItem(title: heading, action: nil, keyEquivalent: "")
            header.isEnabled = false
            scopePicker.menu?.addItem(header)
            let groups = Dictionary(grouping: keys, by: label(for:))
            for name in groups.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let ids = groups[name]!.sorted()
                for key in ids {
                    let title = ids.count == 1 ? name : "\(name) · \(key.prefix(6))"
                    item(scopePicker, title, value: key)
                    scopePicker.lastItem?.indentationLevel = 1
                }
            }
        }
        if let previous, listedKeys.contains(previous) || visibleOnly.contains(previous) {
            select(previous, in: scopePicker)
        } else { select("", in: scopePicker) }
    }

    func refresh() {
        updating = true
        defer { updating = false }
        if listedKeys != Set(store.preferences.markers.keys) { rebuildScopes() }
        let base = store.preferences.standard
        let key = selectedKey
        let overrides = key.flatMap { store.preferences.markers[$0] }
        let style = overrides?.resolved(using: base) ?? base
        for picker in [shapePicker, sizePicker, colorPicker] { picker.removeAllItems() }
        if key != nil {
            item(shapePicker, "Default (\(base.shape.name))", value: "")
            item(sizePicker, "Default (\(base.size.name))", value: "")
            item(colorPicker, "Default (\(base.color.name))", value: "")
            for picker in [shapePicker, sizePicker, colorPicker] { picker.menu?.addItem(.separator()) }
        }
        for shape in MarkerShape.allCases { item(shapePicker, shape.name, value: shape.rawValue, symbol: shape.symbol) }
        for size in MarkerSize.allCases { item(sizePicker, size.name, value: String(size.rawValue)) }
        var colors = StarColor.allCases
        if !colors.contains(style.color) { colors.append(style.color) }
        for color in colors { item(colorPicker, color.name, value: color.rawValue, symbol: "circle.fill", tint: color.tint) }
        select(key == nil ? base.shape.rawValue : overrides?.shape?.rawValue ?? "", in: shapePicker)
        select(key == nil ? String(base.size.rawValue) : overrides?.size.map { String($0.rawValue) } ?? "", in: sizePicker)
        select(key == nil ? base.color.rawValue : overrides?.color?.rawValue ?? "", in: colorPicker)
        colorWell.color = style.color.tint
        previewWidth.constant = style.size.points
        previewMarker.shape = style.shape
        previewMarker.color = style.color
        previewTitle.stringValue = key.map(label(for:)) ?? "Project chat"
        markButton.isHidden = key == nil
        markButton.title = overrides == nil ? "Add marker" : "Remove marker"
    }

    // Picking Default on a chat clears only the override for that field.
    private func edit<T>(_ value: T?, field: WritableKeyPath<MarkerStyle, T>, override: WritableKeyPath<MarkerOverrides, T?>) {
        guard !updating else { return }
        if let key = selectedKey {
            var entry = store.preferences.markers[key] ?? MarkerOverrides()
            entry[keyPath: override] = value
            store.setMarker(entry, for: key)
        } else if let value {
            var standard = store.preferences.standard
            standard[keyPath: field] = value
            store.setDefault(standard)
        }
        refresh()
    }
    @objc private func scopeChanged() { colorWell.deactivate(); refresh() }
    @objc private func shapeChanged() {
        let value = (shapePicker.selectedItem?.representedObject as? String).flatMap(MarkerShape.init(rawValue:))
        edit(value, field: \.shape, override: \.shape)
    }
    @objc private func sizeChanged() {
        let value = (sizePicker.selectedItem?.representedObject as? String).flatMap(Int.init).flatMap(MarkerSize.init(rawValue:))
        edit(value, field: \.size, override: \.size)
    }
    private func chooseColor(_ value: StarColor?) { edit(value, field: \.color, override: \.color) }
    @objc private func colorChanged() {
        chooseColor((colorPicker.selectedItem?.representedObject as? String).flatMap(StarColor.init(rawValue:)))
    }
    @objc private func customColorChanged() {
        if let value = StarColor(color: colorWell.color) { chooseColor(value) }
    }
    @objc private func toggleMarker() {
        guard let key = selectedKey else { return }
        store.setMarker(store.preferences.markers[key] == nil ? MarkerOverrides() : nil, for: key)
        refresh()
    }
    @objc private func connectionPressed() { connect?() }
    func updateConnection(requested: Bool, trusted: Bool) {
        connection.stringValue = requested ? (trusted ? "Live markers enabled" : "Accessibility permission required") : "Live markers off"
        connectionButton.title = requested ? (trusted ? "Turn Off" : "Open Accessibility Settings…") : "Enable Live Markers…"
    }
    func present() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowDidBecomeKey(_ notification: Notification) { refresh() }
}
