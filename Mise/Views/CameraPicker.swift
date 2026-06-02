import SwiftUI
import UIKit

/// Thin wrapper over `UIImagePickerController` in camera mode — the one photo
/// source `PhotosPicker` can't provide. A captured image is JPEG-encoded and
/// written into `LocalImageStore` (the same Application Support directory the
/// library picker uses), then its file URL is handed back via `onCapture`.
struct CameraPicker: UIViewControllerRepresentable {
    /// Called with the saved file URL on capture, or nil if the user cancels.
    let onCapture: (URL?) -> Void

    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraPicker

        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage
            parent.onCapture(image.flatMap(Self.save))
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCapture(nil)
            parent.dismiss()
        }

        /// Writes the captured image to a stable file in `LocalImageStore`, the
        /// same store `RecipeEditView.loadPhoto` writes library picks to, so the
        /// saved recipe's local copy survives temp-dir purges.
        private static func save(_ image: UIImage) -> URL? {
            guard let data = image.jpegData(compressionQuality: 0.85) else { return nil }
            let dest = LocalImageStore.urlForNewImage(ext: "jpg")
            do {
                try data.write(to: dest)
                return dest
            } catch {
                return nil
            }
        }
    }
}
