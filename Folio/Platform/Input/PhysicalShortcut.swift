import SwiftUI
import Carbon.HIToolbox

extension NSEvent {
    var shortcut: KeyboardShortcut? {
        PhysicalShortcut.decode(code: keyCode, flags: modifierFlags)
    }
}

/// Use the unshifted ANSI key name as the stable identifier in existing bindings and JSON.
/// Only text input should ask the active input source to translate a key event.
enum PhysicalShortcut {
    private static let printable: [Int: KeyEquivalent] = [
        kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e",
        kVK_ANSI_F: "f", kVK_ANSI_G: "g", kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j",
        kVK_ANSI_K: "k", kVK_ANSI_L: "l", kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o",
        kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r", kVK_ANSI_S: "s", kVK_ANSI_T: "t",
        kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x", kVK_ANSI_Y: "y",
        kVK_ANSI_Z: "z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Grave: "`", kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_Backslash: "\\",
        kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_Semicolon: ";",
        kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        // The shortcut format has always shared digits and operators with the numeric keypad.
        kVK_ANSI_Keypad0: "0", kVK_ANSI_Keypad1: "1", kVK_ANSI_Keypad2: "2", kVK_ANSI_Keypad3: "3",
        kVK_ANSI_Keypad4: "4", kVK_ANSI_Keypad5: "5", kVK_ANSI_Keypad6: "6", kVK_ANSI_Keypad7: "7",
        kVK_ANSI_Keypad8: "8", kVK_ANSI_Keypad9: "9", kVK_ANSI_KeypadDecimal: ".",
        kVK_ANSI_KeypadMultiply: "*", kVK_ANSI_KeypadPlus: "+", kVK_ANSI_KeypadMinus: "-",
        kVK_ANSI_KeypadDivide: "/", kVK_ANSI_KeypadEquals: "="
    ]

    private static let specialKeys: [Int: KeyEquivalent] = {
        var result: [Int: KeyEquivalent] = [
            kVK_Escape: .escape, kVK_Return: .return, kVK_Tab: .tab, kVK_Space: .space,
            kVK_Delete: .delete, kVK_ForwardDelete: .deleteForward, kVK_LeftArrow: .leftArrow,
            kVK_RightArrow: .rightArrow, kVK_DownArrow: .downArrow, kVK_UpArrow: .upArrow
        ]
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (index, code) in functionKeys.enumerated() {
            result[code] = KeyEquivalent(Character(UnicodeScalar(0xF704 + index)!))
        }
        return result
    }()

    private static let supported = Set((Array(printable.values) + specialKeys.values).map(\.character))

    static func supports(_ key: KeyboardShortcut) -> Bool {
        supported.contains(key.key.character)
    }

    static func decode(code: UInt16, flags: NSEvent.ModifierFlags) -> KeyboardShortcut? {
        // macOS also sets Fn on arrows and function keys. Ignore Globe combinations on printable keys.
        guard let key = specialKeys[Int(code)] ?? (flags.contains(.function) ? nil : printable[Int(code)]) else {
            return nil
        }
        return KeyboardShortcut(key, modifiers: modifiers(in: flags))
    }

    static func modifiers(in flags: NSEvent.ModifierFlags) -> SwiftUI.EventModifiers {
        var modifiers: SwiftUI.EventModifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        return modifiers
    }
}
