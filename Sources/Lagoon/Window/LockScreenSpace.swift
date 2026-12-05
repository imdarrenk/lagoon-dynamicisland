import AppKit

/// Keeps a window visible above the lock screen. Ordinary windows, however
/// high their level, sit below it; the only way over is a window-server
/// space with a very high absolute level (private SkyLight API, loaded at
/// runtime so a missing symbol just turns the feature off).
@MainActor
final class LockScreenSpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SpaceSetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32
    private typealias RemoveWindows = @convention(c) (Int32, CFArray, CFArray) -> Int32

    private let connection: Int32
    private let space: Int32
    private let addWindows: AddWindows
    private let removeWindows: RemoveWindows?
    private var held: Set<Int> = []

    init?() {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        else { return nil }
        func sym<T>(_ name: String, _: T.Type) -> T? {
            dlsym(lib, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let main = sym("SLSMainConnectionID", MainConnection.self),
              let create = sym("SLSSpaceCreate", SpaceCreate.self),
              let setLevel = sym("SLSSpaceSetAbsoluteLevel", SpaceSetLevel.self),
              let show = sym("SLSShowSpaces", ShowSpaces.self),
              let add = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", AddWindows.self)
        else { return nil }
        connection = main()
        space = create(connection, 1, 0)
        guard space != 0 else { return nil }
        // Above the lock screen's own windows.
        _ = setLevel(connection, space, 400)
        _ = show(connection, [space] as CFArray)
        addWindows = add
        removeWindows = sym("SLSRemoveWindowsFromSpaces", RemoveWindows.self)
    }

    /// Moves the window onto the lock-screen space.
    func hold(_ window: NSWindow) {
        let id = window.windowNumber
        guard id > 0, !held.contains(id) else { return }
        _ = addWindows(connection, space, [id] as CFArray, 7)
        held.insert(id)
    }

    /// Hands the window back to the normal Spaces.
    func release(_ window: NSWindow) {
        let id = window.windowNumber
        guard held.remove(id) != nil else { return }
        _ = removeWindows?(connection, [id] as CFArray, [space] as CFArray)
        // Re-ordering lets AppKit place it back on the current Space with
        // its own collection behaviour.
        window.orderOut(nil)
        window.orderFrontRegardless()
    }
}
