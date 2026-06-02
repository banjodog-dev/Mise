import SwiftUI

/// Confirmation shown when the user taps a shared `.miserecipe` file. Adds the
/// recipe(s) into whichever library is currently selected, reusing the same
/// `LibraryTransfer` import path as the Settings library-import.
struct RecipeImportSheet: View {
    let archive: LibraryArchive

    @EnvironmentObject var cloudKit: CloudKitService
    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @EnvironmentObject var categoryVM: CategoryViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var isImporting = false
    @State private var errorText: String?

    private var recipes: [Recipe] { archive.recipes.map(\.recipe) }

    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(MiseTheme.accent)

            VStack(spacing: 8) {
                Text(headline)
                    .font(.system(size: 22, weight: .bold, design: .serif))
                    .foregroundStyle(MiseTheme.textPrimary)
                    .multilineTextAlignment(.center)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(MiseTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 12)

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            Spacer()

            Button {
                Task { await runImport() }
            } label: {
                Group {
                    if isImporting {
                        HStack(spacing: 8) { ProgressView().tint(.white); Text("Adding…") }
                    } else {
                        Text("Add to Library")
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(MiseTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isImporting)

            Button("Cancel") { dismiss() }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MiseTheme.textSecondary)
                .disabled(isImporting)
        }
        .padding(24)
        .presentationDetents([.medium])
        .miseStyle()
    }

    private var headline: String {
        recipes.count == 1 ? "Add this recipe?" : "Add \(recipes.count) recipes?"
    }

    private var subtitle: String {
        if let only = recipes.first, recipes.count == 1 {
            return only.title
        }
        let names = recipes.prefix(3).map(\.title).joined(separator: ", ")
        return recipes.count > 3 ? "\(names), and \(recipes.count - 3) more" : names
    }

    private func runImport() async {
        isImporting = true
        errorText = nil
        let result = await LibraryTransfer.importArchive(archive, into: cloudKit) { _, _ in }
        await libraryVM.load()
        await categoryVM.load()
        isImporting = false
        if result.recipesImported > 0 {
            dismiss()
        } else {
            errorText = "Couldn't add the recipe. Please try again."
        }
    }
}
