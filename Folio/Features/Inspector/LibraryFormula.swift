import Foundation

enum FormulaFailure: Error {
    case invalidExpression, unknownField, invalidType, divisionByZero, cycle
    case unavailableTarget, limitExceeded, nonfinite, missingValue
}

/// Only arithmetic and explicitly named field lookups are accepted. Expressions
/// are never interpreted as predicates, shell commands or executable code.
indirect enum Formula: Sendable {
    case number(Double)
    case operation(Character, Formula, Formula)
    case field(String, global: Bool)
    case relation(String, sum: String?)

    struct Parser {
        private var rest: Substring
        private var nodes = 0
        private let decoder = JSONDecoder()

        init(_ input: String) { rest = input[...] }

        mutating func parse() throws -> Formula {
            guard rest.utf8.count <= 4_096 else { throw FormulaFailure.limitExceeded }
            let result = try expression()
            skip()
            guard rest.isEmpty else { throw FormulaFailure.invalidExpression }
            return result
        }

        private mutating func skip() { rest = rest.drop(while: \.isWhitespace) }

        private mutating func take(_ token: Character) -> Bool {
            skip()
            if rest.first == token { rest.removeFirst(); return true }
            return false
        }

        private mutating func expect(_ token: Character) throws {
            guard take(token) else { throw FormulaFailure.invalidExpression }
        }

        private mutating func expression(_ precedence: Int = 0) throws -> Formula {
            nodes += 1
            guard nodes <= 128 else { throw FormulaFailure.limitExceeded }
            var value = try atom()
            skip()
            while let op = rest.first, "+-*/".contains(op) {
                let rank = "+-".contains(op) ? 1 : 2
                if rank <= precedence { break }
                rest.removeFirst()
                value = .operation(op, value, try expression(rank))
                skip()
            }
            return value
        }

        private mutating func atom() throws -> Formula {
            if take("(") {
                let value = try expression()
                try expect(")")
                return value
            }
            if take("-") { return .operation("-", .number(0), try expression(2)) }
            if take("+") { return try expression(2) }
            let numeric = rest.prefix { $0.isNumber || $0 == "." }
            if let number = Double(numeric), number.isFinite {
                rest = rest.dropFirst(numeric.count)
                return .number(number)
            }
            let name = rest.prefix(while: \.isLetter)
            rest = rest.dropFirst(name.count)
            try expect("(")
            let key = try quoted()
            let node: Formula
            switch name {
            case "field", "global": node = .field(key, global: name == "global")
            case "count": node = .relation(key, sum: nil)
            case "sum":
                try expect(",")
                node = .relation(key, sum: try quoted())
            default: throw FormulaFailure.invalidExpression
            }
            try expect(")")
            return node
        }

        private mutating func quoted() throws -> String {
            try expect("\"")
            var raw = "\""
            while let ch = rest.popFirst() {
                raw.append(ch)
                if ch == "\"" {
                    guard let value = try? decoder.decode(String.self, from: Data(raw.utf8)), !value.isEmpty else {
                        throw FormulaFailure.invalidExpression
                    }
                    return value
                }
                if ch == "\\", let next = rest.popFirst() { raw.append(next) }
            }
            throw FormulaFailure.invalidExpression
        }
    }
}

struct FormulaEvaluationCache {
    var current: [String: FolioResource?] = [:]
    var liveAlbumMembers: [String: [String]] = [:]
}

extension FileInformation {
    func saveFormula(scope: AttributeScope, replacing old: AttributeDefinitionRecord?, label: String,
                     expression: String) throws {
        var parser = Formula.Parser(expression)
        do { _ = try parser.parse() }
        catch { throw InformationError.invalid }
        try change { state in
            let name = try state.validateLabel(label, scope: scope, replacing: old?.id)
            let previous = old?.updatedUnixMillis ?? 0
            guard previous < Int64.max else { throw InformationError.invalid }
            let version = max(previous + 1, Int64(Date.now.timeIntervalSince1970 * 1_000))
            let definition = AttributeDefinitionRecord(
                id: old?.id ?? Catalog.id(), instanceID: source.instanceID, scope: scope,
                fieldKey: old?.fieldKey ?? "formula." + name, label: name, valueType: .formula,
                readOnly: true, formulaExpression: expression, updatedUnixMillis: version
            )
            if let old {
                guard old.scope == scope, old.valueType == .formula, let index = state.definitions.firstIndex(of: old) else {
                    throw InformationError.stale
                }
                state.definitions[index] = definition
            } else {
                guard !state.definitions.contains(where: { $0.scope == scope && $0.fieldKey == definition.fieldKey }) else {
                    throw InformationError.duplicates
                }
                state.definitions.append(definition)
            }
        }
    }
}

extension Catalog {
    func evaluate(_ field: AttributeDefinitionRecord, file: String) -> InspectorFormulaOutput {
        var cache = FormulaEvaluationCache()
        return evaluate(field, file: file, cache: &cache)
    }

    func evaluate(
        _ field: AttributeDefinitionRecord,
        file: String?,
        cache: inout FormulaEvaluationCache
    ) -> InspectorFormulaOutput {
        var budget = 2_048
        var stack = Set<String>()

        func resolvedCurrent(_ id: String) -> FolioResource? {
            if let cached = cache.current[id] { return cached }
            let resolved = current(id)
            cache.current[id] = resolved
            return resolved
        }

        func liveMembers(of album: Album) -> [String] {
            if let cached = cache.liveAlbumMembers[album.record.id] { return cached }
            let memberIDs = members(of: album).filter(\.hasResource).map(\.folioID)
            cache.liveAlbumMembers[album.record.id] = memberIDs
            return memberIDs
        }

        func number(_ id: String?, _ scope: AttributeScope, _ name: String) throws -> Double {
            budget -= 1
            guard budget >= 0, stack.count < 24 else { throw FormulaFailure.limitExceeded }
            let item: FileRecord?
            if let id {
                guard let stored = files[id], isVisible(scope, for: id) else { throw FormulaFailure.unavailableTarget }
                item = stored
            } else {
                guard scope == .global else { throw FormulaFailure.unavailableTarget }
                item = nil
            }
            guard let definition = definition(scope: scope, fieldKey: name) else {
                throw FormulaFailure.unknownField
            }
            if let text = definition.formulaExpression {
                let key = (id ?? "") + "." + definition.id
                guard stack.insert(key).inserted else { throw FormulaFailure.cycle }
                defer { stack.remove(key) }
                guard let parsed = parsedFormula(for: text) else { throw FormulaFailure.invalidExpression }
                return try compute(parsed, id, scope)
            }
            switch item?.field(name, scope)?.value {
            case .rating(let n): return Double(n)
            case .number(let n), .progress(let n): return n
            case nil: throw FormulaFailure.missingValue
            default: throw FormulaFailure.invalidType
            }
        }

        func compute(_ formula: Formula, _ id: String?, _ scope: AttributeScope) throws -> Double {
            budget -= 1
            guard budget >= 0 else { throw FormulaFailure.limitExceeded }
            switch formula {
            case .number(let n): return n
            case let .operation(op, a, b):
                let lhs = try compute(a, id, scope)
                let rhs = try compute(b, id, scope)
                switch op {
                case "+": return lhs + rhs
                case "-": return lhs - rhs
                case "*": return lhs * rhs
                case "/":
                    guard rhs != 0 else { throw FormulaFailure.divisionByZero }
                    return lhs / rhs
                default: throw FormulaFailure.invalidExpression
                }
            case let .field(name, global): return try number(id, global ? .global : scope, name)
            case let .relation(key, sum):
                guard let id else { throw FormulaFailure.missingValue }
                let value = files[id]?.field(key, scope) ?? files[id]?.field(key)
                guard case .relation(let target) = value?.value else { throw FormulaFailure.missingValue }
                let references: [String]
                let project = AttributeScope.collectionMember(collectionID: target.id)
                if target.kind == .file, resolvedCurrent(target.id) != nil {
                    references = [target.id]
                } else if target.kind == .collection, let album = album(id: target.id) {
                    references = liveMembers(of: album)
                } else {
                    throw FormulaFailure.unavailableTarget
                }
                guard let sum else { return Double(references.count) }
                let local = target.kind == .collection && definition(scope: project, fieldKey: sum) != nil
                return try references.reduce(0) { $0 + (try number($1, local ? project : .global, sum)) }
            }
        }

        do {
            let value = try number(file, field.scope, field.fieldKey)
            guard value.isFinite else { throw FormulaFailure.nonfinite }
            return .value(value)
        } catch {
            return .error((error as? FormulaFailure ?? .invalidExpression).message)
        }
    }
}
