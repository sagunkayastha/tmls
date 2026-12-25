import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A picture or file the user picked, before it goes to the host
struct Picked {
    let name: String
    /// Reads it; nil when it cannot be read
    let load: @Sendable () async -> Data?
}

/// The "+": photos, the camera, files
struct AttachMenu: View {
    let take: ([Picked]) -> Void
    @State private var showsPhotos = false
    @State private var showsCamera = false
    @State private var showsFiles = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        Menu("Add", systemImage: "plus") {
            Group {
                Button("Photos", systemImage: "photo.on.rectangle") { showsPhotos = true }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Camera", systemImage: "camera") { showsCamera = true }
                }
                Button("Files", systemImage: "folder") { showsFiles = true }
            }
            .labelStyle(.titleAndIcon)
        }
        .accessibilityIdentifier("attach")
        // JPEG instead of the camera's HEIC, which Claude does not read
        .photosPicker(isPresented: $showsPhotos, selection: $photos, maxSelectionCount: 10, matching: .images,
                      preferredItemEncoding: .compatible)
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            take(photos.enumerated().map { number, photo in
                let type = photo.supportedContentTypes.first { [.png, .gif, .webP].contains($0) } ?? .jpeg
                let name = "photo\(photos.count > 1 ? "-\(number + 1)" : "").\(type.preferredFilenameExtension ?? "jpg")"
                return Picked(name: name) {
                    guard let data = try? await photo.loadTransferable(type: Data.self) else { return nil }
                    // HEIC all the same: "ftyp" stands after the first four bytes
                    guard data.dropFirst(4).starts(with: Data("ftyp".utf8)) else { return data }
                    return UIImage(data: data)?.jpegData(compressionQuality: 0.85)
                }
            })
            photos = []
        }
        .fullScreenCover(isPresented: $showsCamera) {
            Camera { image in
                showsCamera = false
                guard let image else { return }
                take([Picked(name: "camera.jpg") { image.jpegData(compressionQuality: 0.85) }])
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case let .success(files) = result, !files.isEmpty else { return }
            take(files.map { file in
                Picked(name: file.lastPathComponent) {
                    let allowed = file.startAccessingSecurityScopedResource()
                    defer { if allowed { file.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: file, options: .mappedIfSafe)
                }
            })
        }
    }
}

/// The system's camera
private struct Camera: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void

    final class Taker: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(done: @escaping (UIImage?) -> Void) { self.done = done }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }

    func makeCoordinator() -> Taker { Taker(done: done) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
}

/// What goes along with the next message
struct AttachmentList: View {
    @Environment(\.theme) private var theme
    let session: SessionModel

    var body: some View {
        if !session.attachments.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(session.attachments) { file in
                        HStack(spacing: 8) {
                            switch file.state {
                            case .sending: ProgressView().controlSize(.small)
                            case .there: Image(systemName: FileKind(name: file.name).symbol)
                            case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(file.name).lineLimit(1).truncationMode(.middle)
                                if case let .failed(why) = file.state {
                                    Text(why).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            .frame(maxWidth: 260, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                            if case .failed = file.state {
                                Button("Try again", systemImage: "arrow.clockwise") { session.upload(file.id) }.labelStyle(.iconOnly)
                            }
                            Button("Remove \(file.name)", systemImage: "xmark") { session.detach(file.id) }.labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(theme.card.colour, in: .rect(cornerRadius: 16))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("attachment \(file.name)")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }
}
