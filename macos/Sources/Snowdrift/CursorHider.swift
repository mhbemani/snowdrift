import CoreGraphics
import Darwin

/// Hides the real pointer while the candy cane stands in for it.
///
/// A background app can't hide the pointer with public API (CGDisplayHideCursor only works for the
/// frontmost app, and Snowdrift never is). The WindowServer connection property "SetsCursorInBackground"
/// lifts that; it's private, so it's looked up at run time and, if a future macOS drops it, the
/// pointer just stays visible under the cane. The hide belongs to this app's connection: if Snowdrift
/// quits or crashes, the WindowServer shows the pointer again by itself.
@MainActor
enum CursorHider {
    private static var hidden = false
    static var log = false                                   // --log

    private static let backgroundAllowed: Bool = {
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let any = UnsafeMutableRawPointer(bitPattern: -2)                      // RTLD_DEFAULT
        guard let c = dlsym(any, "_CGSDefaultConnection"), let p = dlsym(any, "CGSSetConnectionProperty") else { return false }
        let cid = unsafeBitCast(c, to: Connection.self)()
        return unsafeBitCast(p, to: SetProperty.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }()

    /// For --log: the WindowServer's own answer (CGCursorIsVisible, unavailable to Swift by name).
    private static func visible() -> Bool? {
        typealias IsVisible = @convention(c) () -> Int32
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGCursorIsVisible") else { return nil }
        return unsafeBitCast(f, to: IsVisible.self)() != 0
    }

    static func set(hidden hide: Bool) {
        guard hide != hidden else { return }
        if hide {
            guard backgroundAllowed, CGDisplayHideCursor(CGMainDisplayID()) == .success else { return }
        } else {
            CGDisplayShowCursor(CGMainDisplayID())
        }
        hidden = hide
        if log { print("pointer \(hide ? "hidden" : "shown") (WindowServer says visible: \(visible().map(String.init) ?? "?"))") }
    }
}
