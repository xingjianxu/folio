import Foundation

@MainActor
struct LocalTagRules {
    static let maximumFiles = 256

    let context: FolioContext
    let instanceID: String

    static func sources(in items: [BrowserItem]) -> [FolioActionSource] {
        var seen = Set<FolioResourceID>()
        return items.compactMap { item in
            guard let resource = item.resource,
                  case let .local(address) = resource.address.value,
                  address.kind == .file,
                  seen.insert(resource.id).inserted else { return nil }
            var source = FolioActionSource()
            source.id = resource.id
            source.address = resource.address
            return source
        }
    }

    func targets() async throws -> [FolioTagRuleTarget] {
        try await context.information.tagTargets()
    }

    func createTarget(_ name: String) async throws -> FolioTagRuleTarget {
        try await context.information.createTag(name)
    }

    func preview(_ request: FolioTagRuleRequest) async throws -> FolioTagRulePreview {
        try await context.information.previewTags(request)
    }

    func apply(_ rule: FolioTagRuleRequest, reviewed: FolioTagRulePreview) async throws -> TagRuleResult {
        try await context.information.applyTags(rule, reviewed: reviewed)
    }
}

extension FileInformation {
    func tagTargets() throws -> [FolioTagRuleTarget] {
        try open()
        var counts: [String: UInt64] = [:]
        for file in catalog.files.values {
            for tag in file.tags { counts[tag, default: 0] += 1 }
        }
        return catalog.tags.map { id, name in
            FolioTagRuleTarget.with {
                $0.tagID = id
                $0.path = name
                $0.usageCount = counts[id, default: 0]
            }
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func createTag(_ name: String) throws -> FolioTagRuleTarget {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 256, !title.contains("/") else { throw InformationError.invalid }
        return try change { state in
            guard !state.tags.values.contains(where: { $0.localizedCaseInsensitiveCompare(title) == .orderedSame }) else {
                throw InformationError.duplicates
            }
            let id = Catalog.id()
            state.tags[id] = title
            return FolioTagRuleTarget.with { $0.tagID = id; $0.path = title }
        }
    }

    func previewTags(_ rule: FolioTagRuleRequest) throws -> FolioTagRulePreview {
        try open()
        var result = FolioTagRulePreview()
        guard rule.enabled else { return result }
        let value = rule.matchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard catalog.tags[rule.tagID] != nil, rule.instanceID == source.instanceID,
              (1...256).contains(rule.files.count), !value.isEmpty else { throw InformationError.invalid }
        var seen = Set<FolioResourceID>()
        for selected in rule.files where seen.insert(selected.id).inserted {
            guard let entry = try? resource(selected), entry.address.local.kind == .file else { throw InformationError.stale }
            switch rule.matchKind {
            case .extensionEquals:
                let ext = (entry.displayName as NSString).pathExtension
                guard !ext.isEmpty, ext.localizedCaseInsensitiveCompare(String(value.drop(while: { $0 == "." }))) == .orderedSame else { continue }
            case .nameContains: guard entry.displayName.localizedCaseInsensitiveContains(value) else { continue }
            default: throw InformationError.invalid
            }
            result.matches.append(.with {
                $0.id = entry.id
                $0.displayName = entry.displayName
                $0.alreadyTagged = catalog.folioID(for: entry.id).flatMap { catalog.files[$0]?.tags.contains(rule.tagID) } ?? false
            })
        }
        return result
    }

    func applyTags(_ rule: FolioTagRuleRequest, reviewed: FolioTagRulePreview) throws -> TagRuleResult {
        let actual = try previewTags(rule)
        guard actual.matches.map(\.id) == reviewed.matches.map(\.id) else { throw InformationError.stale }
        let matched = Set(actual.matches.map(\.id))
        return try change { state in
            var result = TagRuleResult()
            for reference in rule.files where matched.contains(reference.id) {
                let id = state.identify(try resource(reference))
                var inserted = false
                state.updateRecord(id) { inserted = $0.tags.insert(rule.tagID).inserted }
                if inserted {
                    result.changedAssignments += 1
                } else { result.unchangedAssignments += 1 }
            }
            return result
        }
    }
}
