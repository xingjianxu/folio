import Foundation
import SwiftUI

/// Stable identifier of a Folio tag within a single Folio library.
/// Models the 32 lowercase hexadecimal character `TagId`.
struct TagID: Hashable, Codable, Sendable, Comparable, Identifiable, CustomStringConvertible {
    let rawValue: String

    var id: String { rawValue }
    var description: String { rawValue }

    init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    init(validated rawValue: String) throws {
        guard Self.isValid(rawValue) else { throw TagError.invalidTagID(rawValue) }
        self.rawValue = rawValue
    }

    static func make() -> TagID {
        let bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        return TagID(bytes.map { String(format: "%02x", $0) }.joined())
    }

    static func isValid(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }

    static func < (lhs: TagID, rhs: TagID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Resource reference carried by tag UI operations and drag payloads.
/// Keyed by persistent Folio identity when available, otherwise by item ID in sample mode.
struct TagItemRef: Hashable, Codable, Sendable {
    let itemKey: String
    let instanceID: String
    let displayName: String
    let sourcePath: String?

    init(itemKey: String, instanceID: String, displayName: String, sourcePath: String? = nil) {
        self.itemKey = itemKey
        self.instanceID = instanceID
        self.displayName = displayName
        self.sourcePath = sourcePath
    }
}

/// Semantic tag color palette paired with SF Symbols so color is never the sole indicator.
enum TagColor: String, CaseIterable, Codable, Sendable, Identifiable {
    case red, orange, yellow, green, blue, purple, pink, gray

    var id: String { rawValue }

    var label: String {
        switch self {
        case .red: "红"
        case .orange: "橙"
        case .yellow: "黄"
        case .green: "绿"
        case .blue: "蓝"
        case .purple: "紫"
        case .pink: "粉"
        case .gray: "灰"
        }
    }

    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .gray: .secondary
        }
    }

    static func resolve(_ rawValue: String?) -> TagColor? {
        guard let rawValue = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawValue.isEmpty else { return nil }
        return TagColor(rawValue: rawValue)
    }
}

/// Stored solely in Folio metadata; never imported from or written back to Finder tags.
struct TagRecord: Identifiable, Hashable, Codable, Sendable {
    let id: TagID
    let instanceID: String
    var parentID: TagID?
    var name: String
    var color: String?
    var icon: String?
    var aliases: [String]
    var description: String?
    var shortcut: String?
    var usageCount: UInt64
    var createdAt: Date
    var updatedAt: Date

    var resolvedColor: TagColor? { TagColor.resolve(color) }
    var tint: Color { resolvedColor?.color ?? .accentColor }
    var symbolName: String {
        let trimmed = icon?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false ? trimmed : nil) ?? "tag"
    }
}

/// Input parameters for creating a tag.
struct CreateTagInput: Equatable, Sendable {
    var name: String
    var parentID: TagID?
    var color: String?
    var icon: String?
    var aliases: [String]
    var description: String?
    var shortcut: String?
    var instanceID: String?

    init(
        name: String,
        parentID: TagID? = nil,
        color: String? = nil,
        icon: String? = nil,
        aliases: [String] = [],
        description: String? = nil,
        shortcut: String? = nil,
        instanceID: String? = nil
    ) {
        self.name = name
        self.parentID = parentID
        self.color = color
        self.icon = icon
        self.aliases = aliases
        self.description = description
        self.shortcut = shortcut
        self.instanceID = instanceID
    }
}

enum TagFieldPatch<Value: Equatable & Sendable>: Equatable, Sendable {
    case unchanged
    case clear
    case set(Value)
}

/// Partial update for editable tag attributes.
struct UpdateTagInput: Equatable, Sendable {
    var name: String?
    var color: TagFieldPatch<String>
    var icon: TagFieldPatch<String>
    var aliases: [String]?
    var description: TagFieldPatch<String>
    var shortcut: TagFieldPatch<String>

    init(
        name: String? = nil,
        color: TagFieldPatch<String> = .unchanged,
        icon: TagFieldPatch<String> = .unchanged,
        aliases: [String]? = nil,
        description: TagFieldPatch<String> = .unchanged,
        shortcut: TagFieldPatch<String> = .unchanged
    ) {
        self.name = name
        self.color = color
        self.icon = icon
        self.aliases = aliases
        self.description = description
        self.shortcut = shortcut
    }
}

/// Summary returned by batch assign/unassign.
struct BatchTagEditResult: Equatable, Sendable {
    let changedAssignments: UInt64
    let unchangedAssignments: UInt64
    let usageCounts: [TagID: UInt64]
}

/// Controls how non-source children of merged source tags are handled.
enum MergeChildrenPolicy: String, Equatable, Sendable {
    case reject
    case reparentToTarget
}

/// Input parameters for merging tags.
struct MergeTagsInput: Equatable, Sendable {
    let sourceTagIDs: [TagID]
    let targetTagID: TagID
    let childrenPolicy: MergeChildrenPolicy
    let addSourceNamesAsAliases: Bool

    init(
        sourceTagIDs: [TagID],
        targetTagID: TagID,
        childrenPolicy: MergeChildrenPolicy = .reject,
        addSourceNamesAsAliases: Bool = true
    ) {
        self.sourceTagIDs = sourceTagIDs
        self.targetTagID = targetTagID
        self.childrenPolicy = childrenPolicy
        self.addSourceNamesAsAliases = addSourceNamesAsAliases
    }
}

/// Summary returned by `mergeTags`.
struct MergeTagsResult: Equatable, Sendable {
    let target: TagRecord
    let removedTagIDs: [TagID]
    let migratedAssignments: UInt64
    let deduplicatedAssignments: UInt64
    let reparentedChildIDs: [TagID]
    let addedAliases: [String]
}

/// Target specification inside `SplitTagInput`.
struct SplitTagTarget: Equatable, Sendable {
    let tag: CreateTagInput
    let itemKeys: [String]?
    let inheritSourceAliases: Bool

    init(tag: CreateTagInput, itemKeys: [String]? = nil, inheritSourceAliases: Bool = false) {
        self.tag = tag
        self.itemKeys = itemKeys
        self.inheritSourceAliases = inheritSourceAliases
    }
}

/// Input parameters for splitting a tag.
struct SplitTagInput: Equatable, Sendable {
    let sourceTagID: TagID
    let targets: [SplitTagTarget]
    let removeSource: Bool
    let reparentChildrenTo: Int?

    init(
        sourceTagID: TagID,
        targets: [SplitTagTarget],
        removeSource: Bool = false,
        reparentChildrenTo: Int? = nil
    ) {
        self.sourceTagID = sourceTagID
        self.targets = targets
        self.removeSource = removeSource
        self.reparentChildrenTo = reparentChildrenTo
    }
}

/// Summary returned by `splitTag`.
struct SplitTagResult: Equatable, Sendable {
    let createdTags: [TagRecord]
    let sourceRemoved: Bool
    let migratedAssignments: UInt64
    let reparentedChildIDs: [TagID]
}

/// Summary returned by `migrateAssignments`.
struct MigrateTagAssignmentsResult: Equatable, Sendable {
    let migratedAssignments: UInt64
    let deduplicatedAssignments: UInt64
    let removedSourceAssignments: UInt64
    let sourceUsageCount: UInt64
    let targetUsageCount: UInt64
}

/// Tristate status of a tag across the currently selected items.
enum TagSelectionState: Equatable, Sendable {
    case off
    case mixed
    case on

    /// Clicking an `.off` or `.mixed` tag adds it to every selected item;
    /// clicking an `.on` tag removes it from every selected item.
    var nextToggleAdds: Bool {
        self != .on
    }

    var symbolName: String {
        switch self {
        case .off: "circle"
        case .mixed: "minus.circle.fill"
        case .on: "checkmark.circle.fill"
        }
    }

    var accessibilityValue: String {
        switch self {
        case .off: "未添加"
        case .mixed: "部分已选"
        case .on: "已添加"
        }
    }
}

/// Flattened node used by the sidebar tag tree outline.
struct TagTreeRow: Identifiable, Equatable, Sendable {
    let tag: TagRecord
    let depth: Int
    let hasChildren: Bool
    let isExpanded: Bool
    let subtreeUsageCount: UInt64
    let path: String

    var id: TagID { tag.id }
}

/// Active `#tag` navigation filter state.
struct TagFilter: Equatable, Sendable {
    let tagID: TagID
    var includeDescendants: Bool

    init(tagID: TagID, includeDescendants: Bool = true) {
        self.tagID = tagID
        self.includeDescendants = includeDescendants
    }
}

/// Ranked candidate produced by keyboard completion and `#` navigation.
struct TagNavigationMatch: Identifiable, Equatable, Sendable {
    let tag: TagRecord
    let path: String
    let matchedAlias: String?

    var id: TagID { tag.id }
}

enum TagError: LocalizedError, Equatable, Sendable {
    case invalidTagID(String)
    case invalidName
    case invalidField(String)
    case tagNotFound(TagID)
    case parentNotFound(TagID)
    case cycleDetected
    case hasChildren
    case crossInstanceReference(expected: String, found: String)
    case emptyBatch
    case invalidOperation(String)
    case assignmentNotFound(TagID, String)
    case simulatedFailure

    var errorDescription: String? {
        switch self {
        case .invalidTagID: "标签标识无效。"
        case .invalidName: "标签名称不能为空。"
        case .invalidField(let field): "标签字段「\(field)」无效。"
        case .tagNotFound: "找不到指定标签。"
        case .parentNotFound: "找不到父标签。"
        case .cycleDetected: "不能将标签移动到自身或其子标签下。"
        case .hasChildren: "此标签仍包含子标签，无法直接删除。"
        case .crossInstanceReference: "不能跨资料库操作标签引用。"
        case .emptyBatch: "请至少选择一个标签和一项资源。"
        case .invalidOperation(let message): message
        case .assignmentNotFound: "找不到要迁移的标签关联。"
        case .simulatedFailure: "标签操作失败，已回滚原有关系。"
        }
    }
}
