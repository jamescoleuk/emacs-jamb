import AppKit

/// What Lisp sends: everything the sidebar shows, every time.
struct SidebarSpec: Decodable {
    let visible: Bool
    let width: Double
    /// The folders to show, each with its own tree.
    let roots: [String]
    /// The file to select, if the frame shows one.
    var file: String?
    /// What the frame shows, if it is in none of the folders.
    var guest: SidebarGuestSpec?
    /// What to offer while there are no folders.
    var welcome: SidebarWelcomeSpec?
    /// Shell patterns for the names to leave out.
    let hidden: [String]
    /// Whether the newest file comes first, and not the first by name.
    let byDate: Bool
    let menu: [SidebarItemSpec]
    let buttons: [SidebarItemSpec]
}

struct SidebarEvent: Encodable {
    enum Action: String, Encodable {
        /// A click on a file shows it, and two clicks open it for editing.
        case show, open
        /// A click anywhere makes the keys act on the sidebar.
        case focus
        /// A choice from the menu, or a button of the tree.
        case command
        /// A button that has nothing to do with the tree.
        case run
        /// One of the recent projects.
        case project
        case rename
        case newFile = "new-file"
        case newFolder = "new-folder"
    }

    let widget = "sidebar"
    let frame: String
    let action: Action
    /// The path of a file, or the name of a command.
    var path = ""
    var to: String?
    /// Whether a command acts on the selected file only, and not on the marks.
    var only: Bool?
}

/// The content of a frame's window once it has a sidebar: the file tree, and
/// beside it the area where Emacs draws.
///
/// Emacs keeps its view as large as its superview, so it needs no telling when
/// the tree takes some of the room.
final class SidebarContentView: NSView {
    private let split = NSSplitViewController()
    private let sidebarItem: NSSplitViewItem
    let tree: FileTree
    private let textArea: NSView
    private var isBuilt = false

    private init(frame: NSRect, frameID: String, width: Double) {
        tree = FileTree(frameID: frameID)
        textArea = NSView(frame: frame)
        sidebarItem = NSSplitViewItem(sidebarWithViewController: tree)
        super.init(frame: frame)

        // The text sits under the title bar, but the sidebar runs up behind it.
        let page = NSView(frame: frame)
        textArea.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(textArea)
        NSLayoutConstraint.activate([
            textArea.topAnchor.constraint(equalTo: page.safeAreaLayoutGuide.topAnchor),
            textArea.bottomAnchor.constraint(equalTo: page.bottomAnchor),
            textArea.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            textArea.trailingAnchor.constraint(equalTo: page.trailingAnchor),
        ])
        let pageController = NSViewController()
        pageController.view = page

        sidebarItem.minimumThickness = 150
        sidebarItem.maximumThickness = 600
        // Lisp decides whether it shows, so dragging the edge must not hide it.
        sidebarItem.canCollapse = false
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: pageController))
        split.view.frame = bounds
        split.view.autoresizingMask = [.width, .height]
        addSubview(split.view)
        isBuilt = true
        split.splitView.setPosition(width, ofDividerAt: 0)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Emacs adds its scroll bars to the window's content view, but looks for
    /// them beside its own view. So anything it adds goes there. Another module
    /// can put a view around the one of Emacs, so that is not always the text area.
    override func addSubview(_ view: NSView) {
        guard isBuilt else { return super.addSubview(view) }
        ((window?.delegate as? NSView)?.superview ?? textArea).addSubview(view)
    }

    /// How much larger the window's content is than the area where Emacs draws.
    var surround: NSSize {
        NSSize(width: bounds.width - textArea.frame.width, height: bounds.height - textArea.frame.height)
    }

    // MARK: Putting it on a window

    static func set(_ spec: SidebarSpec, frameID: String) throws {
        let window = try FrameWindow.find(frameID)
        if let current = window.contentView as? SidebarContentView {
            current.update(spec)
        } else if spec.visible {
            install(in: window, frameID: frameID, width: spec.width).update(spec)
        }
    }

    static func on(frameID: String) throws -> SidebarContentView {
        guard let content = try FrameWindow.find(frameID).contentView as? SidebarContentView else {
            throw LispError("frame \(frameID) has no sidebar")
        }
        return content
    }

    private static func install(in window: NSWindow, frameID: String, width: Double) -> SidebarContentView {
        WindowSizing.install()
        let old = window.contentView!
        let content = SidebarContentView(frame: old.frame, frameID: frameID, width: width)
        // The new style alone would shrink the window by its title bar.
        let windowFrame = window.frame
        window.styleMask.insert(.fullSizeContentView)
        window.setFrame(windowFrame, display: false)
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        for view in old.subviews {
            content.textArea.addSubview(view)
            view.resize(withOldSuperviewSize: old.bounds.size)
        }
        content.focusText()
        return content
    }

    private func update(_ spec: SidebarSpec) {
        if sidebarItem.isCollapsed == spec.visible {
            if !spec.visible { focusText() }
            sidebarItem.isCollapsed = !spec.visible
        }
        if spec.visible {
            tree.show(spec)
        } else {
            tree.stopWatching()
        }
    }

    /// Give the keyboard to Emacs, which also reads the keys for the tree.
    func focusText() {
        guard let window, let view = window.delegate as? NSView else { return }
        window.makeFirstResponder(view)
    }
}

/// Emacs asks the window how large it must be to hold so much text. This adds
/// the room that the sidebar and the title bar take from the text.
enum WindowSizing {
    private static var isInstalled = false

    static func install() {
        guard !isInstalled, let windowClass = NSClassFromString("EmacsWindow") else { return }
        isInstalled = true
        typealias Original = @convention(c) (NSWindow, Selector, NSRect) -> NSRect
        let selector = #selector(NSWindow.frameRect(forContentRect:))
        guard let method = class_getInstanceMethod(windowClass, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let replacement: @convention(block) (NSWindow, NSRect) -> NSRect = { window, content in
            var frame = original(window, selector, content)
            if let sidebar = window.contentView as? SidebarContentView {
                frame.size.width += sidebar.surround.width
                frame.size.height += sidebar.surround.height
            }
            return frame
        }
        // This adds an override to EmacsWindow. NSWindow itself stays as it is.
        class_replaceMethod(
            windowClass, selector, imp_implementationWithBlock(replacement), method_getTypeEncoding(method))
    }
}
