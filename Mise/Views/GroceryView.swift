import SwiftUI

struct GroceryView: View {

    @EnvironmentObject var groceryVM: GroceryViewModel
    @EnvironmentObject var libraryVM: RecipeLibraryViewModel

    @State private var showClearAllConfirm = false
    @State private var showPantryStaples = false
    @State private var showAddItem = false

    var body: some View {
        NavigationStack {
            Group {
                if groceryVM.items.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .background(MiseTheme.background)
            .safeAreaBar(edge: .top) { customHeader }
            .toolbar(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .miseAdaptiveToolbar()
            .miseToolbar {
                ToolbarItemGroup(placement: .topBarTrailing) { headerButtons }
            }
            .overlay(alignment: .bottom) { categorizingOverlay }
            .animation(.spring(duration: 0.3), value: groceryVM.isCategorizing)
            .miseStyle()
            .task { await groceryVM.load() }
            .alert("Couldn't sync groceries", isPresented: Binding(
                get: { groceryVM.error != nil },
                set: { if !$0 { groceryVM.error = nil } }
            )) {
                Button("OK", role: .cancel) { groceryVM.error = nil }
            } message: {
                Text(groceryVM.error ?? "")
            }
            .confirmationDialog("Clear the whole list?",
                                isPresented: $showClearAllConfirm,
                                titleVisibility: .visible) {
                Button("Clear All Items", role: .destructive) {
                    Task { await groceryVM.clearAll() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes every item — checked and unchecked.")
            }
            .sheet(isPresented: $showPantryStaples) {
                PantryStaplesView(recipes: libraryVM.recipes)
            }
            .sheet(isPresented: $showAddItem) {
                AddGroceryItemSheet { name in
                    await groceryVM.add(name)
                }
            }
        }
    }

    // MARK: - Custom header (single line, glass capsule on the right)

    private var customHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Groceries")
                    .font(.system(.largeTitle, design: .serif).weight(.bold))
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// Individual add/menu controls for the adaptive system toolbar.
    private var headerButtons: some View {
        Group {
            Button {
                showAddItem = true
            } label: {
                headerIcon("plus")
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    showPantryStaples = true
                } label: {
                    Label("Pantry Staples", systemImage: "basket")
                }
                if !groceryVM.items.isEmpty {
                    Divider()
                    Button {
                        Task { await groceryVM.sortUncategorized() }
                    } label: {
                        Label("Sort with AI", systemImage: "sparkles")
                    }
                    ShareLink(item: groceryVM.shareText) {
                        Label("Share List", systemImage: "square.and.arrow.up")
                    }
                    if groceryVM.checkedCount > 0 {
                        Button(role: .destructive) {
                            Task { await groceryVM.clearChecked() }
                        } label: {
                            Label("Clear \(groceryVM.checkedCount) Checked", systemImage: "checkmark.circle")
                        }
                    }
                    Button(role: .destructive) {
                        showClearAllConfirm = true
                    } label: {
                        Label("Clear All Items", systemImage: "trash")
                    }
                }
            } label: {
                headerIcon("ellipsis")
            }
            .buttonStyle(.plain)
        }
    }

    private func headerIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.orange)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var subtitle: String {
        let total = groceryVM.items.count
        guard total > 0 else { return "Nothing on the list" }
        let remaining = total - groceryVM.checkedCount
        return "\(remaining) to get · \(total) item\(total == 1 ? "" : "s")"
    }

    // MARK: - Categorizing overlay

    @ViewBuilder
    private var categorizingOverlay: some View {
        if groceryVM.isCategorizing {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                Text("Sorting into aisles…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(MiseTheme.textPrimary, in: Capsule())
            .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
            .padding(.bottom, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - List

    private var list: some View {
        List {
            ForEach(groceryVM.sections, id: \.section) { group in
                Section {
                    ForEach(group.items) { item in
                        row(item)
                            .listRowBackground(MiseTheme.background)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task { await groceryVM.delete(item) }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                } header: {
                    Label(group.section.rawValue, systemImage: group.section.systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MiseTheme.textSecondary)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(MiseTheme.background)
    }

    private func row(_ item: GroceryItem) -> some View {
        Button {
            Task { await groceryVM.toggleChecked(item) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(item.isChecked ? MiseTheme.accent : MiseTheme.textSecondary.opacity(0.4))
                Text(item.displayText)
                    .font(.body)
                    .strikethrough(item.isChecked, color: MiseTheme.textSecondary)
                    .foregroundStyle(item.isChecked ? MiseTheme.textSecondary : MiseTheme.textPrimary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "cart")
                .font(.system(size: 48))
                .foregroundStyle(MiseTheme.textSecondary)
            Text("Your grocery list is empty")
                .font(.title3.bold())
                .foregroundStyle(MiseTheme.textPrimary)
            Text("Tap + to add an item, or add a recipe's ingredients from its page.")
                .font(.subheadline)
                .foregroundStyle(MiseTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Add Item sheet

/// Modal entry point for adding items, replacing the persistent text field
/// that used to live below the header. The field is auto-focused on open;
/// each Return submits the typed item via `onAdd` and clears the field for
/// the next one, so a burst of items can still be typed in sequence without
/// dismissing the sheet. Submitting an empty field dismisses.
private struct AddGroceryItemSheet: View {
    let onAdd: (String) async -> Void

    @State private var newItem = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(MiseTheme.accent)
                    TextField("Item name", text: $newItem)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(submit)
                    if !newItem.isEmpty {
                        Button {
                            newItem = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(MiseTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(MiseTheme.surface)
                .clipShape(Capsule())
                .padding(.horizontal, 20)
                .padding(.top, 20)

                Text("Tip: hit Return after each item to keep adding.")
                    .font(.footnote)
                    .foregroundStyle(MiseTheme.textSecondary)
                    .padding(.horizontal, 24)
                    .padding(.top, 10)

                Spacer()
            }
            .background(MiseTheme.background)
            .navigationTitle("Add Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { focused = true }
            .miseStyle()
        }
    }

    /// Hand-rolled to mirror the old persistent-field behaviour: Return on a
    /// non-empty value adds the item and keeps focus (so several can be typed
    /// back-to-back); Return on an empty field exits the sheet.
    private func submit() {
        let text = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        newItem = ""
        guard !text.isEmpty else {
            dismiss()
            return
        }
        focused = true
        Task { await onAdd(text) }
    }
}
