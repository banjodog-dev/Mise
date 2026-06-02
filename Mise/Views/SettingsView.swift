import SwiftUI
import CloudKit
import UniformTypeIdentifiers

struct SettingsView: View {

    @EnvironmentObject var cloudKit: CloudKitService
    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @EnvironmentObject var categoryVM: CategoryViewModel

    @State private var share: CKShare? = nil
    @State private var isFetchingShare = false
    @State private var shareError: String? = nil
    @State private var showLeaveConfirm = false
    @State private var isLeaving = false
    @State private var leaveError: String? = nil
    @State private var diagnostics: [String] = []
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var showImporter = false
    @State private var exportFile: ExportFile? = nil
    @State private var transferStatus: String? = nil
    @State private var showBatchImport = false
    @State private var isTagging = false
    @State private var tagStatus: String? = nil

    @AppStorage(CK.sharedNotificationsKey) private var notifyOnLibraryUpdates = true
    @AppStorage(CK.userDisplayNameKey) private var userName = ""

    /// Flip to `true` to surface the share-link debug log in Settings again.
    /// Off by default — the log was only useful while wiring up CloudKit
    /// sharing and clutters the screen the rest of the time.
    private let showSharingDiagnostics = false

    var body: some View {
        NavigationStack {
            Form {
                iCloudSection
                sharingSection
                libraryBackupSection
                instagramImportSection
                aiTagsSection
                if showSharingDiagnostics {
                    diagnosticsSection
                }
                aboutSection
            }
            .safeAreaBar(edge: .top) { settingsHeader }
            .toolbar(.hidden, for: .navigationBar)
            .task {
                await cloudKit.refreshLibraryShareStatus()
                if showSharingDiagnostics {
                    diagnostics = ShareLog.entries
                }
            }
            .background {
                ShareSheetPresenter(
                    share: $share,
                    container: CK.container,
                    onSharingChanged: { Task { await cloudKit.refreshLibraryShareStatus() } }
                )
            }
            .sheet(item: $exportFile) { file in
                ActivityView(items: [file.url])
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result {
                    Task { await runImport(url) }
                }
            }
            .sheet(isPresented: $showBatchImport) {
                BatchImportView()
            }
        }
    }

    // MARK: - Header

    private var settingsHeader: some View {
        HStack(alignment: .center) {
            Text("Settings")
                .font(.system(.largeTitle, design: .serif).weight(.bold))
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - iCloud

    private var iCloudSection: some View {
        Section("iCloud") {
            LabeledContent("Status") {
                Label(accountStatusText, systemImage: accountStatusIcon)
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(accountStatusColor)
            }
        }
    }

    // MARK: - Sharing

    private var sharingSection: some View {
        Section {
            if cloudKit.sharedLibraryAvailable {
                recipientControls
            } else {
                ownerControls
            }
        } header: {
            Text("Sharing")
        } footer: {
            if cloudKit.sharedLibraryAvailable {
                Text("New recipes are saved to the library selected above. Your own and shared libraries stay separate.")
            } else {
                Text("Your name labels the library when you share it — recipients see it as “Your Name's Recipes.”")
            }
        }
    }

    @ViewBuilder
    private var recipientControls: some View {
        Picker("Library", selection: librarySelection) {
            Text("My Library").tag(false)
            Text("Shared Library").tag(true)
        }
        .pickerStyle(.segmented)

        Toggle(isOn: $notifyOnLibraryUpdates) {
            Label("Notify me of new recipes", systemImage: "bell.badge")
        }
        .onChange(of: notifyOnLibraryUpdates) { _, enabled in
            Task { await cloudKit.applySharedLibrarySubscription(enabled: enabled) }
        }

        Button(role: .destructive) {
            showLeaveConfirm = true
        } label: {
            if isLeaving {
                HStack(spacing: 8) { ProgressView(); Text("Leaving…") }
            } else {
                Label("Leave Shared Library", systemImage: "person.fill.xmark")
            }
        }
        .disabled(isLeaving)
        .confirmationDialog("Leave shared library?",
                            isPresented: $showLeaveConfirm,
                            titleVisibility: .visible) {
            Button("Leave", role: .destructive) {
                Task { await leaveSharedLibrary() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll stop seeing the shared recipes and their notifications. Your own library isn't affected, and you can rejoin from a new invite link.")
        }

        if let leaveError {
            Text(leaveError)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var ownerControls: some View {
        TextField("Your name", text: $userName)
            .textContentType(.name)
            .autocorrectionDisabled()

        if let summary = cloudKit.libraryShareSummary {
            Label("Shared with \(summary)", systemImage: "person.2.fill")
                .foregroundStyle(.green)
        }

        Button {
            Task { await fetchAndShare() }
        } label: {
            if isFetchingShare {
                HStack(spacing: 8) { ProgressView(); Text("Preparing…") }
            } else {
                Label(cloudKit.libraryShareSummary == nil ? "Share Library" : "Manage Sharing",
                      systemImage: "square.and.arrow.up")
            }
        }
        .disabled(isFetchingShare || cloudKit.accountStatus != .available)

        if let shareError {
            Text(shareError)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section("About") {
            LabeledContent {
                Text("Mise")
            } label: {
                Label("App", systemImage: "fork.knife")
            }
            LabeledContent {
                Text(appVersion)
            } label: {
                Label("Version", systemImage: "number")
            }
            LabeledContent {
                Text(CK.containerID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } label: {
                Label("iCloud Container", systemImage: "icloud")
            }
        }
    }

    // MARK: - Library Backup

    private var libraryBackupSection: some View {
        Section {
            Button {
                Task { await runExport() }
            } label: {
                if isExporting {
                    HStack(spacing: 8) { ProgressView(); Text("Preparing export…") }
                } else {
                    Label("Export Library", systemImage: "square.and.arrow.up.on.square")
                }
            }
            .disabled(isExporting || isImporting || cloudKit.accountStatus != .available)

            Button {
                showImporter = true
            } label: {
                if isImporting {
                    HStack(spacing: 8) { ProgressView(); Text("Importing…") }
                } else {
                    Label("Import Library", systemImage: "square.and.arrow.down.on.square")
                }
            }
            .disabled(isExporting || isImporting || cloudKit.accountStatus != .available)

            if let transferStatus {
                Text(transferStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Library Backup")
        } footer: {
            Text("Export saves your whole library — recipes, categories, and images — to one file. Import adds everything from a file into the library you're currently viewing.")
        }
    }

    // MARK: - Instagram Import

    private var instagramImportSection: some View {
        Section {
            Button {
                showBatchImport = true
            } label: {
                Label("Import from Instagram", systemImage: "square.and.arrow.down")
            }
            .disabled(cloudKit.accountStatus != .available)
        } header: {
            Text("Recipes")
        } footer: {
            Text("Batch-import recipes from your Instagram saved posts using a data export.")
        }
    }

    // MARK: - AI Tags

    private var aiTagsSection: some View {
        Section {
            Button {
                Task { await runAutoTag() }
            } label: {
                if isTagging {
                    HStack(spacing: 8) { ProgressView(); Text(tagStatus ?? "Tagging…") }
                } else {
                    Label("Auto-tag My Recipes", systemImage: "tag")
                }
            }
            .disabled(isTagging || cloudKit.accountStatus != .available)

            if let tagStatus, !isTagging {
                Text(tagStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("AI Tags")
        } footer: {
            Text("Uses AI to add tags (like “meal prep” or “high protein”) to recipes that don't have any yet. Recipes you've already tagged are left untouched.")
        }
    }

    // MARK: - Sharing Diagnostics

    private var diagnosticsSection: some View {
        Section {
            if diagnostics.isEmpty {
                Text("No share activity recorded yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(diagnostics.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            Button("Clear Log", role: .destructive) {
                ShareLog.clear()
                diagnostics = []
            }
            .disabled(diagnostics.isEmpty)
        } header: {
            Text("Sharing Diagnostics")
        } footer: {
            Text("Step-by-step log of share-link handling. After tapping a share invite, open this screen and screenshot it.")
        }
    }

    // MARK: - Helpers

    private var librarySelection: Binding<Bool> {
        Binding(
            get: { cloudKit.isShared },
            set: { cloudKit.selectLibrary(shared: $0) }
        )
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    private var accountStatusText: String {
        switch cloudKit.accountStatus {
        case .available:              return "Signed in"
        case .noAccount:              return "No account"
        case .restricted:             return "Restricted"
        case .couldNotDetermine:      return "Unknown"
        case .temporarilyUnavailable: return "Temporarily unavailable"
        @unknown default:             return "Unknown"
        }
    }

    private var accountStatusColor: Color {
        cloudKit.accountStatus == .available ? .green : .red
    }

    private var accountStatusIcon: String {
        cloudKit.accountStatus == .available ? "checkmark.icloud.fill" : "exclamationmark.icloud.fill"
    }

    private func fetchAndShare() async {
        isFetchingShare = true
        shareError = nil
        defer { isFetchingShare = false }
        do {
            share = try await cloudKit.fetchOrCreateShare()
        } catch {
            shareError = error.localizedDescription
        }
    }

    private func leaveSharedLibrary() async {
        isLeaving = true
        leaveError = nil
        defer { isLeaving = false }
        do {
            try await cloudKit.leaveSharedLibrary()
        } catch {
            leaveError = error.localizedDescription
        }
    }

    private func runExport() async {
        isExporting = true
        transferStatus = nil
        defer { isExporting = false }
        do {
            async let recipesTask = cloudKit.fetchRecipes()
            async let categoriesTask = cloudKit.fetchCategories()
            let (recipes, categories) = try await (recipesTask, categoriesTask)
            let file = try LibraryTransfer.makeArchiveFile(recipes: recipes, categories: categories)
            exportFile = ExportFile(url: file)
            transferStatus = "Exported \(recipes.count) recipes and \(categories.count) categories."
        } catch {
            transferStatus = "Export failed: \(error.localizedDescription)"
        }
    }

    /// Backfills tags onto every recipe that has none, in small batches so a
    /// transient backend failure only loses one batch instead of the whole run.
    private func runAutoTag() async {
        isTagging = true
        tagStatus = nil
        defer { isTagging = false }

        let untagged = libraryVM.recipes.filter { $0.tags.isEmpty }
        guard !untagged.isEmpty else {
            tagStatus = "All recipes are already tagged."
            return
        }

        let service = ImportService()
        let batchSize = 10
        var tagged = 0
        var processed = 0

        for start in stride(from: 0, to: untagged.count, by: batchSize) {
            let batch = Array(untagged[start..<min(start + batchSize, untagged.count)])
            do {
                let map = try await service.suggestTags(for: batch)
                for recipe in batch {
                    guard let tags = map[recipe.id], !tags.isEmpty else { continue }
                    var updated = recipe
                    updated.tags = tags
                    await libraryVM.save(updated)
                    tagged += 1
                }
            } catch {
                // Skip the failed batch and keep going.
            }
            processed += batch.count
            tagStatus = "Tagged \(processed) of \(untagged.count)…"
        }

        tagStatus = "Added tags to \(tagged) recipe\(tagged == 1 ? "" : "s")."
    }

    private func runImport(_ url: URL) async {
        isImporting = true
        transferStatus = nil
        defer { isImporting = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let archive = try LibraryTransfer.readArchive(from: url)
            let result = await LibraryTransfer.importArchive(archive, into: cloudKit) { done, total in
                transferStatus = "Importing \(done) of \(total)…"
            }
            await libraryVM.load()
            await categoryVM.load()
            var message = "Imported \(result.recipesImported) recipes"
            if result.categoriesImported > 0 {
                message += " and \(result.categoriesImported) categories"
            }
            if result.failures > 0 {
                message += " — \(result.failures) failed"
            }
            transferStatus = message
        } catch {
            transferStatus = "Import failed: \(error.localizedDescription)"
        }
    }
}

private struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// Wraps UIActivityViewController so an exported file can be shared via .sheet.
private struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// UIViewControllerRepresentable to present UICloudSharingController.
private struct ShareSheetPresenter: UIViewControllerRepresentable {
    @Binding var share: CKShare?
    let container: CKContainer
    var onSharingChanged: () -> Void = {}

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard let share, !context.coordinator.isPresenting else { return }
        context.coordinator.isPresenting = true
        let sharingVC = UICloudSharingController(share: share, container: container)
        sharingVC.delegate = context.coordinator
        sharingVC.availablePermissions = [.allowReadWrite, .allowPrivate]
        sharingVC.modalPresentationStyle = .formSheet
        uiViewController.present(sharingVC, animated: true) {
            self.share = nil
            context.coordinator.isPresenting = false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSharingChanged: onSharingChanged)
    }

    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        var isPresenting = false
        private let onSharingChanged: () -> Void

        init(onSharingChanged: @escaping () -> Void) {
            self.onSharingChanged = onSharingChanged
        }

        func itemTitle(for csc: UICloudSharingController) -> String? {
            "Mise Recipes"
        }

        func cloudSharingController(_ csc: UICloudSharingController,
                                    failedToSaveShareWithError error: Error) {
            print("[CK] Share save failed: \(error)")
        }

        func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) {
            onSharingChanged()
        }

        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) {
            onSharingChanged()
        }
    }
}
