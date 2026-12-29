#if os(macOS)
import SwiftUI

struct BackupCategorySelection<Category: RawRepresentable & Hashable>: View where Category.RawValue == String {
    let options: [Category]
    @Binding var selected: Set<Category>
    let prefix: String
    var detail: ((Category) -> String)? = nil
    let title: (Category) -> String

    var body: some View {
        ForEach(options, id: \.self) { category in
            Toggle(isOn: Binding(
                get: { selected.contains(category) },
                set: { enabled in
                    if enabled { selected.insert(category) } else { selected.remove(category) }
                }
            )) {
                VStack(alignment: .leading) {
                    Text(title(category))
                    if let description = detail?(category) {
                        Text(description).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier(prefix + category.rawValue)
        }
    }
}
#endif
