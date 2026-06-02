import SwiftUI
import UniformTypeIdentifiers

struct BatchImportView: View {

    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @StateObject private var vm = BatchImportViewModel()
    @Environment(\.dismiss) private var dismiss
    @State private var showFileImporter = false

    var body: some View {
        NavigationStack {
            Group {
                switch vm.phase {
                case .chooseFiles:  chooseFiles
                case .chooseSource: chooseSource
                case .running:      progressScreen("Importing")
                case .review:       review
                case .committing:   progressScreen("Saving")
                case .done:         done
                }
            }
            .background(MiseTheme.background)
            .navigationTitle("Import from Instagram")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(vm.phase == .done ? "Done" : "Cancel") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showFileImporter,
                          allowedContentTypes: [.json],
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { vm.loadFiles(urls) }
            }
            .alert("Couldn't read the export", isPresented: Binding(
                get: { vm.error != nil },
                set: { if !$0 { vm.error = nil } }
            )) {
                Button("OK", role: .cancel) { vm.error = nil }
            } message: {
                Text(vm.error ?? "")
            }
        }
        .miseStyle()
    }

    // MARK: - Choose files

    private var chooseFiles: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 50))
                .foregroundStyle(MiseTheme.accent)
            Text("Import saved recipes")
                .font(.title3.bold())
                .foregroundStyle(MiseTheme.textPrimary)
            Text("Choose saved_posts.json and/or saved_collections.json from your Instagram data export.")
                .font(.subheadline)
                .foregroundStyle(MiseTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button {
                showFileImporter = true
            } label: {
                Text("Choose Files")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 13)
                    .background(MiseTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Choose source

    private var chooseSource: some View {
        List {
            Section {
                ForEach(vm.sources) { source in
                    Button {
                        let existing = Set(libraryVM.recipes.compactMap(\.sourceURL))
                        Task { await vm.runImport(source: source, existing: existing) }
                    } label: {
                        HStack {
                            Text(source.label)
                                .foregroundStyle(MiseTheme.textPrimary)
                            Spacer()
                            Text("\(source.posts.count)")
                                .foregroundStyle(MiseTheme.textSecondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MiseTheme.textSecondary.opacity(0.5))
                        }
                    }
                }
            } header: {
                Text("Choose what to import")
            } footer: {
                Text("Each post's caption is sent for recipe extraction. You'll review the results before anything is saved.")
            }
        }
    }

    // MARK: - Progress (running / committing)

    private func progressScreen(_ verb: String) -> some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView(value: Double(vm.processed), total: Double(max(vm.total, 1)))
                .tint(MiseTheme.accent)
                .padding(.horizontal, 44)
            Text("\(verb) \(vm.processed) of \(vm.total)…")
                .font(.subheadline)
                .foregroundStyle(MiseTheme.textSecondary)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Review

    private var review: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    ForEach(vm.items) { item in
                        reviewRow(item)
                    }
                } header: {
                    Text(reviewHeader)
                }
            }
            commitBar
        }
    }

    private var reviewHeader: String {
        var text = "\(vm.successCount) found"
        if vm.skippedCount > 0 { text += " · \(vm.skippedCount) skipped" }
        return text
    }

    @ViewBuilder
    private func reviewRow(_ item: BatchImportViewModel.Item) -> some View {
        switch item.status {
        case .imported:
            Button {
                vm.toggle(item)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.include ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 21))
                        .foregroundStyle(item.include ? MiseTheme.accent : MiseTheme.textSecondary.opacity(0.4))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.recipe?.title ?? "Untitled recipe")
                            .font(.body)
                            .foregroundStyle(MiseTheme.textPrimary)
                        if let count = item.recipe?.ingredients.count {
                            Text("\(count) ingredient\(count == 1 ? "" : "s")")
                                .font(.caption)
                                .foregroundStyle(MiseTheme.textSecondary)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        case .duplicate:
            skippedRow(item.post, detail: "Already in your library",
                       systemImage: "checkmark.circle")
        case .failed(let reason):
            skippedRow(item.post, detail: reason,
                       systemImage: "exclamationmark.triangle")
        }
    }

    private func skippedRow(_ post: SavedPost, detail: String, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 21))
                .foregroundStyle(MiseTheme.textSecondary.opacity(0.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(post.shortcode)
                    .font(.body)
                    .foregroundStyle(MiseTheme.textSecondary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(MiseTheme.textSecondary)
                    .lineLimit(2)
            }
            Spacer()
        }
    }

    private var commitBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                Task { await vm.commit(into: libraryVM) }
            } label: {
                Text(vm.selectedCount > 0 ? "Add \(vm.selectedCount) to Library" : "Nothing selected")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(vm.selectedCount > 0
                                ? MiseTheme.accent
                                : MiseTheme.textSecondary.opacity(0.4),
                                in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(vm.selectedCount == 0)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(MiseTheme.background)
    }

    // MARK: - Done

    private var done: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 50))
                .foregroundStyle(.green)
            Text("Added \(vm.importedCount) recipe\(vm.importedCount == 1 ? "" : "s")")
                .font(.title3.bold())
                .foregroundStyle(MiseTheme.textPrimary)
            Text("Saved to your current library.")
                .font(.subheadline)
                .foregroundStyle(MiseTheme.textSecondary)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
