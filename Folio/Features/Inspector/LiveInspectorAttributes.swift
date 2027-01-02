import SwiftUI

struct LiveInspectorAttributes: View {
    struct Selection: Hashable {
        let contextID: ObjectIdentifier
        let resources: [FolioResource]
        let projectScope: AttributeScope?
    }

    let items: [BrowserItem]
    let selection: Selection
    let relationEnvironment: InspectorRelationEnvironment?
    @State private var repository: LocalAttributeRepository
    @State private var session: AttributeSession
    @State private var loaded = false
    @State private var failure: String?
    @State private var attempt = UUID()

    init(
        items: [BrowserItem], context: FolioContext, projectScope: AttributeScope?,
        relationEnvironment: InspectorRelationEnvironment? = nil
    ) {
        self.items = items
        self.relationEnvironment = relationEnvironment
        var seen = Set<FolioResourceID>()
        selection = Selection(
            contextID: ObjectIdentifier(context),
            resources: items.compactMap(\.resource).filter { seen.insert($0.id).inserted },
            projectScope: projectScope
        )
        let repository = LocalAttributeRepository(context: context)
        _repository = State(initialValue: repository)
        _session = State(initialValue: AttributeSession(repository: repository, testControlsEnabled: false))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.small) {
            if loaded {
                let revision = session.revision
                InspectorAttributesSection(
                    items: items, session: session, projectScope: selection.projectScope,
                    projectAvailable: repository.projectAvailable,
                    relations: relationEnvironment.map { environment in
                        InspectorRelationContext(environment: environment) { scope, label in
                            let definition = try await environment.client.define(scope: scope, label: label)
                            try Task.checkCancellation()
                            try repository.installDefinition(definition)
                            session.refreshSnapshot()
                        }
                    },
                    formulas: InspectorFormulaContext(
                        output: { repository.formulaOutput(attributeID: $0, itemKeys: $1) },
                        save: { try await repository.saveFormula(scope: $0, definition: $1, label: $2, expression: $3) }
                    )
                )
                .disabled(failure != nil)
                if let environment = relationEnvironment, selection.resources.count == 1,
                   let item = selection.resources.first, let id = repository.folioID(forItemKey: item.id.objectID) {
                    Divider()
                    InspectorRelationBacklinks(
                        target: .init(kind: .file, id: id), environment: environment, revision: revision
                    )
                }
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.secondary)
                Button("重新加载属性") { attempt = UUID() }
            } else if !loaded {
                ProgressView("正在加载属性").controlSize(.small)
            }
        }
        .task(id: attempt) { await load() }
    }

    private func load() async {
        failure = nil
        loaded = false
        guard !selection.resources.isEmpty,
              selection.resources.allSatisfy({ resource in
                  if case .local = resource.address.value { return true }
                  return false
              }) else {
            failure = "所选条目不支持持久属性"
            return
        }
        do {
            while !Task.isCancelled {
                let cursor = try await repository.load(selection.resources, projectScope: selection.projectScope)
                session.refreshSnapshot()
                loaded = true
                try await repository.observe(after: cursor)
            }
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
    }
}
