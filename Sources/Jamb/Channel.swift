import Foundation

/// Carries events from widgets to Lisp, one JSON object per line, through a
/// pipe that Emacs reads like any other subprocess.
enum Channel {
    private static var descriptor: Int32 = -1

    static func open(_ newDescriptor: Int32) {
        if descriptor >= 0 { close(descriptor) }
        descriptor = newDescriptor
        // If the Lisp end goes away, a click should do nothing, not kill Emacs.
        _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
    }

    static func send(_ event: some Encodable) {
        guard descriptor >= 0, var line = try? JSONEncoder().encode(event) else { return }
        line.append(0x0A)
        line.withUnsafeBytes { _ = write(descriptor, $0.baseAddress, $0.count) }
    }
}
