import AppKit

/// The file that the frame shows, if it is in none of its folders.
struct SidebarGuestSpec: Decodable, Equatable {
    struct Button: Decodable, Equatable {
        let label: String
        let symbol: String
        let command: String
    }

    let name: String
    let path: String
    let project: String
    let buttons: [Button]
}

/// What a sidebar without folders offers.
struct SidebarWelcomeSpec: Decodable, Equatable {
    struct Button: Decodable, Equatable {
        let label: String
        let command: String
    }

    struct Folder: Decodable, Equatable {
        let name: String
        let path: String
    }

    let title: String
    let buttons: [Button]
    let recent: [Folder]
}

/// A button that runs a closure. It never takes the keyboard from Emacs.
private final class ActionButton: NSButton {
    private let run: () -> Void

    init(title: String = "", image: NSImage? = nil, run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        self.title = title
        self.image = image
        imagePosition = title.isEmpty ? .imageOnly : image == nil ? .noImage : .imageLeading
        target = self
        action = #selector(pressed)
        refusesFirstResponder = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed() { run() }
}

/// A card at the bottom of the sidebar for a file from another project. The
/// tree above it stays as it is.
final class SidebarGuest: NSView {
    private let run: (String) -> Void
    private let name = NSTextField(labelWithString: "")
    private let project = NSTextField(labelWithString: "")
    private let buttons = NSStackView()
    private let margin = NSEdgeInsets(top: 6, left: 10, bottom: 10, right: 10)

    var spec: SidebarGuestSpec? {
        didSet {
            if spec != oldValue { show() }
        }
    }

    init(run: @escaping (String) -> Void) {
        self.run = run
        super.init(frame: .zero)
        name.lineBreakMode = .byTruncatingMiddle
        project.font = .preferredFont(forTextStyle: .subheadline)
        project.textColor = .secondaryLabelColor
        project.lineBreakMode = .byTruncatingTail
        for text in [name, project] {
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            text.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        let texts = NSStackView(views: [name, project])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        buttons.spacing = 0
        // Without this, the texts take only the room that they need.
        texts.setHuggingPriority(.init(1), for: .horizontal)
        buttons.setHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [texts, buttons])
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin.left + 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin.right - 6),
            row.topAnchor.constraint(equalTo: topAnchor, constant: margin.top + 7),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -margin.bottom - 7),
            texts.widthAnchor.constraint(equalTo: name.widthAnchor),
            texts.widthAnchor.constraint(equalTo: project.widthAnchor),
        ])
        setAccessibilityLabel("File from another project")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSRect(
            x: margin.left, y: isFlipped ? margin.top : margin.bottom,
            width: bounds.width - margin.left - margin.right, height: bounds.height - margin.top - margin.bottom)
        NSColor.quaternarySystemFill.setFill()
        NSBezierPath(roundedRect: card, xRadius: 8, yRadius: 8).fill()
    }

    private func show() {
        isHidden = spec == nil
        guard let spec else { return }
        name.stringValue = spec.name
        project.stringValue = "From \(spec.project)"
        toolTip = spec.path
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in spec.buttons {
            let image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.label)
            let button = ActionButton(image: image) { [run] in run(item.command) }
            button.toolTip = item.label
            button.bezelStyle = .accessoryBarAction
            button.showsBorderOnlyWhileMouseInside = true
            button.contentTintColor = .secondaryLabelColor
            buttons.addArrangedSubview(button)
        }
    }
}

/// What a frame without a project shows in place of a tree.
final class SidebarWelcome: NSView {
    private let run: (String) -> Void
    private let open: (String) -> Void
    private let stack = NSStackView()

    var spec: SidebarWelcomeSpec? {
        didSet {
            if spec != oldValue { show() }
        }
    }

    init(run: @escaping (String) -> Void, open: @escaping (String) -> Void) {
        self.run = run
        self.open = open
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stack.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func show() {
        isHidden = spec == nil
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let spec else { return }

        let icon = NSImageView(image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 32, weight: .light)
        icon.contentTintColor = .tertiaryLabelColor
        let title = NSTextField(labelWithString: spec.title)
        title.font = .preferredFont(forTextStyle: .title3)
        title.textColor = .secondaryLabelColor
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(title)
        stack.setCustomSpacing(16, after: title)

        for item in spec.buttons {
            let button = ActionButton(title: item.label) { [run] in run(item.command) }
            button.bezelStyle = .push
            button.controlSize = .large
            button.lineBreakMode = .byTruncatingMiddle
            addWide(button)
        }
        guard !spec.recent.isEmpty else { return }

        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(20, after: last) }
        let header = NSTextField(labelWithString: "Recent")
        header.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        header.textColor = .secondaryLabelColor
        addWide(header)
        stack.setCustomSpacing(4, after: header)
        for folder in spec.recent {
            let image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            let button = ActionButton(title: folder.name, image: image) { [open] in open(folder.path) }
            button.toolTip = folder.path
            button.alignment = .left
            button.bezelStyle = .accessoryBar
            button.showsBorderOnlyWhileMouseInside = true
            button.lineBreakMode = .byTruncatingMiddle
            addWide(button)
            stack.setCustomSpacing(0, after: button)
        }
    }

    private func addWide(_ view: NSView) {
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
}
