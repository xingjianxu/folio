import Testing
@testable import Folio

struct CollectionHierarchyTests {
    @Test func moveTargetsExcludeCurrentParentAndSubtreeInOriginalOrder() {
        func record(_ id: String, under parent: String? = nil) -> FolioCollectionRecord {
            var record = FolioCollectionRecord()
            record.id = id
            record.name = id
            if let parent { record.parentID = parent }
            return record
        }

        let source = record("source", under: "parent")
        let leaf = record("leaf", under: "child")
        let cycle = record("a", under: "b")
        let tree = CollectionHierarchy([
            record("root"), record("parent", under: "root"), source,
            record("sibling", under: "parent"), leaf, record("child", under: "source"),
            record("orphan", under: "missing"), cycle, record("b", under: "a")
        ])
        #expect(tree.moveTargets(for: source).map(\.id) == ["root", "sibling", "orphan", "a", "b"])
        #expect(tree.children[nil]?.map(\.id) == ["root", "orphan"])
        #expect(tree.title(for: leaf) == "root / parent / source / child / leaf")
        #expect(tree.title(for: cycle) == "b / a")
        #expect(!tree.moveTargets(for: cycle).contains { ["a", "b"].contains($0.id) })
    }
}
