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
    private var root: FileNode?
    /// Every tree shown so far, so that going back to a project finds the
    /// folders open as they were.
    private var trees: [String: FileNode] = [:]
    private var hidden: [String] = []
    private var watcher: FolderWatcher?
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
        outline.menu = NSMenu()
        outline.menu?.delegate = self
        outline.setAccessibilityLabel("Files")
        outline.onKey = { [weak self] in self?.handle($0) }

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view = scroll
    }

    // MARK: What it shows

    func show(root path: String, file: String?, hidden: [String]) {
        let isNewTree = root?.path != path || self.hidden != hidden
        let isNewFile = self.file != file
        self.hidden = hidden
        self.file = file
        if isNewTree || watcher == nil {
            cancelEdit()
            root = trees[path] ?? FileNode(path: path, isDirectory: true)
            trees[path] = root
            root?.isExpanded = true
            reload()
            watcher = FolderWatcher(path: path) { [weak self] in self?.reload(folders: $0) }
        }
        if isNewTree || isNewFile { reveal() }
    }

    func stopWatching() { watcher = nil }

    func focus() {
        if outline.selectedRow < 0, outline.numberOfRows > 1 {
            outline.selectRowIndexes([1], byExtendingSelection: false)
        }
        view.window?.makeFirstResponder(outline)
    }

    /// Read every open folder again.
    func reload() {
        guard edited == nil, let root else { return }
        let selected = (outline.item(atRow: outline.selectedRow) as? FileNode)?.path
        load(root)
        outline.reloadData()
        expand(root)
        select(selected)
        if isFileMissing { reveal() }
    }

    private func reload(folders: [String]) {
        guard edited == nil, folders.contains(where: { node(at: $0)?.isLoaded == true }) else { return }
        reload()
    }

    private func load(_ node: FileNode) {
        node.load(hiding: hidden)
        for child in node.children where child.isLoaded { load(child) }
    }

    private func expand(_ node: FileNode) {
        guard node.isExpanded else { return }
        outline.expandItem(node)
        for child in node.children where child.isDirectory { expand(child) }
    }

    private func node(at path: String) -> FileNode? {
        guard let root else { return nil }
        if path == root.path { return root }
        return root.components(to: path)?.reduce(root) { node, name in
            node?.children.first { $0.name == name }
        }
    }

    private func select(_ path: String?) {
        let row = path.flatMap(node(at:)).map(outline.row(forItem:)) ?? -1
        outline.selectRowIndexes(row < 0 ? [] : [row], byExtendingSelection: false)
    }

    /// Open the folders above the frame's file and select it.
    private func reveal() {
        // Moving the selection would close a name that is being edited.
        isFileMissing = edited != nil
        if isFileMissing { return }
        guard let root, let file, let names = root.components(to: file) else {
            outline.deselectAll(nil)
            return
        }
        var node = root
        for name in names {
            outline.expandItem(node)
            guard let child = node.children.first(where: { $0.name == name }) else {
                isFileMissing = true
                outline.deselectAll(nil)
                return
            }
            node = child
        }
        select(file)
        outline.scrollRowToVisible(outline.selectedRow)
    }

    // MARK: Rows

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? FileNode else { return root == nil ? 0 : 1 }
        if !node.isLoaded { node.load(hiding: hidden) }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? FileNode)?.children[index] ?? root!
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as! FileNode).isDirectory && !(item as! FileNode).isPlaceholder
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item as? FileNode === root }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item as? FileNode !== root }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool { item as? FileNode !== root }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        item as? FileNode !== root
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        (notification.userInfo?["NSObject"] as? FileNode)?.isExpanded = true
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        (notification.userInfo?["NSObject"] as? FileNode)?.isExpanded = false
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? FileNode, node !== root, !node.isPlaceholder else { return nil }
        return NSURL(fileURLWithPath: node.path)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        let node = item as! FileNode
        let identifier = NSUserInterfaceItemIdentifier(node === root ? "root" : "file")
        let cell = outline.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
            ?? makeCell(identifier, hasImage: node !== root)
        cell.textField?.stringValue = node.name
        cell.textField?.isEditable = false
        cell.imageView?.image = NSImage(systemSymbolName: Self.symbol(for: node), accessibilityDescription: nil)
        cell.toolTip = node.path
        return cell
    }

    private func makeCell(_ identifier: NSUserInterfaceItemIdentifier, hasImage: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let text = NameField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.delegate = self
        text.translatesAutoresizingMaskIntoConstraints = false
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(text)
        cell.textField = text
        NSLayoutConstraint.activate([
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
        ])
        guard hasImage else {
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            return cell
        }
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(image)
        cell.imageView = image
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 18),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 5),
        ])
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

    // MARK: Clicks and keys

    @objc private func clicked() {
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
        activate(node)
    }

    private func activate(_ node: FileNode) {
        if node === root { return }
        if !node.isDirectory {
            focusText()
            request(.open, node.path, nil)
        } else if outline.isItemExpanded(node) {
            outline.animator().collapseItem(node)
        } else {
            outline.animator().expandItem(node)
        }
    }

    private func focusText() { (view.window?.contentView as? SidebarContentView)?.focusText() }

    /// Row 0 is the name of the project, which nothing can select.
    private func move(to row: Int) {
        guard (1..<outline.numberOfRows).contains(row) else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    /// Handle a key in the tree. Emacs gets every key that means nothing here,
    /// and the focus with it, so `M-x' works wherever the focus is.
    private func handle(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let node = outline.item(atRow: outline.selectedRow) as? FileNode
        switch (event.specialKey, modifiers) {
        case (.upArrow, []): move(to: outline.selectedRow - 1)
        case (.downArrow, []): move(to: outline.selectedRow + 1)
        case (.leftArrow, []):
            if let node, outline.isItemExpanded(node) {
                outline.animator().collapseItem(node)
            } else if let node {
                move(to: outline.row(forItem: node.parent))
            }
        case (.rightArrow, []):
            if let node, node.isDirectory, !outline.isItemExpanded(node) {
                outline.animator().expandItem(node)
            } else if let node, !node.children.isEmpty {
                move(to: outline.selectedRow + 1)
            }
        case (.carriageReturn, []), (.enter, []):
            if let node { activate(node) }
        case (.f2, []):
            if let node { edit(node) }
        case (.delete, .command):
            if let node { request(.trash, node.path, nil) }
        case _ where event.keyCode == 53 && modifiers.isEmpty:  // Escape
            focusText()
        default:
            focusText()
            (view.window?.delegate as? NSView)?.keyDown(with: event)
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let root else { return }
        let node = outline.item(atRow: outline.clickedRow) as? FileNode ?? root
        let folder = node.isDirectory ? node : node.parent ?? root
        func add(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
            let item = ActionMenuItem(title: title, action: action)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        add("New File", "doc.badge.plus") { [weak self] in self?.editNew(in: folder, isDirectory: false) }
        add("New Folder", "folder.badge.plus") { [weak self] in self?.editNew(in: folder, isDirectory: true) }
        menu.addItem(.separator())
        if node !== root {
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
    }

    // MARK: Names

    private func editNew(in folder: FileNode, isDirectory: Bool) {
        cancelEdit()
        outline.expandItem(folder)
        let node = folder.addPlaceholder(isDirectory: isDirectory)
        outline.insertItems(at: [0], inParent: folder)
        edit(node)
    }

    private func edit(_ node: FileNode) {
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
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

    private func cancelEdit() {
        guard edited != nil else { return }
        isEditCancelled = true
        view.window?.makeFirstResponder(outline)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation):
            cancelEdit()
        case #selector(NSResponder.insertNewline), #selector(NSResponder.insertTab):
            // A text field that ends by itself passes Return on to the window,
            // and the tree would take it as a key of its own.
            view.window?.makeFirstResponder(outline)
        default:
            return false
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
            if !isUnchanged {
                if !node.isDirectory { focusText() }
                request(node.isDirectory ? .newFolder : .newFile, folder.childPath(name), nil)
            }
        } else if !isUnchanged, let folder = node.parent {
            request(.rename, node.path, folder.childPath(name))
        }
        // The disk may have changed while the name was open.
        DispatchQueue.main.async { [weak self] in
            self?.reload()
        }
    }
}

// macOS offers some keys, such as the arrows, to every view in the window and
// then to the menu bar, before the view with the focus gets them. The menu bar
// of Emacs takes every key it is offered and sends it to the text. So the view
// with the focus must take its keys when it is offered them.

private final class FileOutlineView: NSOutlineView {
    var onKey: (NSEvent) -> Void = { _ in }

    override func keyDown(with event: NSEvent) { onKey(event) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // This offers it to the name field, if one is open.
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        onKey(event)
        return true
    }
}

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
