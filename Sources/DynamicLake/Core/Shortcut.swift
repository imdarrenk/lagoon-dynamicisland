import AppKit
import Carbon.HIToolbox

/// A recorded keyboard shortcut, stored as "keyCode|carbonModifiers|key"
/// (an empty string means no shortcut).
struct Shortcut: Equatable {
    let keyCode: Int
    /// Carbon modifier flags (`cmdKey | optionKey …`), as RegisterEventHotKey takes.
    let modifiers: Int
    /// The character the key types without modifiers, for the menu.
    let key: String

    static let clipboardDefault = Shortcut(keyCode: kVK_ANSI_V, modifiers: cmdKey | optionKey, key: "v")
    /// Posted with `object: Bool` while Settings records a shortcut, so the
    /// registered one lets the keys through.
    static let recordingNotification = Notification.Name("DynamicLakeShortcutRecording")

    init(keyCode: Int, modifiers: Int, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    init?(stored: String) {
        let parts = stored.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let code = Int(parts[0]), let mods = Int(parts[1]) else { return nil }
        self.init(keyCode: code, modifiers: mods, key: String(parts[2]))
    }

    var stored: String { "\(keyCode)|\(modifiers)|\(key)" }

    /// From a key-down: nil unless it has ⌘, ⌃ or ⌥ (a function key alone is fine).
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods = 0
        if flags.contains(.command) { mods |= cmdKey }
        if flags.contains(.option) { mods |= optionKey }
        if flags.contains(.control) { mods |= controlKey }
        if flags.contains(.shift) { mods |= shiftKey }
        let code = Int(event.keyCode)
        let isFunction = Self.functionKeys[code] != nil
        guard mods & (cmdKey | optionKey | controlKey) != 0 || isFunction else { return nil }
        let typed = (event.charactersIgnoringModifiers ?? "").lowercased()
        self.init(keyCode: code, modifiers: mods, key: typed.count == 1 && !isFunction ? typed : "")
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & controlKey != 0 { f.insert(.control) }
        if modifiers & optionKey != 0 { f.insert(.option) }
        if modifiers & shiftKey != 0 { f.insert(.shift) }
        if modifiers & cmdKey != 0 { f.insert(.command) }
        return f
    }

    /// "⌥⌘V", in the system's ⌃⌥⇧⌘ order.
    var label: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s + keyName
    }

    private var keyName: String {
        if let name = Self.functionKeys[keyCode] ?? Self.specialKeys[keyCode] { return name }
        return key.isEmpty ? "#\(keyCode)" : key.uppercased()
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]
    private static let specialKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]
}
