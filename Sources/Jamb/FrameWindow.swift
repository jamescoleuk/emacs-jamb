import AppKit

/// Finds the Mac window that shows an Emacs frame.
///
/// Lisp knows a frame by its address, which `prin1` prints. The window's
/// delegate is an `EmacsView`, which holds the same address in `emacsframe`.
enum FrameWindow {
    static func find(_ frameID: String) throws -> NSWindow {
        guard let address = UInt(frameID.dropFirst(2), radix: 16) else {
            throw LispError("bad frame address \(frameID)")
        }
        guard let window = NSApp.windows.first(where: { frameAddress(of: $0) == address }) else {
            throw LispError("no Mac window for frame \(frameID)")
        }
        return window
    }

    private static func frameAddress(of window: NSWindow) -> UInt? {
        guard let view = window.delegate as? NSView,
              let viewClass = NSClassFromString("EmacsView"), view.isKind(of: viewClass),
              let variable = class_getInstanceVariable(viewClass, "emacsframe")
        else { return nil }
        return Unmanaged.passUnretained(view).toOpaque()
            .load(fromByteOffset: ivar_getOffset(variable), as: UInt.self)
    }
}
