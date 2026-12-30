import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A picture or a document on its way into a note.
nonisolated struct NewPicture: Sendable, Equatable {
    let name: String
    let data: Data
}

enum PictureSource: CaseIterable, Identifiable {
    case photos, camera, files
    var id: Self { self }

    /// The simulator and a phone with restrictions have no camera.
    static var available: [Self] { allCases.filter { $0 != .camera || UIImagePickerController.isSourceTypeAvailable(.camera) } }

    var title: String {
        switch self {
        case .photos: tr("Choose Photos")
        case .camera: tr("Take a Photo")
        case .files: tr("Choose Files")
        }
    }

    var symbol: String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .camera: "camera"
        case .files: "folder"
        }
    }
}

extension View {
    /// Opens the photos, the camera or the files, and hands over what was chosen.
    func picturePicker(_ source: Binding<PictureSource?>, onProblem: @escaping (String) -> Void, onPick: @escaping ([NewPicture]) -> Void) -> some View {
        modifier(PicturePicker(source: source, onProblem: onProblem, onPick: onPick))
    }
}

private struct PicturePicker: ViewModifier {
    @Binding var source: PictureSource?
    let onProblem: (String) -> Void
    let onPick: ([NewPicture]) -> Void
    @State private var photos: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            // Photos of an iPhone are HEIC, which not every app that opens the notes can show.
            .photosPicker(isPresented: shows(.photos), selection: $photos, matching: .images, preferredItemEncoding: .compatible)
            .onChange(of: photos) {
                guard !photos.isEmpty else { return }
                let chosen = photos
                photos = []
                Task { await load(chosen) }
            }
            .fileImporter(isPresented: shows(.files), allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let files): Task { await read(files) }
                case .failure(let error): onProblem(error.localizedDescription)
                }
            }
            .fullScreenCover(isPresented: shows(.camera)) {
                Camera { image in
                    source = nil
                    guard let image else { return }
                    Task {
                        // Turning a photo into a file takes longer than a frame.
                        guard let data = await Task.detached(operation: { image.jpegData(compressionQuality: 0.9) }).value else { return onProblem(tr("The photo could not be read.")) }
                        onPick([NewPicture(name: NotesModel.pictureName("jpg"), data: data)])
                    }
                }
                .ignoresSafeArea()
            }
    }

    private func shows(_ one: PictureSource) -> Binding<Bool> {
        Binding(get: { source == one }, set: { if !$0, source == one { source = nil } })
    }

    private func load(_ items: [PhotosPickerItem]) async {
        var pictures: [NewPicture] = []
        for item in items {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { continue }
                pictures.append(NewPicture(name: NotesModel.pictureName(item.supportedContentTypes.lazy.compactMap(\.preferredFilenameExtension).first ?? "jpg"), data: data))
            } catch { onProblem(error.localizedDescription) }
        }
        if pictures.count < items.count { onProblem(tr("A photo could not be read. It may still be in iCloud.")) }
        onPick(pictures)
    }

    private func read(_ files: [URL]) async {
        do {
            onPick(try await Task.detached {
                try files.map { file in
                    let allowed = file.startAccessingSecurityScopedResource()
                    defer { if allowed { file.stopAccessingSecurityScopedResource() } }
                    return NewPicture(name: file.lastPathComponent, data: try Data(contentsOf: file))
                }
            }.value)
        } catch { onProblem(error.localizedDescription) }
    }
}

/// The camera of the system.
private struct Camera: UIViewControllerRepresentable {
    let onEnd: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onEnd: onEnd) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onEnd: (UIImage?) -> Void
        init(onEnd: @escaping (UIImage?) -> Void) { self.onEnd = onEnd }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { onEnd(info[.originalImage] as? UIImage) }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onEnd(nil) }
    }
}
