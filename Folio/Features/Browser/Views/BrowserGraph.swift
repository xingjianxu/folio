import Foundation

/// One hop per explicit expansion. Incoming and outgoing references can name
/// the same node (or the center itself), but are distinct directed edges.
struct BrowserGraph {
    typealias Key = InspectorRelationTargetKey

    struct Node: Identifiable, Equatable {
        let id: Key
        let name: String

        init(id: Key, name: String) {
            self.id = id
            self.name = name
        }

        init?(_ target: FolioInspectorRelationTarget, source: FolioSourceKey) {
            guard let key = Key(identifier: target.key), !target.name.isEmpty else { return nil }
            switch key.kind {
            case .file:
                guard target.hasResource, BrowserGraph.readable(target.resource, source: source),
                      target.name == target.resource.displayName else { return nil }
            case .collection:
                guard !target.hasResource else { return nil }
            }
            id = key
            name = target.name
        }
    }

    struct Edge: Hashable {
        let from: Key
        let to: Key
        let scope: AttributeScope
        let label: String
    }

    let center: Node
    let neighbors: [Node]
    let edges: [Key: [Edge]]
    let truncated: Bool
    let untrackedCenter: FolioResource?

    static func readable(_ resource: FolioResource, source: FolioSourceKey) -> Bool {
        guard resource.id.source == source, !resource.id.objectID.isEmpty, resource.capabilities.read,
              case let .local(address) = resource.address.value else { return false }
        return address.path.first == 0x2F
    }

    init(untrackedCenter resource: FolioResource) {
        center = Node(id: Key(kind: .file, id: String(repeating: "0", count: 32)), name: resource.displayName)
        neighbors = []
        edges = [:]
        truncated = false
        untrackedCenter = resource
    }

    init(center key: Key, outgoing: [Edge], snapshot: FolioInspectorRelationSnapshot,
         source: FolioSourceKey, project: AttributeScope?) throws {
        let targets = snapshot.targets.compactMap { Node($0, source: source) }
        let resolved = Dictionary(targets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let center = resolved[key] else { throw InspectorFailure.unavailable }
        self.center = center
        untrackedCenter = nil
        var nodes = [Node]()
        var edges = [Key: [Edge]]()
        var seen = Set<Edge>()
        func connect(_ edge: Edge, _ node: Node) {
            guard edge.scope == .global || edge.scope == project,
                  !edge.label.isEmpty, seen.insert(edge).inserted else { return }
            if node.id != key, edges[node.id] == nil { nodes.append(node) }
            edges[node.id, default: []].append(edge)
        }
        for edge in outgoing where edge.from == key {
            if let node = resolved[edge.to] { connect(edge, node) }
        }
        for link in snapshot.backlinks {
            guard let node = Node(link.source, source: source), node.id.kind == .file else { continue }
            connect(Edge(from: node.id, to: key, scope: link.scope, label: link.fieldLabel), node)
        }
        neighbors = nodes
        self.edges = edges
        truncated = snapshot.hasMoreBacklinks
    }
}

@MainActor
struct BrowserGraphReader {
    typealias Key = BrowserGraph.Key

    enum Origin: Hashable {
        case row(FolioResource)
        case target(Key)
    }

    let context: FolioContext
    let source: FolioSourceKey
    let project: AttributeScope?

    /// Never navigate using the snapshot's old name or address.
    func resolve(_ key: Key) async throws -> FolioInspectorRelationTarget {
        let target = try await InspectorRelationClient(context: context, source: source).resolve(key)
        try Task.checkCancellation()
        guard BrowserGraph.Node(target, source: source)?.id == key else { throw InspectorFailure.unavailable }
        return target
    }

    func load(_ origin: Origin) async throws -> BrowserGraph {
        let key: Key
        var outgoing = [BrowserGraph.Edge]()
        if case let .target(collection) = origin, collection.kind == .collection {
            key = collection
        } else {
            let resource: FolioResource
            switch origin {
            case let .row(item): resource = item
            case let .target(file): resource = try await resolve(file).resource
            }
            guard BrowserGraph.readable(resource, source: source) else { throw InspectorFailure.unavailable }
            let repository = LocalAttributeRepository(context: context)
            _ = try await repository.load([resource], projectScope: project)
            let item = resource.id.objectID
            guard repository.instanceID == source.instanceID else { throw InspectorFailure.invalidReply }
            guard let id = repository.folioID(forItemKey: item),
                  let file = Key(identifier: "file:" + id) else {
                if case .row = origin { return BrowserGraph(untrackedCenter: resource) }
                throw InspectorFailure.unavailable
            }
            if case let .target(expected) = origin, file != expected { throw InspectorFailure.unavailable }
            key = file
            for scope in [AttributeScope.global, project].compactMap({ $0 }) {
                let states = repository.readValues(itemKeys: [item], scope: scope)[item]
                for field in repository.listDefinitions(scope: scope) where field.valueType == .relation {
                    if case let .relation(target) = states?[field.fieldKey]?.value {
                        outgoing.append(.init(from: file, to: target, scope: scope, label: field.label))
                    }
                }
            }
        }

        let keys = Array(Set([key.identifier] + outgoing.map { $0.to.identifier })).sorted()
        var snapshot = FolioInspectorRelationSnapshot()
        for start in stride(from: 0, to: keys.count, by: 128) {
            try Task.checkCancellation()
            let targets = Array(keys[start...].prefix(128))
            let page = try await context.information.relations(targets: targets, backlinks: start == 0 ? key.identifier : nil)
            guard page.targets.map(\.key) == targets else { throw InspectorFailure.invalidReply }
            if start == 0 { snapshot = page } else { snapshot.targets += page.targets }
        }
        try Task.checkCancellation()
        return try BrowserGraph(center: key, outgoing: outgoing, snapshot: snapshot, source: source, project: project)
    }
}
