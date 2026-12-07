import SwiftUI

/// A card that expands inline into a search field plus a scrollable list of choices.
struct SearchableSelectionCard<Item: Identifiable, Footer: View>: View {
    let title: String
    let systemImage: String
    let placeholder: String
    var disabledHint: String = ""
    let items: [Item]
    @Binding var selection: Item.ID?
    let label: (Item) -> String
    let searchText: (Item) -> String
    var isEnabled: Bool = true
    @ViewBuilder var footer: () -> Footer

    @State private var expanded = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var selectedItem: Item? { items.first { $0.id == selection } }

    private var filtered: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter { searchText($0).localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                guard isEnabled else { return }
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                query = ""
                searchFocused = expanded
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: systemImage)
                        .font(.title3)
                        .foregroundStyle(isEnabled ? Color.accentColor : .secondary)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.caption).foregroundStyle(.secondary)
                        Text(selectedItem.map(label) ?? (isEnabled ? placeholder : disabledHint))
                            .font(.body)
                            .foregroundStyle(selectedItem == nil ? .secondary : .primary)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(selectedItem.map(label) ?? (isEnabled ? "none selected" : disabledHint))")
            .accessibilityHint(isEnabled ? (expanded ? "Collapses the list" : "Expands the list") : "Unavailable")

            if expanded && isEnabled {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($searchFocused)
                        .accessibilityLabel("Search \(title)")
                }
                .padding(10)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if filtered.isEmpty {
                            Text("No matches").foregroundStyle(.secondary).padding(.vertical, 12)
                        }
                        ForEach(filtered) { item in
                            Button {
                                selection = item.id
                                query = ""
                                searchFocused = false
                                withAnimation(.easeInOut(duration: 0.2)) { expanded = false }
                            } label: {
                                HStack {
                                    Text(label(item)).multilineTextAlignment(.leading)
                                    Spacer()
                                    if item.id == selection {
                                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(item.id == selection ? .isSelected : [])
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 300)
            }

            footer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
        .opacity(isEnabled ? 1 : 0.5)
    }
}

extension SearchableSelectionCard where Footer == EmptyView {
    init(title: String, systemImage: String, placeholder: String, disabledHint: String = "",
         items: [Item], selection: Binding<Item.ID?>, label: @escaping (Item) -> String,
         searchText: @escaping (Item) -> String, isEnabled: Bool = true) {
        self.init(title: title, systemImage: systemImage, placeholder: placeholder, disabledHint: disabledHint,
                  items: items, selection: selection, label: label, searchText: searchText,
                  isEnabled: isEnabled, footer: { EmptyView() })
    }
}
