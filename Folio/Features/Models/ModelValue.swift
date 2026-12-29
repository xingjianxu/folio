protocol ModelValue: Sendable, Codable, Hashable {
    init()
}

extension ModelValue {
    static func with(_ build: (inout Self) throws -> Void) rethrows -> Self {
        var value = Self()
        try build(&value)
        return value
    }
}
