import AppKit
import UniformTypeIdentifiers

/// The file tree in the sidebar. It reads the disk itself, but it changes
/// nothing there: it asks Lisp, so that buffers follow their files.
final class FileTree: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate,
    NSMenuDelegate
{
    private let frameID: String
    private let outline = FileOutlineView()
    /// The folders at the top level, each with its own tree below.
    private var roots: [FileNode] = []
    /// Every tree shown so far, so that going back to a project finds the
    /// folders open as they were.
    private var trees: [String: FileNode] = [:]
    private var hidden: [String] = []
    private var isByDate = false
    private var menuItems: [SidebarItemSpec] = []
    private var buttonItems: [SidebarItemSpec] = []
    private lazy var guest = SidebarGuest { [weak self] in self?.send(.run, $0) }
    private lazy var welcome = SidebarWelcome(
        run: { [weak self] in self?.send(.run, $0) }, open: { [weak self] in self?.send(.project, $0) })
    private var watchers: [FolderWatcher] = []
    private var file: String?
    /// The file is still to be selected, because its row is not there yet.
    private var isFileMissing = false
    private var edited: FileNode?
    private var isEditCancelled = false

    init(frameID: String) {
        self.frameID = frameID
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let column = NSTableColumn()
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default
        outline.focusRingType = .none
        outline.allowsTypeSelect = false
        outline.floatsGroupRows = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.doubleAction = #selector(doubleClicked)
        outline.onChevron = { [weak self] in self?.send(.focus) }
        outline.menu = NSMenu()
        outline.menu?.delegate = self
        outline.setAccessibilityLabel("Files")

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        // The guest takes its room from the end of the tree, so that the rows
        // stay where they are when it comes and goes.
        let stack = NSStackView(views: [scroll, guest])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.detachesHiddenViews = true
        guest.isHidden = true
        welcome.isHidden = true
        view = NSView()
        for child in [stack, welcome] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                child.topAnchor.constraint(equalTo: view.topAnchor),
                child.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }
        for child in [scroll, guest] { child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }

    // MARK: What it shows

    func show(_ spec: SidebarSpec) {
        let isNewTree = roots.map(\.path) != spec.roots || hidden != spec.hidden || isByDate != spec.byDate
        let isNewFile = file != spec.file
        hidden = spec.hidden
        isByDate = spec.byDate
        file = spec.file
        welcome.spec = spec.welcome
        if guest.spec != spec.guest {
            guest.spec = spec.guest
            // The tree must have its new height before it scrolls to the file.
            view.layoutSubtreeIfNeeded()
        }
        menuItems = spec.menu
        buttonItems = spec.buttons
        if isNewTree || watchers.isEmpty {
            endEdit(cancelled: true)
            roots = spec.roots.map { path in
                if let tree = trees[path] { return tree }
                let tree = FileNode(path: path, isDirectory: true)
                tree.isExpanded = true
                trees[path] = tree
                return tree
            }
            reload()
            watchers = spec.roots.map { path in
                FolderWatcher(path: path) { [weak self] in self?.reload(folders: $0) }
            }
        }
        if isNewTree || isNewFile { reveal() }
    }

    func stopWatching() { watchers = [] }

    /// Read every open folder again.
    func reload() {
        guard edited == nil else { return }
        let row = outline.selectedRow
        let selected = outline.item(atRow: row)
        roots.forEach(load)
        outline.reloadData()
        roots.forEach(expand)
        if let selected {
            // If the file is gone, the row that takes its place is the next best.
            let newRow = outline.row(forItem: selected)
            select(row: newRow >= 0 ? newRow : hasKeyboard ? min(row, outline.numberOfRows - 1) : -1)
        }
        if isFileMissing { reveal() }
    }

    private func reload(folders: [String]) {
        let isShown = roots.contains { root in folders.contains { root.node(at: $0)?.isLoaded == true } }
        if isShown { reload() }
    }

    private func load(_ node: FileNode) {
        node.load(hiding: hidden, byDate: isByDate)
        for child in node.children where child.isLoaded { load(child) }
    }

    private func expand(_ node: FileNode) {
        guard node.isExpanded else { return }
        outline.expandItem(node)
        for child in node.children where child.isDirectory { expand(child) }
    }

    private func isRoot(_ item: Any) -> Bool { roots.contains { $0 === item as? FileNode } }

    private func select(row: Int) {
        outline.selectRowIndexes(row < 0 ? [] : [row], byExtendingSelection: false)
        if row >= 0 { outline.scrollRowToVisible(row) }
    }

    /// Open the folders above the frame's file and select it.
    private func reveal() {
        // Moving the selection would close a name that is being edited.
        isFileMissing = edited != nil
        if isFileMissing { return }
        guard let file, holder(of: file) != nil else {
            outline.deselectAll(nil)
            return
        }
        isFileMissing = !reveal(file)
        if isFileMissing { outline.deselectAll(nil) }
    }

    /// The root that has `path`. If one is inside another, that is the nearest.
    private func holder(of path: String) -> FileNode? {
        roots.filter { $0.path == path || $0.components(to: path) != nil }.max { $0.path.count < $1.path.count }
    }

    /// Open the folders above `path` and select it. False if it has no row.
    func reveal(_ path: String) -> Bool {
        guard var node = holder(of: path) else { return false }
        for name in node.components(to: path) ?? [] {
            outline.expandItem(node)
            guard let child = node.children.first(where: { $0.name == name }) else { return false }
            node = child
        }
        select(row: outline.row(forItem: node))
        return true
    }

    // MARK: Rows

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? FileNode else { return roots.count }
        if !node.isLoaded { node.load(hiding: hidden, byDate: isByDate) }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? FileNode)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as! FileNode).isDirectory && !(item as! FileNode).isPlaceholder
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { isRoot(item) }

    // One root on its own is only a title, so it has nothing to open or close.

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        roots.count > 1 || !isRoot(item)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        roots.count > 1 || !isRoot(item)
    }

    /// A click below the last row leaves the selection as it is.
    func outlineView(
        _ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposed: IndexSet
    ) -> IndexSet {
        proposed.isEmpty ? outline.selectedRowIndexes : proposed
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = FileRowView()
        row.hasKeyboard = hasKeyboard
        return row
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        (notification.userInfo?["NSObject"] as? FileNode)?.isExpanded = true
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        (notification.userInfo?["NSObject"] as? FileNode)?.isExpanded = false
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? FileNode, !isRoot(node), !node.isPlaceholder else { return nil }
        return NSURL(fileURLWithPath: node.path)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        let node = item as! FileNode
        let identifier = NSUserInterfaceItemIdentifier(isRoot(node) ? "root" : "file")
        let cell = outline.makeView(withIdentifier: identifier, owner: self) as? FileCell
            ?? makeCell(identifier, isRoot: isRoot(node))
        cell.mark = node.mark
        cell.hasChevron = isRoot(node) && roots.count > 1
        cell.textField?.stringValue = node.name
        cell.textField?.isEditable = false
        cell.imageView?.image = NSImage(systemSymbolName: Self.symbol(for: node), accessibilityDescription: nil)
        cell.toolTip = node.path
        return cell
    }

    private func makeCell(_ identifier: NSUserInterfaceItemIdentifier, isRoot: Bool) -> FileCell {
        let cell = FileCell(identifier: identifier, hasImage: !isRoot, delegate: self)
        if isRoot {
            cell.hoverButtons = buttonItems.map { HoverButton($0, target: self, action: #selector(pressed)) }
        }
        return cell
    }

    private static func symbol(for node: FileNode) -> String {
        if node.isDirectory { return "folder" }
        guard let type = UTType(filenameExtension: (node.path as NSString).pathExtension) else { return "doc" }
        let symbols: [(UTType, String)] = [
            (.image, "photo"), (.audiovisualContent, "film"), (.audio, "waveform"), (.archive, "doc.zipper"),
            (.pdf, "doc.richtext"), (.sourceCode, "chevron.left.forwardslash.chevron.right"), (.text, "doc.text"),
        ]
        return symbols.first { type.conforms(to: $0.0) }?.1 ?? "doc"
    }

    // MARK: Clicks and commands

    @objc private func clicked() {
        let node = outline.item(atRow: outline.clickedRow) as? FileNode
        if let node, node.isDirectory { toggle(node) }
        if let node, !node.isDirectory { send(.show, node.path) } else { send(.focus) }
    }

    @objc private func doubleClicked() {
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
        if node.isDirectory { toggle(node) } else { send(.open, node.path) }
    }

    private func send(_ action: SidebarEvent.Action, _ path: String = "", to: String? = nil, only: Bool? = nil) {
        Channel.send(SidebarEvent(frame: frameID, action: action, path: path, to: to, only: only))
    }

    private func toggle(_ node: FileNode) { setExpanded(node, !outline.isItemExpanded(node)) }

    private func setExpanded(_ node: FileNode, _ isExpanded: Bool) {
        guard node.isDirectory else { return }
        if isExpanded { outline.animator().expandItem(node) } else { outline.animator().collapseItem(node) }
    }

    /// What the keys do. Emacs reads the keys, because it always has the
    /// keyboard, and its keymap calls these.
    enum Command: String {
        case focus, unfocus, move, first, last, enter, leave, up, toggle, fold, rename, reload, menu
        case foldAll = "fold-all"
        case unmarkAll = "unmark-all"
        case pageDown = "page-down"
        case pageUp = "page-up"
        case newFile = "new-file"
        case newFolder = "new-folder"
    }

    /// Whether the keys act on the tree. The selected row shows it.
    private var hasKeyboard = false {
        didSet {
            outline.enumerateAvailableRowViews { view, _ in (view as? FileRowView)?.hasKeyboard = self.hasKeyboard }
        }
    }

    private var selected: FileNode? { outline.item(atRow: outline.selectedRow) as? FileNode }

    /// What Lisp learns about a row. The path of a folder ends in a slash.
    struct Row: Encodable {
        let path: String
        let mark: FileNode.Mark?
        let root: Bool
        let selected: Bool
    }

    var rows: [Row] {
        (0..<outline.numberOfRows).compactMap { row in
            guard let node = outline.item(atRow: row) as? FileNode else { return nil }
            return Row(
                path: node.isDirectory ? node.path + "/" : node.path, mark: node.mark, root: isRoot(node),
                selected: row == outline.selectedRow)
        }
    }

    /// Mark some rows, or take their marks away. The folders at the top have none.
    func mark(rows: [Int], _ mark: FileNode.Mark?) {
        for row in rows {
            guard let node = outline.item(atRow: row) as? FileNode, !isRoot(node) else { continue }
            node.mark = mark
            (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCell)?.mark = mark
        }
    }

    private func unmark(below node: FileNode) {
        node.mark = nil
        node.children.forEach(unmark)
    }

    func perform(_ command: Command, count: Int) {
        let row = outline.selectedRow
        let page = max(1, Int(outline.visibleRect.height / (outline.rowHeight + outline.intercellSpacing.height)) - 1)
        switch command {
        case .focus:
            hasKeyboard = true
            if row < 0 { move(to: 0) }
        case .unfocus: hasKeyboard = false
        case .move: move(to: row + count)
        case .pageDown: move(to: row + page)
        case .pageUp: move(to: row - page)
        case .first: move(to: 0)
        case .last: move(to: .max)
        case .enter:
            guard let selected else { return }
            if selected.isDirectory, !outline.isItemExpanded(selected) {
                setExpanded(selected, true)
            } else if !selected.children.isEmpty {
                move(to: row + 1)
            }
        case .leave:
            guard let selected else { return }
            if outline.isItemExpanded(selected), roots.count > 1 || !isRoot(selected) {
                setExpanded(selected, false)
            } else if let parent = selected.parent {
                move(to: outline.row(forItem: parent))
            }
        case .up: if let parent = selected?.parent { move(to: outline.row(forItem: parent)) }
        case .toggle: if let selected { toggle(selected) }
        case .fold:
            guard let selected, let folder = selected.isDirectory ? selected : selected.parent else { return }
            if folder !== selected { move(to: outline.row(forItem: folder)) }
            toggle(folder)
        case .foldAll:
            var top = selected
            while let node = top, !isRoot(node), let parent = node.parent, !isRoot(parent) { top = parent }
            for root in roots { root.children.forEach { outline.collapseItem($0, collapseChildren: true) } }
            if let top { move(to: outline.row(forItem: top)) }
        case .unmarkAll:
            roots.forEach(unmark)
            mark(rows: Array(0..<outline.numberOfRows), nil)
        case .rename: if let selected { edit(selected) }
        case .newFile: editNew(isDirectory: false, beside: selected)
        case .newFolder: editNew(isDirectory: true, beside: selected)
        case .reload: reload()
        case .menu:
            // Lisp waits for this call, so the menu opens after it. A block on
            // the main queue would stop that queue until the menu closes.
            RunLoop.main.perform { [weak self] in self?.openMenu() }
        }
    }

    private func move(to row: Int) {
        guard outline.numberOfRows > 0 else { return }
        select(row: min(max(row, 0), outline.numberOfRows - 1))
    }

    private func focusText() { (view.window?.contentView as? SidebarContentView)?.focusText() }

    // MARK: Menu

    /// A click on a marked file means all the marked files, as a click in a
    /// selection does on the Mac. A click elsewhere means that row alone.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode ?? roots.first else { return }
        fill(menu, for: node, withMarks: node.mark == .marked)
    }

    func menuWillOpen(_ menu: NSMenu) { MenuKeys.begin(menu) }

    func menuDidClose(_ menu: NSMenu) { MenuKeys.end() }

    /// Open the menu on the selected row, for the keyboard.
    private func openMenu() {
        guard let selected else { return }
        let menu = NSMenu()
        fill(menu, for: selected, withMarks: true)
        let cell = outline.frameOfCell(atColumn: 0, row: outline.selectedRow)
        MenuKeys.open(menu, at: NSPoint(x: cell.minX, y: cell.maxY + 2), in: outline)
    }

    private func fill(_ menu: NSMenu, for node: FileNode, withMarks: Bool) {
        let shown = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? FileNode }
        let marked = withMarks ? shown.filter { $0.mark == .marked } : []
        let nodes = marked.isEmpty ? [node] : marked
        var has: Set<SidebarItemSpec.Need> = []
        if !nodes.contains(where: isRoot) {
            has.insert(.files)
            if nodes.count == 1 { has.insert(.file) }
        }
        if nodes.count == 1, !nodes[0].isDirectory { has.insert(.document) }
        if nodes.count == 1, isRoot(nodes[0]) { has.insert(.top) }
        if shown.contains(where: { $0.mark != nil }) { has.insert(.marks) }
        if shown.contains(where: { $0.mark == .flagged }) { has.insert(.flags) }
        let title = nodes.count == 1 ? nodes[0].name : "\(nodes.count) Marked Files"
        menu.fill(menuItems, for: SidebarTarget(title: title, has: has)) { [weak self] command in
            self?.choose(command, on: node, only: marked.isEmpty)
        }
    }

    /// Run a command of Lisp on a row, which it knows as the selected one.
    private func choose(_ command: String, on node: FileNode, only: Bool) {
        select(row: outline.row(forItem: node))
        send(.command, command, only: only)
    }

    @objc private func pressed(_ button: HoverButton) {
        guard let node = outline.item(atRow: outline.row(for: button)) as? FileNode,
              let command = button.spec.command
        else { return }
        guard command == "emacs-widgets-sidebar-open-menu" else { return choose(command, on: node, only: true) }
        let menu = NSMenu()
        fill(menu, for: node, withMarks: false)
        MenuKeys.open(menu, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 4 : -4), in: button)
    }

    // MARK: Names

    private func editNew(isDirectory: Bool, beside node: FileNode?) {
        guard let node = node ?? roots.first, let folder = node.isDirectory ? node : node.parent else { return }
        endEdit(cancelled: true)
        outline.expandItem(folder)
        let placeholder = folder.addPlaceholder(isDirectory: isDirectory)
        outline.insertItems(at: [0], inParent: folder)
        edit(placeholder)
    }

    private func edit(_ node: FileNode) {
        let row = outline.row(forItem: node)
        guard row >= 0, !isRoot(node) else { return }
        outline.scrollRowToVisible(row)
        guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField
        else { return }
        edited = node
        isEditCancelled = false
        field.isEditable = true
        view.window?.makeFirstResponder(field)
        // Leave the extension out of the selection, as Finder does.
        let stem = node.isDirectory ? node.name : (node.name as NSString).deletingPathExtension
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
    }

    private func endEdit(cancelled: Bool) {
        guard edited != nil else { return }
        isEditCancelled = cancelled
        focusText()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation): endEdit(cancelled: true)
        // A text field that ends by itself also passes Return on to the window.
        case #selector(NSResponder.insertNewline), #selector(NSResponder.insertTab): endEdit(cancelled: false)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let node = edited, let field = notification.object as? NSTextField else { return }
        edited = nil
        field.isEditable = false
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        field.stringValue = node.name
        let isUnchanged = isEditCancelled || name.isEmpty || name == node.name
        if node.isPlaceholder, let folder = node.parent {
            folder.removePlaceholder()
            outline.removeItems(at: [0], inParent: folder)
            if !isUnchanged { send(node.isDirectory ? .newFolder : .newFile, folder.childPath(name)) }
        } else if !isUnchanged, let folder = node.parent {
            send(.rename, node.path, to: folder.childPath(name))
        }
        // The disk may have changed while the name was open.
        DispatchQueue.main.async { [weak self] in
            self?.reload()
        }
    }
}

/// Emacs keeps the keyboard even while its keys act on the tree. So every key
/// reaches Emacs in the usual way, and a click here never takes the keyboard.
private final class FileOutlineView: NSOutlineView {
    var onChevron: () -> Void = {}

    override var acceptsFirstResponder: Bool { false }

    /// The chevrons are buttons of their own, so a click on one is not a click
    /// on its row.
    override func makeView(withIdentifier identifier: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        let view = super.makeView(withIdentifier: identifier, owner: owner)
        if identifier == NSOutlineView.disclosureButtonIdentifier, let button = view as? NSButton {
            button.target = self
            button.action = #selector(chevronClicked)
        }
        return view
    }

    @objc private func chevronClicked(_ button: NSButton) {
        guard let item = item(atRow: row(for: button)) else { return }
        let isOpen = isItemExpanded(item)
        let hadSelection = selectedRow >= 0
        if isOpen { animator().collapseItem(item) } else { animator().expandItem(item) }
        // The selected row can go away with the folder that has it.
        if hadSelection, selectedRow < 0 {
            selectRowIndexes([row(forItem: item)], byExtendingSelection: false)
        }
        onChevron()
    }
}

/// An icon, a name, and a badge if the file has a mark.
private final class FileCell: NSTableCellView {
    private let badge = NSImageView()

    private let stack = NSStackView()

    private var trailing: NSLayoutConstraint!

    var mark: FileNode.Mark? { didSet { showMark() } }

    /// If there are several roots, macOS shows a chevron at the right of each
    /// one while the pointer is over it. The buttons must not be under it.
    var hasChevron = false { didSet { trailing.constant = hasChevron ? -26 : -4 } }

    var hoverButtons: [NSButton] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            for button in hoverButtons {
                button.isHidden = true
                stack.addArrangedSubview(button)
                stack.setCustomSpacing(0, after: button)
            }
            updateTrackingAreas()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard !hoverButtons.isEmpty else { return }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { showButtons(true) }

    override func mouseExited(with event: NSEvent) { showButtons(false) }

    private func showButtons(_ isShown: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.allowsImplicitAnimation = true
            hoverButtons.forEach { $0.isHidden = !isShown }
        }
    }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { showMark() } }

    init(identifier: NSUserInterfaceItemIdentifier, hasImage: Bool, delegate: NSTextFieldDelegate) {
        super.init(frame: .zero)
        self.identifier = identifier
        let text = NameField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.delegate = delegate
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        textField = text
        var views: [NSView] = [text, badge]
        if hasImage {
            let image = NSImageView()
            image.widthAnchor.constraint(equalToConstant: 18).isActive = true
            imageView = image
            views.insert(image, at: 0)
        }
        views.forEach(stack.addArrangedSubview)
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        trailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            trailing,
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        showMark()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func showMark() {
        badge.isHidden = mark == nil
        guard let mark else { return }
        let isFlagged = mark == .flagged
        badge.image = NSImage(
            systemSymbolName: isFlagged ? "trash.fill" : "checkmark.circle.fill",
            accessibilityDescription: isFlagged ? "To delete" : "Marked")
        badge.contentTintColor = backgroundStyle == .emphasized
            ? .alternateSelectedControlTextColor : isFlagged ? .systemRed : .controlAccentColor
    }
}

/// A row that shows whether the keys act on the tree, as a focused list does.
private final class FileRowView: NSTableRowView {
    var hasKeyboard = false {
        didSet { isEmphasized = hasKeyboard }
    }

    /// The table sets this from its own focus, which it never has.
    override var isEmphasized: Bool {
        get { super.isEmphasized }
        set { super.isEmphasized = hasKeyboard && window?.isKeyWindow == true }
    }
}

/// macOS offers some keys, such as the arrows, to every view in the window and
/// then to the menu bar, before the view with the focus gets them. The menu bar
/// of Emacs takes every key it is offered and sends it to the text. So the field
/// must take its keys when it is offered them.
private final class NameField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let editor = currentEditor() else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // Emacs has no ordinary Edit menu to give these keys their meaning.
        switch (event.charactersIgnoringModifiers, modifiers) {
        case ("x", .command): editor.cut(nil)
        case ("c", .command): editor.copy(nil)
        case ("v", .command): editor.paste(nil)
        case ("a", .command): editor.selectAll(nil)
        case ("z", .command): editor.undoManager?.undo()
        default: editor.keyDown(with: event)
        }
        return true
    }
}
