import CEmacsModule
import Foundation

/// An error that reaches Lisp as an ordinary `error` with this message.
struct LispError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// A Lisp call already signalled; the pending signal is what Lisp should see.
struct PendingLispExit: Error {}

/// The Emacs environment for the length of one call from Lisp.
///
/// Emacs allows this only while Lisp is calling into the module. A click
/// arrives outside such a call, so it goes through `Channel` instead.
struct Emacs {
    typealias Value = emacs_value
    let env: UnsafeMutablePointer<emacs_env>

    var nilValue: Value { intern("nil") }

    func intern(_ name: String) -> Value { env.pointee.intern(env, name)! }

    func string(_ value: Value) throws -> String {
        var size = 0
        guard env.pointee.copy_string_contents(env, value, nil, &size) else { throw PendingLispExit() }
        var bytes = [CChar](repeating: 0, count: size)
        guard env.pointee.copy_string_contents(env, value, &bytes, &size) else { throw PendingLispExit() }
        return String(cString: bytes)
    }

    func string(_ text: String) -> Value {
        env.pointee.make_string(env, text, text.utf8.count)!
    }

    func integer(_ value: Value) throws -> Int {
        let number = env.pointee.extract_integer(env, value)
        guard env.pointee.non_local_exit_check(env) == emacs_funcall_exit_return else { throw PendingLispExit() }
        return Int(number)
    }

    @discardableResult
    func call(_ function: String, _ arguments: Value...) throws -> Value {
        var arguments: [Value?] = arguments
        let result = env.pointee.funcall(env, intern(function), arguments.count, &arguments)
        guard env.pointee.non_local_exit_check(env) == emacs_funcall_exit_return, let result else {
            throw PendingLispExit()
        }
        return result
    }

    func signal(_ message: String) {
        guard let data = try? call("list", string(message)) else { return }
        env.pointee.non_local_exit_signal(env, intern("error"), data)
    }

    typealias Body = (Emacs, [Value]) throws -> Value

    private final class Box {
        let body: Body
        init(_ body: @escaping Body) { self.body = body }
    }

    /// Define a Lisp function that takes exactly `arity` arguments.
    func defun(_ name: String, arity: Int, doc: String, _ body: @escaping Body) throws {
        // Emacs never frees module functions, so neither is the box.
        let box = Unmanaged.passRetained(Box(body)).toOpaque()
        let function = env.pointee.make_function(
            env, arity, arity,
            { env, count, arguments, data in
                let emacs = Emacs(env: env!)
                let values = (0..<count).map { arguments![$0]! }
                do {
                    return try Unmanaged<Box>.fromOpaque(data!).takeUnretainedValue().body(emacs, values)
                } catch let error as LispError {
                    emacs.signal("emacs-widgets: \(error.message)")
                } catch is PendingLispExit {
                    // Lisp already has the error.
                } catch {
                    emacs.signal("emacs-widgets: \(error)")
                }
                return nil
            },
            doc, box)
        try call("defalias", intern(name), function!)
    }
}
