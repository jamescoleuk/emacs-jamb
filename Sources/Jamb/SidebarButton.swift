import AppKit

/// The standard sidebar button of the Mac, beside the window buttons.
///
/// It is a part of the title bar and not an item of a toolbar. So it works with
/// any toolbar or with none, and it stays in its place when the sidebar goes.
final class SidebarButton: NSTitlebarAccessoryViewController {
    private let frameID: String

    private init(frameID: String, help: String) {
        self.frameID = frameID
        super.init(nibName: nil, bundle: nil)
        let button = NSButton(
            image: NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "Sidebar")!,
            target: self, action: #selector(pressed))
        button.bezelStyle = .glass
        button.borderShape = .circle
        button.imageScaling = .scaleNone
        button.toolTip = help
        // Emacs always keeps the keyboard.
        button.refusesFirstResponder = true
        view = SidebarButtonBox(button)
        layoutAttribute = .leading
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed() {
        Channel.send(SidebarEvent(frame: frameID, action: .run, path: "jamb-toggle"))
    }

    /// Put the button on a window with HELP as its tooltip, or take it away if HELP is empty.
    static func set(help: String, frameID: String) throws {
        let window = try FrameWindow.find(frameID)
        // For a window without a title bar, AppKit stops Emacs at the next line.
        guard window.styleMask.contains(.titled) else { return }
        if let index = window.titlebarAccessoryViewControllers.firstIndex(where: { $0 is SidebarButton }) {
            window.removeTitlebarAccessoryViewController(at: index)
        }
        guard !help.isEmpty else { return }
        window.addTitlebarAccessoryViewController(SidebarButton(frameID: frameID, help: help))
    }
}

/// Holds the button at the height of the window buttons, which do not sit in the
/// middle of the title bar if a toolbar shows labels.  The button is as large as
/// those of a toolbar, or smaller in a title bar without one.
private final class SidebarButtonBox: NSView {
    private let button: NSButton
    private let symbol: NSImage

    init(_ button: NSButton) {
        self.button = button
        symbol = button.image!
        super.init(frame: NSRect(x: 0, y: 0, width: 48, height: 28))
        addSubview(button)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let hasToolbar = bounds.height > 40
        let size: CGFloat = hasToolbar ? 36 : 24
        if button.frame.width != size {
            button.controlSize = hasToolbar ? .extraLarge : .regular
            button.image = symbol.withSymbolConfiguration(.init(pointSize: hasToolbar ? 17 : 12, weight: .regular))
            button.setFrameSize(NSSize(width: size, height: size))
        }
        var middle = bounds.midY
        if let close = window?.standardWindowButton(.closeButton), let bar = close.superview {
            middle = convert(NSPoint(x: 0, y: close.frame.midY), from: bar).y
        }
        button.setFrameOrigin(NSPoint(x: 6, y: (middle - size / 2).rounded()))
    }
}
