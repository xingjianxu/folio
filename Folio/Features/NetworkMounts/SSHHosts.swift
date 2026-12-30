import Foundation

/// Enumerate literal aliases only. OpenSSH itself evaluates Match, ProxyJump, keys and agent settings.
enum SSHHosts {
    static func read(directory: URL = URL.homeDirectory.appending(path: ".ssh")) -> [String] {
        var paths = Set<String>()
        var names = [String]()
        var seen = Set<String>()
        func visit(_ file: URL, depth: Int) {
            guard depth < 16, paths.count < 256, paths.insert(file.standardizedFileURL.path).inserted,
                  let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, (info.fileSize ?? 0) < 2_000_000,
                  let content = try? String(contentsOf: file, encoding: .utf8) else { return }
            for line in content.split(whereSeparator: \.isNewline) {
                let tokens = fields(line)
                switch tokens.first?.lowercased() {
                case "host":
                    for name in tokens.dropFirst() where NetworkConnection.validHost(name) {
                        if seen.insert(name.lowercased()).inserted { names.append(name) }
                    }
                case "include":
                    for token in tokens.dropFirst() {
                        let path = (token as NSString).expandingTildeInPath
                        let pattern = path.hasPrefix("/") ? path : directory.path + "/" + path
                        var matches = glob_t()
                        defer { globfree(&matches) }
                        guard glob(pattern, 0, nil, &matches) == 0 else { continue }
                        for index in 0..<min(256, Int(matches.gl_pathc)) {
                            if let pointer = matches.gl_pathv[index] {
                                visit(URL(filePath: String(cString: pointer)), depth: depth + 1)
                            }
                        }
                    }
                default: break
                }
            }
        }
        visit(directory.appending(path: "config"), depth: 0)
        return names
    }

    private static func fields(_ line: Substring) -> [String] {
        var result = [String]()
        var current = ""
        var quote: Character?
        var escape = false
        for character in line {
            if escape { current.append(character); escape = false }
            else if character == "\\" { escape = true }
            else if character == quote { quote = nil }
            else if quote != nil { current.append(character) }
            else if character == "\"" || character == "'" { quote = character }
            else if character == "#" { break }
            else if character.isWhitespace || character == "=" {
                if !current.isEmpty { result.append(current); current = "" }
            } else { current.append(character) }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
