import Foundation

/// One file or folder in the tree. The outline view knows a row by its object,
/// so a node lives as long as its file does.
final class FileNode {
    let path: String
    let isDirectory: Bool
    private(set) weak var parent: FileNode?
    private(set) var children: [FileNode] = []
    private(set) var isLoaded = false
    var isExpanded = false
    /// The marks of Dired: files to act on, and files to delete.
    enum Mark: String, Codable {
        case marked = "*"
        case flagged = "D"
    }
    var mark: Mark?
    private var modified = 0.0
    /// A row for a file that does not exist until it gets a name.
    let isPlaceholder: Bool

    var name: String { isPlaceholder ? "" : (path as NSString).lastPathComponent }

    init(path: String, isDirectory: Bool, parent: FileNode? = nil, isPlaceholder: Bool = false) {
        self.path = path
        self.isDirectory = isDirectory
        self.parent = parent
        self.isPlaceholder = isPlaceholder
    }

    /// Read the folder. Files that are still there keep their nodes.
    func load(hiding hidden: [String], byDate: Bool) {
        let known = Dictionary(children.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        children = names
            .filter { name in !hidden.contains { fnmatch($0, name, 0) == 0 } }
            .map { name in
                let path = childPath(name)
                var info = stat()
                // This follows a link, so a link to a folder opens like one.
                stat(path, &info)
                let isDirectory = info.st_mode & S_IFMT == S_IFDIR
                let old = known[path].flatMap { $0.isDirectory == isDirectory ? $0 : nil }
                let node = old ?? FileNode(path: path, isDirectory: isDirectory, parent: self)
                node.modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
                return node
            }
            .sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                if byDate, $0.modified != $1.modified { return $0.modified > $1.modified }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        isLoaded = true
    }

    func childPath(_ name: String) -> String { (path as NSString).appendingPathComponent(name) }

    /// The names that lead from here to `path`, or nil if it is not below here.
    func components(to path: String) -> [String]? {
        let prefix = self.path.hasSuffix("/") ? self.path : self.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return path.dropFirst(prefix.count).split(separator: "/").map(String.init)
    }

    /// The node of `path`, if the folders that lead there are loaded.
    func node(at path: String) -> FileNode? {
        if path == self.path { return self }
        return components(to: path)?.reduce(self) { node, name in node?.children.first { $0.name == name } }
    }

    func addPlaceholder(isDirectory: Bool) -> FileNode {
        let node = FileNode(path: path, isDirectory: isDirectory, parent: self, isPlaceholder: true)
        children.insert(node, at: 0)
        return node
    }

    func removePlaceholder() { children.removeAll(where: \.isPlaceholder) }
}

/// Reports the folders that change anywhere below one folder.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let path: String
    private let realPath: String
    private let onChange: ([String]) -> Void

    init(path: String, onChange: @escaping ([String]) -> Void) {
        self.path = path
        self.onChange = onChange
        // The system reports real paths, but the tree uses the ones Emacs has.
        realPath = Foundation.realpath(path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? path
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        stream = FSEventStreamCreate(
            nil,
            { _, info, _, paths, _, _ in
                let watcher = Unmanaged<FolderWatcher>.fromOpaque(info!).takeUnretainedValue()
                let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                watcher.report(paths)
            },
            &context, [realPath] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private func report(_ paths: [String]) {
        onChange(paths.compactMap { changed in
            let changed = changed.count > 1 && changed.hasSuffix("/") ? String(changed.dropLast()) : changed
            return changed.hasPrefix(realPath) ? path + changed.dropFirst(realPath.count) : nil
        })
    }
}
