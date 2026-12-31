import SwiftUI
import SwiftData
import UIKit
import FieldPlanCore

// MARK: - Taking several photos in a row
//
// The system camera closes after every shot and asks "Use Photo?" each time.
// Documenting a kitchen that way is forty taps. This keeps the camera open:
// one tap per photo, each saved at once and filed under the room chosen at
// the top, until Done.

struct RapidCameraScreen: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let project: ProjectRecord
    /// Told how many photos were taken when the camera closes.
    var onDone: ((Int) -> Void)? = nil

    @StateObject private var camera = RapidCamera()
    @State private var roomID: UUID?
    @State private var allowed: Bool? = nil
    @State private var rooms: [RoomChoice] = []
    @State private var count = 0
    @State private var lastPhoto: UIImage? = nil
    @State private var errorMessage: String? = nil

    private struct RoomChoice: Identifiable {
        var id: UUID
        var levelID: UUID
        var name: String
    }

    init(project: ProjectRecord, roomID: UUID? = nil, onDone: ((Int) -> Void)? = nil) {
        self.project = project
        self.onDone = onDone
        _roomID = State(initialValue: roomID)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if allowed == true {
                RapidCameraPreview(camera: camera).ignoresSafeArea()
                VStack {
                    roomMenu
                    Spacer()
                    controls
                }
                .padding()
            } else if allowed == false {
                CameraDeniedView(onClose: { dismiss() })
                    .background(RoundedRectangle(cornerRadius: AppTheme.corner)
                        .fill(Color(.systemBackground)))
                    .padding()
            }
        }
        .task {
            camera.onPhoto = store
            loadRooms()
            allowed = await CameraAccess.request()
        }
        .onDisappear { onDone?(count) }
        .alert("Photo Not Saved", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var roomMenu: some View {
        Menu {
            Picker("Room", selection: $roomID) {
                Text("No room").tag(UUID?.none)
                ForEach(rooms) { room in
                    Text(room.name).tag(UUID?.some(room.id))
                }
            }
        } label: {
            Label(rooms.first { $0.id == roomID }?.name ?? "No room", systemImage: "square.split.bottomrightquarter")
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(.ultraThinMaterial))
        }
        .accessibilityLabel("Room for these photos")
    }

    private var controls: some View {
        HStack {
            ZStack {
                if let lastPhoto {
                    Image(uiImage: lastPhoto)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(alignment: .topTrailing) {
                            Text("\(count)")
                                .font(.caption.weight(.bold))
                                .padding(6)
                                .background(Circle().fill(Color.accentColor))
                                .foregroundStyle(.white)
                                .offset(x: 10, y: -10)
                        }
                        .accessibilityLabel("\(count) photos taken")
                }
            }
            .frame(width: 80)
            Spacer()
            Button {
                camera.takePhoto()
            } label: {
                Circle()
                    .fill(.white)
                    .frame(width: 76, height: 76)
                    .overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 3).padding(6))
                    .opacity(camera.isBusy ? 0.5 : 1)
            }
            .disabled(camera.isBusy)
            .accessibilityLabel("Take photo")
            Spacer()
            Button("Done") { dismiss() }
                .font(.headline)
                .frame(width: 80, height: 56)
                .background(Capsule().fill(.ultraThinMaterial))
        }
        .padding(.bottom, 8)
    }

    private func loadRooms() {
        // Without the list, photos are still taken; they are just not filed.
        guard let snapshot = try? ProjectStore.shared.activeSnapshot(for: project, context: context) else { return }
        let severalLevels = snapshot.levels.count > 1
        rooms = snapshot.levels.flatMap { level in
            level.rooms.map {
                RoomChoice(id: $0.id, levelID: level.id,
                           name: severalLevels ? "\($0.name) (\(level.name))" : $0.name)
            }
        }
    }

    private func store(_ image: UIImage) {
        do {
            _ = try ProjectStore.shared.savePhoto(
                image, project: project, context: context, roomID: roomID,
                levelID: rooms.first { $0.id == roomID }?.levelID)
            count += 1
            lastPhoto = ProjectStore.thumbnail(of: image, maxDimension: 160)
        } catch {
            errorMessage = error.localizedDescription
            AppLog.store.error("Photo save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The system camera with its own buttons hidden, so ours decide when it
/// closes.
@MainActor
final class RapidCamera: NSObject, ObservableObject {
    @Published private(set) var isBusy = false
    var onPhoto: ((UIImage) -> Void)?
    private weak var picker: UIImagePickerController?
    private var shot = 0

    func makePicker() -> UIImagePickerController {
        let picker = UIImagePickerController()
        // Checked rather than assumed: asking for a camera on a device that
        // has none is a crash, not an error.
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            picker.sourceType = .camera
            picker.showsCameraControls = false
            // Moves the picture down from behind the room menu.
            picker.cameraViewTransform = CGAffineTransform(translationX: 0, y: 70)
        }
        picker.delegate = self
        self.picker = picker
        return picker
    }

    func takePhoto() {
        guard let picker, picker.sourceType == .camera, !isBusy else { return }
        isBusy = true
        shot += 1
        let current = shot
        picker.takePicture()
        // A tap before the camera has warmed up is ignored by the system
        // without a word. Do not leave the button dead because of it.
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self.shot == current { self.isBusy = false }
        }
    }
}

extension RapidCamera: UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        if let image = info[.originalImage] as? UIImage { onPhoto?(image) }
        isBusy = false
    }
}

private struct RapidCameraPreview: UIViewControllerRepresentable {
    let camera: RapidCamera

    func makeUIViewController(context: Context) -> UIImagePickerController { camera.makePicker() }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
}
