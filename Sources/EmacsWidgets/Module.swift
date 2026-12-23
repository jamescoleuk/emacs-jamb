import CEmacsModule
import Foundation

/// Emacs refuses to load a module without this symbol.
@_cdecl("plugin_is_GPL_compatible")
public func pluginIsGPLCompatible() {}

@_cdecl("emacs_module_init")
public func emacsModuleInit(_ runtime: UnsafeMutablePointer<emacs_runtime>) -> CInt {
    guard let env = runtime.pointee.get_environment(runtime),
          env.pointee.size >= MemoryLayout<emacs_env>.size
    else { return 1 }  // An Emacs older than the header.
    do {
        try defineFunctions(Emacs(env: env))
        return 0
    } catch {
        return 2
    }
}

private func defineFunctions(_ emacs: Emacs) throws {
    try emacs.defun(
        "emacs-widgets--connect", arity: 1,
        doc: "Send widget events to PROCESS, a pipe process, as lines of JSON.\n\n(fn PROCESS)"
    ) { emacs, arguments in
        let descriptor = emacs.env.pointee.open_channel(emacs.env, arguments[0])
        guard descriptor >= 0 else { throw PendingLispExit() }
        Channel.open(descriptor)
        return emacs.nilValue
    }
    try emacs.defun(
        "emacs-widgets--toolbar-set", arity: 2,
        doc: "Show the toolbar that JSON describes on the frame at address FRAME-ID.\n\n(fn FRAME-ID JSON)"
    ) { emacs, arguments in
        let json = Data(try emacs.string(arguments[1]).utf8)
        try WidgetToolbar.set(
            JSONDecoder().decode(ToolbarSpec.self, from: json), frameID: emacs.string(arguments[0]))
        return emacs.nilValue
    }
    try emacs.defun(
        "emacs-widgets--toolbar-remove", arity: 1,
        doc: "Take the toolbar off the frame at address FRAME-ID.\n\n(fn FRAME-ID)"
    ) { emacs, arguments in
        try WidgetToolbar.remove(frameID: emacs.string(arguments[0]))
        return emacs.nilValue
    }
    try emacs.defun(
        "emacs-widgets--toolbar-press", arity: 2,
        doc: "Press button KEY on the frame at address FRAME-ID, for tests.\n\n(fn FRAME-ID KEY)"
    ) { emacs, arguments in
        try WidgetToolbar.on(frameID: emacs.string(arguments[0])).press(emacs.string(arguments[1]))
        return emacs.nilValue
    }
    try emacs.defun(
        "emacs-widgets--subtitle-set", arity: 2,
        doc: "Show TEXT below the title of the frame at address FRAME-ID.\n\n(fn FRAME-ID TEXT)"
    ) { emacs, arguments in
        try FrameWindow.find(emacs.string(arguments[0])).subtitle = emacs.string(arguments[1])
        return emacs.nilValue
    }
    try emacs.defun(
        "emacs-widgets--sidebar-set", arity: 2,
        doc: "Show the sidebar that JSON describes on the frame at address FRAME-ID.\n\n(fn FRAME-ID JSON)"
    ) { emacs, arguments in
        let json = Data(try emacs.string(arguments[1]).utf8)
        try SidebarContentView.set(
            JSONDecoder().decode(SidebarSpec.self, from: json), frameID: emacs.string(arguments[0]))
        return emacs.nilValue
    }
    try emacs.defun(
        "emacs-widgets--sidebar-perform", arity: 3,
        doc: "Do COMMAND, COUNT times, in the sidebar of the frame at address FRAME-ID.\n\n(fn FRAME-ID COMMAND COUNT)"
    ) { emacs, arguments in
        let name = try emacs.string(arguments[1])
        guard let command = FileTree.Command(rawValue: name) else { throw LispError("no sidebar command \(name)") }
        let count = try emacs.integer(arguments[2])
        try SidebarContentView.on(frameID: emacs.string(arguments[0])).tree.perform(command, count: count)
        return emacs.nilValue
    }
    try emacs.defun(
        "emacs-widgets--sidebar-list", arity: 1,
        doc: "The rows in the sidebar of the frame at address FRAME-ID, as JSON.\nThe path of a folder ends in a slash.\n\n(fn FRAME-ID)"
    ) { emacs, arguments in
        let rows = try SidebarContentView.on(frameID: emacs.string(arguments[0])).tree.rows
        return emacs.string(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self))
    }
    try emacs.defun(
        "emacs-widgets--sidebar-mark", arity: 3,
        doc: "Give MARK to ROWS, a JSON list of row numbers, on the frame at address FRAME-ID.\nMARK is \"*\", \"D\", or empty to take a mark away.\n\n(fn FRAME-ID ROWS MARK)"
    ) { emacs, arguments in
        let rows = try JSONDecoder().decode([Int].self, from: Data(emacs.string(arguments[1]).utf8))
        let mark = FileNode.Mark(rawValue: try emacs.string(arguments[2]))
        try SidebarContentView.on(frameID: emacs.string(arguments[0])).tree.mark(rows: rows, mark)
        return emacs.nilValue
    }
    try emacs.defun(
        "emacs-widgets--sidebar-reveal", arity: 2,
        doc: "Select PATH in the sidebar of the frame at address FRAME-ID.\nThe value is nil if the sidebar does not have it.\n\n(fn FRAME-ID PATH)"
    ) { emacs, arguments in
        let tree = try SidebarContentView.on(frameID: emacs.string(arguments[0])).tree
        return tree.reveal(try emacs.string(arguments[1])) ? arguments[1] : emacs.nilValue
    }
    try emacs.defun(
        "emacs-widgets--trash", arity: 1,
        doc: "Move the file or folder PATH to the Bin.\n\n(fn PATH)"
    ) { emacs, arguments in
        let path = try emacs.string(arguments[0])
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        } catch {
            throw LispError(error.localizedDescription)
        }
        return emacs.nilValue
    }
}
