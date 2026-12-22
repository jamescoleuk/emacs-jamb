import AppKit
import UniformTypeIdentifiers

/// The file tree in the sidebar. It reads the disk itself, but it changes
/// nothing there: it asks Lisp, so that buffers follow their files.
final class FileTree: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate,
    NSMenuDelegate
{
    typealias Request = (SidebarEvent.Action, _ path: String, _ destination: String?) -> Void

    private let request: Request
    private let outline = FileOutlineView()
    /// The folders at the top level, each with its own tree below.
    private var roots: [FileNode] = []
    /// Every tree shown so far, so that going back to a project finds the
    /// folders open as they were.
    private var trees: [String: FileNode] = [:]
    private var hidden: [String] = []
    private var isByDate = false
    /// Whether the user chose the roots. If not, they follow the project.
    private var isPinned = false
    private var watchers: [FolderWatcher] = []
    private var file: String?
    /// The file is still to be selected, because its row is not there yet.
    private var isFileMissing = false
    private var edited: FileNode?
    private var isEditCancelled = false

    init(request: @escaping Request) {
        self.request = request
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
        outline.onChevron = { [weak self] in self?.request(.focus, "", nil) }
        outline.menu = NSMenu()
        outline.menu?.delegate = self
        outline.setAccessibilityLabel("Files")

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view = scroll
    }

    // MARK: What it shows

    func show(_ spec: SidebarSpec) {
        let isNewTree = roots.map(\.path) != spec.roots || hidden != spec.hidden || isByDate != spec.byDate
        let isNewFile = file != spec.file
        hidden = spec.hidden
        isByDate = spec.byDate
        file = spec.file
        isPinned = spec.pinned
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
            ?? FileCell(identifier: identifier, hasImage: !isRoot(node), delegate: self)
        cell.mark = node.mark
        cell.textField?.stringValue = node.name
        cell.textField?.isEditable = false
        cell.imageView?.image = NSImage(systemSymbolName: Self.symbol(for: node), accessibilityDescription: nil)
        cell.toolTip = node.path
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
        if let node, !node.isDirectory { request(.show, node.path, nil) } else { request(.focus, "", nil) }
    }

    @objc private func doubleClicked() {
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
        if node.isDirectory { toggle(node) } else { request(.open, node.path, nil) }
    }

    private func toggle(_ node: FileNode) { setExpanded(node, !outline.isItemExpanded(node)) }

    private func setExpanded(_ node: FileNode, _ isExpanded: Bool) {
        guard node.isDirectory else { return }
        if isExpanded { outline.animator().expandItem(node) } else { outline.animator().collapseItem(node) }
    }

    /// What the keys do. Emacs reads the keys, because it always has the
    /// keyboard, and its keymap calls these.
    enum Command: String {
        case focus, unfocus, move, first, last, enter, leave, up, toggle, fold, rename, reload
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
        }
    }

    private func move(to row: Int) {
        guard outline.numberOfRows > 0 else { return }
        select(row: min(max(row, 0), outline.numberOfRows - 1))
    }

    private func focusText() { (view.window?.contentView as? SidebarContentView)?.focusText() }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
            let item = ActionMenuItem(title: title, action: action)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        if let node = outline.item(atRow: outline.clickedRow) as? FileNode ?? roots.first {
            add("New File", "doc.badge.plus") { [weak self] in self?.editNew(isDirectory: false, beside: node) }
            add("New Folder", "folder.badge.plus") { [weak self] in self?.editNew(isDirectory: true, beside: node) }
            menu.addItem(.separator())
            if !isRoot(node) {
                add("Rename", "pencil") { [weak self] in self?.edit(node) }
                add("Move to Bin", "trash") { [weak self] in self?.request(.trash, node.path, nil) }
                menu.addItem(.separator())
            }
            add("Reveal in Finder", "finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.path)])
            }
            add("Copy Path", "document.on.document") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.path, forType: .string)
            }
            menu.addItem(.separator())
            if isPinned, isRoot(node) {
                add("Remove from Sidebar", "minus.circle") { [weak self] in
                    self?.request(.removeFolder, node.path, nil)
                }
            }
        }
        add("Open Folder…", "folder") { [weak self] in self?.request(.openFolder, "", nil) }
        add("Add Folder…", "plus.circle") { [weak self] in self?.request(.addFolder, "", nil) }
        if isPinned {
            add("Follow Project", "location") { [weak self] in self?.request(.followProject, "", nil) }
        }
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
            if !isUnchanged { request(node.isDirectory ? .newFolder : .newFile, folder.childPath(name), nil) }
        } else if !isUnchanged, let folder = node.parent {
            request(.rename, node.path, folder.childPath(name))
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

    var mark: FileNode.Mark? { didSet { showMark() } }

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
        let stack = NSStackView(views: views)
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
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
