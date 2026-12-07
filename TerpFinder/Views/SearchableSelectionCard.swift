import SwiftUI

/// A card that opens a searchable picker sheet (native List + .searchable).
/// Uses a sheet rather than an inline list: the nested ScrollView version broke taps on device.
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

    @State private var showingPicker = false

    private var selectedItem: Item? { items.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                showingPicker = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: systemImage)
                        .font(.title3)
                        .foregroundStyle(isEnabled ? Color.terpRed : .secondary)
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
                        .accessibilityHidden(true)
                }
                .padding(16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .accessibilityLabel("\(title), \(selectedItem.map(label) ?? (isEnabled ? "none selected" : disabledHint))")
            .accessibilityHint(isEnabled ? "Opens a searchable list" : "Unavailable")

            footer().padding(.horizontal, 16).padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(.separator), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .opacity(isEnabled ? 1 : 0.5)
        .sheet(isPresented: $showingPicker) {
            PickerSheet(title: title, items: items, selection: $selection, label: label, searchText: searchText)
        }
    }
}

private struct PickerSheet<Item: Identifiable>: View {
    let title: String
    let items: [Item]
    @Binding var selection: Item.ID?
    let label: (Item) -> String
    let searchText: (Item) -> String

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter { searchText($0).localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(filtered) { item in
                    Button {
                        selection = item.id
                        dismiss()
                    } label: {
                        HStack {
                            Text(label(item)).foregroundStyle(.primary)
                            Spacer()
                            if item.id == selection {
                                Image(systemName: "checkmark").foregroundStyle(Color.terpRed)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(item.id == selection ? .isSelected : [])
                }
            }
            .overlay {
                if filtered.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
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
