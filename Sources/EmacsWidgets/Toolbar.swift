import AppKit

/// What Lisp sends: the whole toolbar, every time.
struct ToolbarSpec: Decodable {
    enum Display: String, Decodable {
        case icon, label, both

        var mode: NSToolbar.DisplayMode {
            switch self {
            case .icon: .iconOnly
            case .label: .labelOnly
            case .both: .iconAndLabel
            }
        }
    }

    struct Item: Decodable {
        /// "space" is a gap, which also starts a new group of buttons.
        let key: String
        var label: String?
        var symbol: String?
        var help: String?
        /// "#RRGGBB".
        var tint: String?
        /// A number or a short text. An empty text shows a plain dot.
        var badge: String?

        var identifier: NSToolbarItem.Identifier {
            key == "space" ? .space : NSToolbarItem.Identifier(key)
        }
    }

    let display: Display
    let items: [Item]
}

struct ToolbarEvent: Encodable {
    let widget = "toolbar"
    let frame: String
    let item: String
}

final class WidgetToolbar: NSToolbar, NSToolbarDelegate {
    private let frameID: String
    private var spec: ToolbarSpec

    private init(frameID: String, spec: ToolbarSpec) {
        self.frameID = frameID
        self.spec = spec
        super.init(identifier: "emacs-widgets")
        delegate = self
        displayMode = spec.display.mode
        allowsUserCustomization = false
        autosavesConfiguration = false
    }

    // MARK: Putting it on a window

    static func set(_ spec: ToolbarSpec, frameID: String) throws {
        for item in spec.items where item.key != "space" { _ = try image(for: item) }
        let window = try FrameWindow.find(frameID)
        if let current = window.toolbar as? WidgetToolbar {
            current.update(spec)
            return
        }
        let toolbar = WidgetToolbar(frameID: frameID, spec: spec)
        // EmacsWindow releases its toolbar once by hand when it closes, on top
        // of the usual release. This retain is the one it gives back.
        _ = Unmanaged.passRetained(toolbar)
        window.toolbarStyle = .unified
        window.toolbar = toolbar
        // Toolbars with one identifier share their visibility, and Emacs hides
        // a toolbar before it strips it.
        toolbar.isVisible = true
    }

    static func remove(frameID: String) throws {
        let window = try FrameWindow.find(frameID)
        guard let toolbar = window.toolbar as? WidgetToolbar else { return }
        window.toolbar = nil
        Unmanaged.passUnretained(toolbar).release()
    }

    static func on(frameID: String) throws -> WidgetToolbar {
        guard let toolbar = try FrameWindow.find(frameID).toolbar as? WidgetToolbar else {
            throw LispError("frame \(frameID) has no widget toolbar")
        }
        return toolbar
    }

    private func update(_ newSpec: ToolbarSpec) {
        let sameItems = spec.items.map(\.key) == newSpec.items.map(\.key)
        if spec.display != newSpec.display { displayMode = newSpec.display.mode }
        spec = newSpec
        if sameItems {
            for item in items { configure(item) }
        } else {
            while !items.isEmpty { removeItem(at: 0) }
            for (index, item) in newSpec.items.enumerated() {
                insertItem(withItemIdentifier: item.identifier, at: index)
            }
        }
    }

    // MARK: Items

    private static func image(for item: ToolbarSpec.Item) throws -> NSImage {
        let name = item.symbol ?? ""
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: item.label) else {
            throw LispError("no SF Symbol named \"\(name)\" (toolbar item \(item.key))")
        }
        guard let tint = item.tint else { return image }
        guard let rgb = UInt32(tint.dropFirst(), radix: 16), tint.count == 7 else {
            throw LispError("bad colour \"\(tint)\" (toolbar item \(item.key))")
        }
        let channel = { (shift: UInt32) in CGFloat((rgb >> shift) & 0xFF) / 255 }
        let color = NSColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
        return image.withSymbolConfiguration(.init(paletteColors: [color])) ?? image
    }

    private func configure(_ item: NSToolbarItem) {
        guard let new = spec.items.first(where: { $0.identifier == item.itemIdentifier }),
              new.key != "space"
        else { return }
        item.label = new.label ?? new.key
        item.toolTip = new.help
        item.image = try? Self.image(for: new)
        item.badge = new.badge.map { text in
            if text.isEmpty { return .indicator }
            if let count = Int(text) { return .count(count) }
            return .text(text)
        }
    }

    @objc private func pressed(_ sender: NSToolbarItem) {
        Channel.send(ToolbarEvent(frame: frameID, item: sender.itemIdentifier.rawValue))
    }

    /// Press a button from Lisp, for tests.
    func press(_ key: String) throws {
        guard let item = items.first(where: { $0.itemIdentifier.rawValue == key }), let action = item.action else {
            throw LispError("no toolbar item \(key)")
        }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.isBordered = true
        item.target = self
        item.action = #selector(pressed)
        configure(item)
        return item
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        spec.items.map(\.identifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        spec.items.map(\.identifier)
    }

    // MARK: Emacs's own tool bar code
    //
    // If `tool-bar-mode' comes on while this toolbar is up, Emacs takes it for
    // its own and sends these. Without them Emacs would crash.

    @objc func clearActive() {}
    @objc func clearAll() {}
    @objc func changed() -> Bool { false }
    @objc(addDisplayItemWithImage:idx:tag:labelText:helpText:enabled:)
    func addDisplayItem(image: NSImage?, idx: Int32, tag: Int32, label: NSString?, help: NSString?, enabled: Bool) {}
}
