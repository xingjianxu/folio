import Foundation

/// A preorder list keeps expansion and filtering independent of the parser.
struct StructuredPreview: Sendable {
    static let depthLimit = 32
    static let nodeLimit = 4096

    enum Failure: Error, Equatable {
        case truncated, invalid, dtd, depth, nodes

        var message: String {
            switch self {
            case .truncated: "文件超过 64 KiB，无法预览完整结构"
            case .invalid: "无法解析文件，请检查格式或编码"
            case .dtd: "为避免加载外部实体，不解析含 DTD 声明的 XML"
            case .depth: "结构超过 \(StructuredPreview.depthLimit) 层"
            case .nodes: "节点超过 \(StructuredPreview.nodeLimit) 个"
            }
        }
    }

    struct Node: Identifiable, Sendable {
        let id: Int
        let depth: Int
        let key: String
        var value: String
        var hasChildren = false
        var isSummary = false
    }

    let nodes: [Node]
    private let output: String
    private let name: String
    var formatted: SourceListing { SourceListing(output, name: name) }

    init(_ text: PreviewText) throws(Failure) {
        guard !text.truncated, text.bytes.count <= PreviewText.limit else { throw Failure.truncated }
        guard let source = text.value else { throw Failure.invalid }
        var tree = Builder()
        switch (text.name as NSString).pathExtension.lowercased() {
        case "json":
            var input = source[...]
            try tree.readJSON(&input, key: "JSON", depth: 0)
            guard input.isEmpty else { throw Failure.invalid }
        case "xml":
            try tree.readXML(source, bytes: text.bytes)
        default:
            throw Failure.invalid
        }
        nodes = tree.nodes
        output = tree.output
        name = text.name
    }

    struct Rows: Sendable {
        let visible: [Node]
        let matches: Set<Int>
    }

    func rows(expanded: Set<Int>, query: String) -> Rows {
        var visible: [Node] = []
        var matches: Set<Int> = []
        if query.isEmpty {
            var depth = 0
            for node in nodes where node.depth <= depth {
                visible.append(node)
                depth = node.depth + (expanded.contains(node.id) ? 1 : 0)
            }
        } else {
            // Scan backwards to include every matching path, even inside closed branches.
            var ancestorDepth = -1
            for node in nodes.reversed() {
                let match = node.key.localizedCaseInsensitiveContains(query)
                    || (!node.isSummary && node.value.localizedCaseInsensitiveContains(query))
                if match { matches.insert(node.id) }
                if match || node.depth == ancestorDepth {
                    visible.append(node)
                    ancestorDepth = node.depth - 1
                }
            }
            visible.reverse()
        }
        return Rows(visible: visible, matches: matches)
    }

    private struct Builder {
        var nodes: [Node] = []
        var output = ""
        let decoder = JSONDecoder()

        mutating func append(_ key: String, value: String, depth: Int) throws(Failure) {
            guard nodes.count < nodeLimit else { throw Failure.nodes }
            if let previous = nodes.last, previous.depth < depth {
                nodes[previous.id].hasChildren = true
            }
            nodes.append(Node(id: nodes.count, depth: depth, key: key, value: value))
        }

        // Retain duplicate keys, ordering and exact numeric literals in both views.
        // Foundation decodes each quoted token, never the unbounded nesting.
        mutating func readJSON(_ input: inout Substring, key: String, depth: Int) throws(Failure) {
            input.skipWhitespace()
            if input.first == "{" || input.first == "[" {
                guard depth < depthLimit else { throw Failure.depth }
                let opening = input.removeFirst()
                let closing: Character = opening == "{" ? "}" : "]"
                let id = nodes.count
                try append(key, value: "", depth: depth)
                output.append(opening)
                input.skipWhitespace()
                var count = 0
                if input.first != closing {
                    repeat {
                        if count > 0 {
                            output.append(",")
                            input.removeFirst()
                            input.skipWhitespace()
                        }
                        output += "\n" + String(repeating: "  ", count: depth + 1)
                        let name: String
                        if opening == "{" {
                            name = try readString(&input)
                            guard input.first == ":" else { throw Failure.invalid }
                            input.removeFirst()
                            output += ": "
                        } else {
                            name = "[\(count)]"
                        }
                        try readJSON(&input, key: name, depth: depth + 1)
                        count += 1
                    } while input.first == ","
                    output += "\n" + String(repeating: "  ", count: depth)
                }
                guard input.first == closing else { throw Failure.invalid }
                output.append(input.removeFirst())
                nodes[id].isSummary = true
                nodes[id].value = "\(opening)\(count)\(closing)"
            } else if input.utf8.first == 0x22 {
                let value = try readString(&input)
                try append(key, value: "\"\(value)\"", depth: depth)
            } else {
                let scalar = /true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/
                guard let token = input.prefixMatch(of: scalar) else { throw Failure.invalid }
                output += token.output
                try append(key, value: String(token.output), depth: depth)
                input = input[token.range.upperBound...]
            }
            input.skipWhitespace()
        }

        mutating func readString(_ input: inout Substring) throws(Failure) -> String {
            let quoted = /"(?:[^"\\]|\\.)*"/.matchingSemantics(.unicodeScalar)
            guard let token = input.prefixMatch(of: quoted),
                  let value = try? decoder.decode(String.self, from: Data(token.output.utf8)) else {
                throw Failure.invalid
            }
            output += token.output
            input = input[token.range.upperBound...]
            input.skipWhitespace()
            return value
        }

        private static let xmlEncoding = try? NSRegularExpression(
            pattern: #"^<\?xml\s[^?]*?\bencoding\s*=\s*['"]([a-zA-Z0-9._-]+)['"]"#
        )

        mutating func readXML(_ source: String, bytes: Data) throws(Failure) {
            guard source.range(of: "<!DOCTYPE", options: .literal) == nil else { throw Failure.dtd }
            if let match = Self.xmlEncoding?.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
               let name = Range(match.range(at: 1), in: source),
               !Self.matchesXMLDeclaration(source[name].uppercased(), encoding: SourceEncoding.detect(bytes)) {
                // Foundation follows the XML declaration. With a different explicit
                // encoding, bound nesting using the same bytes the DOM will parse.
                let parser = XMLParser(data: bytes)
                let limit = XMLDepthLimit()
                parser.delegate = limit
                parser.shouldResolveExternalEntities = false
                parser.externalEntityResolvingPolicy = .never
                let valid = parser.parse()
                guard limit.depth <= depthLimit else { throw Failure.depth }
                guard valid, parser.parserError == nil else { throw Failure.invalid }
            } else {
                try checkXMLDepth(source)
            }
            guard let document = try? XMLDocument(data: bytes, options: [.nodeLoadExternalEntitiesNever, .nodePreserveCDATA]),
                  document.dtd == nil, let root = document.rootElement() else { throw Failure.invalid }
            try visit(root, depth: 0)
            output = document.xmlString(options: [.nodePrettyPrint, .nodeCompactEmptyElement])
        }

        private static func matchesXMLDeclaration(_ name: String, encoding: SourceEncoding) -> Bool {
            switch encoding {
            case .utf8: name == "UTF-8"
            case .littleEndian: name == "UTF-16" || name == "UTF-16LE"
            case .bigEndian: name == "UTF-16" || name == "UTF-16BE"
            default: false
            }
        }

        /// Bound nesting before Foundation allocates a recursively owned tree.
        /// Skip comments, CDATA, processing instructions and quoted attributes.
        private func checkXMLDepth(_ source: String) throws(Failure) {
            let source = source as NSString
            let length = source.length
            var offset = 0
            var depth = 0
            let special = [("<!--", "-->"), ("<![CDATA[", "]]>"), ("<?", "?>")]
            while offset < length {
                let tag = source.range(of: "<", options: .literal, range: NSRange(location: offset, length: length - offset))
                if tag.location == NSNotFound { return }
                let start = tag.location
                let remainder = NSRange(location: start, length: length - start)
                if let (opening, closing) = special.first(where: {
                    source.range(of: $0.0, options: [.anchored, .literal], range: remainder).location != NSNotFound
                }) {
                    let first = start + opening.utf16.count
                    let end = source.range(of: closing, options: .literal,
                                           range: NSRange(location: first, length: length - first))
                    guard end.location != NSNotFound else { throw Failure.invalid }
                    offset = NSMaxRange(end)
                    continue
                }

                offset = start + 1
                guard offset < length else { throw Failure.invalid }
                let closing = source.character(at: offset) == 47
                var quote: unichar?
                while offset < length {
                    let current = source.character(at: offset)
                    if let active = quote {
                        if current == active { quote = nil }
                    } else if current == 34 || current == 39 {
                        quote = current
                    } else if current == 62 {
                        break
                    } else if current == 60 {
                        throw Failure.invalid
                    }
                    offset += 1
                }
                guard offset < length else { throw Failure.invalid }
                if closing {
                    depth -= 1
                    guard depth >= 0 else { throw Failure.invalid }
                } else if source.character(at: offset - 1) != 47 {
                    depth += 1
                    guard depth <= depthLimit else { throw Failure.depth }
                }
                offset += 1
            }
        }

        mutating func visit(_ element: XMLElement, depth: Int) throws(Failure) {
            guard depth < depthLimit else { throw Failure.depth }
            let children = element.children ?? []
            let elementCount = children.count(where: { $0.kind == .element })
            let value = elementCount == 0 ? (element.stringValue ?? "") : "\(elementCount) 个子元素"
            try append(element.name ?? "", value: value, depth: depth)
            nodes[nodes.count - 1].isSummary = elementCount > 0
            for attribute in element.attributes ?? [] {
                try append("@" + (attribute.name ?? ""), value: attribute.stringValue ?? "", depth: depth + 1)
            }
            for child in children {
                if let branch = child as? XMLElement {
                    try visit(branch, depth: depth + 1)
                } else if elementCount > 0, child.kind == .text, let text = child.stringValue,
                          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try append("#text", value: text, depth: depth + 1)
                }
            }
        }
    }
    private final class XMLDepthLimit: NSObject, XMLParserDelegate {
        var depth = 0

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            depth += 1
            if depth > depthLimit { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            depth -= 1
        }
    }

}

private extension Substring {
    mutating func skipWhitespace() {
        while let first, first == " " || first == "\r" || first == "\n" || first == "\r\n" || first == "\t" {
            removeFirst()
        }
    }
}
