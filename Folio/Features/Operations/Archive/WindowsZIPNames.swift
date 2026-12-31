import Foundation

/// Allocate only the names stored in a ZIP. Source URLs always retain their native spelling.
struct WindowsZIPNames {
    private static let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*")
    private static let devices: Set<String> = {
        var names: Set<String> = ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"]
        for digit in "123456789¹²³" {
            names.insert("COM\(digit)")
            names.insert("LPT\(digit)")
        }
        return names
    }()

    private var nextNumber: [String: Int] = [:]
    private(set) var adjusted = false

    static func leaf(_ original: String) -> String {
        var name = ""
        for scalar in original.unicodeScalars {
            name.unicodeScalars.append(scalar.value < 32 || forbidden.contains(scalar) ? "_" : scalar)
        }
        while name.unicodeScalars.last == " " || name.unicodeScalars.last == "." { name.unicodeScalars.removeLast() }
        guard !name.isEmpty else { return "_" }
        let stem = String(name.unicodeScalars.prefix { $0 != "." }).trimmingCharacters(in: .whitespaces)
        if devices.contains(stem.uppercased()) { name = "_" + name }
        return name
    }

    /// Leave room for numbering even when a name is already at the component limit.
    static func numbered(_ name: String, _ number: Int) -> String {
        let suffix = number == 1 ? "" : " \(number)"
        let ext = (name as NSString).pathExtension
        let ending = ext.isEmpty || ext.utf16.count + suffix.utf16.count >= 254 ? "" : "." + ext
        let base = name.dropLast(ending.count)
        let room = 255 - suffix.utf16.count - ending.utf16.count
        guard base.utf16.count > room else { return base + suffix + ending }
        var limited = ""
        for character in base {
            if limited.utf16.count + character.utf16.count > room { break }
            limited.append(character)
        }
        return leaf(limited) + suffix + ending
    }

    mutating func allocate(_ path: String) -> String {
        // A combining mark at the start of a leaf can share a grapheme with the slash.
        let scalars = path.unicodeScalars
        let start = scalars.lastIndex(of: "/").map { scalars.index(after: $0) } ?? scalars.startIndex
        let parent = String(scalars[..<start])
        let original = String(scalars[start...])
        let safe = Self.leaf(original)
        let key = (parent + safe).uppercased()
        var number = nextNumber[key] ?? 1
        while true {
            let candidate = parent + Self.numbered(safe, number)
            let folded = candidate.uppercased()
            number += 1
            guard nextNumber[folded] == nil else { continue }
            nextNumber[folded] = 2
            nextNumber[key] = number
            if candidate != path { adjusted = true }
            return candidate
        }
    }
}
