import AppKit

/// One item of the sidebar's menu, or one of its buttons, as Lisp describes it.
struct SidebarItemSpec: Decodable {
    /// What an item needs to act on. Without it, the menu leaves the item out.
    enum Need: String, Decodable {
        /// One file that is not a folder.
        case document
        /// One file or folder, but not a folder at the top.
        case file
        /// The same, or several that are marked.
        case files
        /// A folder at the top, and one that the user chose.
        case top, root
        case marks, flags
    }

    struct Key: Decodable {
        let key: String
        let modifiers: [String]

        var mask: NSEvent.ModifierFlags {
            modifiers.reduce(into: []) { mask, name in
                switch name {
                case "control": mask.insert(.control)
                case "option": mask.insert(.option)
                case "command": mask.insert(.command)
                default: break
                }
            }
        }
    }

    /// Without a label, the item is a line between two groups.
    var label: String?
    var symbol: String?
    var help: String?
    var command: String?
    var key: Key?
    var needs: Need?
    var on: Bool?
    var items: [SidebarItemSpec]?

    var image: NSImage? {
        symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    }
}

/// What the menu acts on.
struct SidebarTarget {
    let title: String
    let has: Set<SidebarItemSpec.Need>
}

extension NSMenu {
    /// Fill the menu with the items that make sense for `target`. As in other
    /// context menus of the Mac, the rest are left out and not dimmed.
    func fill(_ specs: [SidebarItemSpec], for target: SidebarTarget, choose: @escaping (String) -> Void) {
        removeAllItems()
        addItem(.sectionHeader(title: target.title))
        add(specs, for: target, choose: choose)
    }

    private func add(_ specs: [SidebarItemSpec], for target: SidebarTarget, choose: @escaping (String) -> Void) {
        for spec in specs {
            if let need = spec.needs, !target.has.contains(need) { continue }
            guard let label = spec.label else {
                if let last = items.last, !last.isSeparatorItem, !last.isSectionHeader { addItem(.separator()) }
                continue
            }
            let item = ActionMenuItem(title: label) { spec.command.map(choose) }
            item.image = spec.image
            item.toolTip = spec.help
            item.state = spec.on == true ? .on : .off
            if let key = spec.key {
                item.keyEquivalent = key.key
                item.keyEquivalentModifierMask = key.mask
            }
            if let specs = spec.items {
                let submenu = NSMenu(title: label)
                submenu.add(specs, for: target, choose: choose)
                if submenu.items.isEmpty { continue }
                item.submenu = submenu
            }
            addItem(item)
        }
        if items.last?.isSeparatorItem == true { removeItem(at: items.count - 1) }
    }
}

private final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

/// The small buttons on a folder at the top. They show only while the pointer
/// is over its row, like the buttons on the section headers of Mail.
final class HoverButton: NSButton {
    let spec: SidebarItemSpec

    init(_ spec: SidebarItemSpec, target: AnyObject, action: Selector) {
        self.spec = spec
        super.init(frame: .zero)
        image = spec.image
        self.target = target
        self.action = action
        toolTip = spec.help ?? spec.label
        setAccessibilityLabel(spec.label)
        imagePosition = .imageOnly
        bezelStyle = .accessoryBarAction
        showsBorderOnlyWhileMouseInside = true
        controlSize = .small
        contentTintColor = .secondaryLabelColor
        refusesFirstResponder = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

/// Lets the keys of Emacs work while a menu of the sidebar is open.
///
/// A menu of the Mac shows the keys of its items, but a plain letter jumps to
/// the item with that name. An open menu asks the application for its events,
/// so this gives it other ones: an arrow for C-n, and Escape once a key names an
/// item, which then runs. No other menu is affected.
enum MenuKeys {
    private static weak var menu: NSMenu?
    private static var chosen: NSMenuItem?
    private static var isInstalled = false

    /// Open `menu` at a point of `view`, or a bit higher if it has no room.
    static func open(_ menu: NSMenu, at point: NSPoint, in view: NSView) {
        guard let window = view.window, let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)
        else { return }
        begin(menu)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        end()
    }

    static func begin(_ menu: NSMenu) {
        install()
        self.menu = menu
        chosen = nil
    }

    static func end() {
        menu = nil
        guard let item = chosen, let action = item.action else { return }
        chosen = nil
        NSApp.sendAction(action, to: item.target, from: item)
    }

    private static func install() {
        guard !isInstalled, let appClass = object_getClass(NSApp) else { return }
        isInstalled = true
        typealias Original = @convention(c) (
            NSApplication, Selector, UInt, NSDate?, NSString, Bool
        ) -> NSEvent?
        let selector = #selector(NSApplication.nextEvent(matching:until:inMode:dequeue:))
        guard let method = class_getInstanceMethod(appClass, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let replacement: @convention(block) (NSApplication, UInt, NSDate?, NSString, Bool) -> NSEvent? = {
            app, mask, date, mode, dequeue in
            let event = original(app, selector, mask, date, mode, dequeue)
            guard dequeue, let menu, let event, event.type == .keyDown else { return event }
            return translate(event, for: menu)
        }
        // This adds an override to EmacsApp. NSApplication itself stays as it is.
        class_replaceMethod(
            appClass, selector, imp_implementationWithBlock(replacement), method_getTypeEncoding(method))
    }

    private static func translate(_ event: NSEvent, for menu: NSMenu) -> NSEvent {
        let modifiers = event.modifierFlags.intersection([.control, .option, .command])
        let key = event.charactersIgnoringModifiers ?? ""
        if let item = item(for: key, modifiers, in: menu) {
            chosen = item
            return press("\u{1b}", 53, like: event)
        }
        switch (key, modifiers) {
        case ("n", .control): return press("\u{f701}", 125, like: event)
        case ("p", .control): return press("\u{f700}", 126, like: event)
        case ("f", .control): return press("\u{f703}", 124, like: event)
        case ("b", .control): return press("\u{f702}", 123, like: event)
        case ("g", .control): return press("\u{1b}", 53, like: event)
        default: return event
        }
    }

    private static func item(for key: String, _ modifiers: NSEvent.ModifierFlags, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            // Return belongs to the item under the highlight.
            if !key.isEmpty, key != "\r", item.keyEquivalent == key, item.keyEquivalentModifierMask == modifiers {
                return item
            }
            if let found = item.submenu.flatMap({ self.item(for: key, modifiers, in: $0) }) { return found }
        }
        return nil
    }

    private static func press(_ characters: String, _ code: UInt16, like event: NSEvent) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: event.locationInWindow, modifierFlags: [], timestamp: event.timestamp,
            windowNumber: event.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) ?? event
    }
}
