import SwiftUI

extension AttributeSession {
    func listFields(project: AttributeScope?) -> [AttributeDefinitionRecord] {
        definitions() + (project.map { definitions(scope: $0) } ?? [])
    }

    func columnText(for item: BrowserItem, field: AttributeDefinitionRecord) -> String {
        let key = Self.itemKey(for: item)
        if field.valueType == .formula {
            _ = revision
            let localFiles = repository as? LocalAttributeRepository
            return localFiles?.formulaOutput(attributeID: field.id, itemKeys: [key])?.label ?? "—"
        }
        let state = fieldStateMap(itemKeys: [key], scope: field.scope)[key]?[field.fieldKey]
        return state?.value?.displayText(using: field) ?? "—"
    }

    func canEditColumn(for item: BrowserItem, field: AttributeDefinitionRecord, project: AttributeScope?) -> Bool {
        guard !field.readOnly, field.valueType != .formula,
              field.scope == .global || field.scope == project,
              item.resource?.capabilities.write == true,
              repository.definition(scope: field.scope, fieldKey: field.fieldKey) == field else { return false }
        if let localFiles = repository as? LocalAttributeRepository {
            return (field.scope == .global || localFiles.projectAvailable)
                && localFiles.folioID(forItemKey: Self.itemKey(for: item)) != nil
        }
        return true
    }
}

/// The list always renders the confirmed value, including while the inspector
/// editor has an unsaved draft, a pending request or a version conflict.
struct ListAttributeCell: View {
    let browser: BrowserState
    let item: BrowserItem
    let field: AttributeDefinitionRecord
    let session: AttributeSession
    let selection: LiveInspectorAttributes.Selection
    let tint: RowStyle.Tint?
    @Environment(CollectionNavigator.self) private var navigator: CollectionNavigator?
    @State private var editing = false

    private var editable: Bool {
        browser.requestID == nil && browser.failedLocation == nil &&
            session.canEditColumn(for: item, field: field, project: selection.projectScope)
    }

    private var relations: InspectorRelationEnvironment? {
        guard field.valueType == .relation, let context = browser.localFiles?.context else { return nil }
        return SelectionInspector.relations(browser: browser, attributeContext: context, collectionNavigator: navigator)
    }

    var body: some View {
        let value = session.columnText(for: item, field: field)
        let label = BrowserCalendar.label(field)
        let cell = Text(verbatim: value).formatTint(tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        if editable {
            cell.help("\(label) · \(value)（点按编辑）")
                .onTapGesture { editing = true }
                .accessibilityAction(named: "编辑" + label) { editing = true }
                .popover(isPresented: $editing) {
                    editor
                }
        } else {
            cell.help("\(label) · \(value)（只读）")
        }
    }

    private var editor: some View {
        let key = AttributeSession.itemKey(for: item)
        let source = browser.viewSource
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: item.name).font(.headline).lineLimit(1).truncationMode(.middle)
            AttributeFieldRow(definition: field, itemKeys: [key], session: session, relations: relations,
                              canSubmit: {
                guard editable, browser.viewSource == source, browser.presentedKind == .list,
                      browser.inspectorProjectScope == selection.projectScope,
                      let context = browser.localFiles?.context,
                      selection.contextID == ObjectIdentifier(context),
                      browser.visibleItems.contains(where: { $0.id == item.id && $0.resource == item.resource })
                else {
                    session.errorMessage = "资源或属性已变化，请重新打开此列。"
                    return false
                }
                return true
            }, didSave: {
                editing = false
                if browser.viewSource == source {
                    browser.refreshCollection(afterEditing: item, label: field.label)
                }
            })
            if let error = session.errorMessage,
               session.conflict(for: field.fieldKey, itemKeys: [key], scope: field.scope) == nil {
                Text(error).font(.callout).foregroundStyle(.red).lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("listAttributeError")
            }
        }
        .frame(width: 260, alignment: .leading)
        .padding()
        .onAppear { session.errorMessage = nil }
        .onDisappear {
            if session.conflict(for: field.fieldKey, itemKeys: [key], scope: field.scope) == nil {
                session.clearDraft(fieldKey: field.fieldKey, itemKeys: [key], scope: field.scope)
            }
        }
    }
}
