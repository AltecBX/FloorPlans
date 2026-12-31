import SwiftUI
import SwiftData
import PhotosUI
import UIKit
import FieldPlanCore

/// Photo documentation (spec §20): capture, import, room galleries,
/// captions, annotation, cover photo.
struct PhotosScreen: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord
    var roomFilter: UUID? = nil
    var roomName: String? = nil

    @State private var showCamera = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var selectedPhoto: PhotoRecord? = nil
    @State private var errorMessage: String? = nil

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 6)]

    private var photos: [PhotoRecord] {
        project.photos
            .filter { roomFilter == nil || $0.roomID == roomFilter }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        ScrollView {
            if photos.isEmpty {
                ContentUnavailableView(
                    "No Photos",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("Take jobsite photos or import from your library."))
                    .padding(.top, 60)
            }
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(photos) { photo in
                    Button {
                        selectedPhoto = photo
                    } label: {
                        PhotoThumb(photo: photo, projectID: project.id)
                    }
                }
            }
            .padding(8)
        }
        .navigationTitle(roomName.map { "\($0) Photos" } ?? "Photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        showCamera = true
                    } label: {
                        Image(systemName: "camera.fill")
                    }
                    .accessibilityLabel("Take photo")
                }
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 50, matching: .images) {
                    Image(systemName: "photo.badge.plus")
                }
                .accessibilityLabel("Import photos")
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            RapidCameraScreen(project: project, roomID: roomFilter)
        }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var unreadable = 0
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        store(image)
                    } else {
                        unreadable += 1
                    }
                }
                pickerItems = []
                if unreadable > 0 {
                    // Usually a photo kept in iCloud, with no signal on site.
                    errorMessage = "\(unreadable) photo(s) could not be opened. If they are stored in iCloud, try again with a connection."
                }
            }
        }
        .sheet(item: $selectedPhoto) { photo in
            PhotoDetailView(project: project, photo: photo)
        }
        .alert("Error", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func store(_ image: UIImage) {
        do {
            _ = try ProjectStore.shared.savePhoto(
                image, project: project, context: context, roomID: roomFilter)
        } catch {
            errorMessage = "Photo save failed: \(error.localizedDescription)"
            AppLog.store.error("Photo save failed: \(error.localizedDescription)")
        }
    }
}

private struct PhotoThumb: View {
    let photo: PhotoRecord
    let projectID: UUID

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image = ProjectStore.shared.loadImage(photo, projectID: projectID, thumbnail: true) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(.tertiarySystemFill)
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
            if !photo.caption.isEmpty {
                Text(photo.caption)
                    .font(.caption2)
                    .lineLimit(1)
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.black.opacity(0.45))
                    .foregroundStyle(.white)
            }
        }
        .frame(minHeight: 110)
        .aspectRatio(1, contentMode: .fill)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Full photo view: caption, room assignment, annotate, cover, share, delete.
struct PhotoDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let project: ProjectRecord
    @Bindable var photo: PhotoRecord

    @State private var showAnnotator = false
    @State private var rooms: [(UUID, String)] = []
    @State private var confirmDelete = false
    /// Set once delete is confirmed. The record is only removed after this
    /// screen has closed: a view still showing a deleted record crashes.
    @State private var deleting = false
    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if let image = ProjectStore.shared.loadImage(photo, projectID: project.id) {
                        AnnotatedPhotoView(image: image, annotationData: photo.annotationData)
                            .frame(maxHeight: 420)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal)
                    }

                    Form {
                        Section("Caption") {
                            TextField("Caption", text: $photo.caption, axis: .vertical)
                                .lineLimit(1...3)
                                .onChange(of: photo.caption) { save() }
                        }
                        Section("Attached To") {
                            Picker("Room", selection: Binding(
                                get: { photo.roomID },
                                set: { photo.roomID = $0; save() })) {
                                Text("None").tag(UUID?.none)
                                ForEach(rooms, id: \.0) { room in
                                    Text(room.1).tag(UUID?.some(room.0))
                                }
                            }
                        }
                        Section {
                            Button {
                                showAnnotator = true
                            } label: {
                                Label("Annotate (arrows, circles, text)", systemImage: "pencil.tip.crop.circle")
                            }
                            Button {
                                project.coverPhotoID = photo.id
                                save()
                            } label: {
                                Label(project.coverPhotoID == photo.id ? "Cover Photo ✓" : "Use as Cover Photo",
                                      systemImage: "star")
                            }
                            if let url = shareURL {
                                ShareLink(item: url) {
                                    Label("Share Photo", systemImage: "square.and.arrow.up")
                                }
                            }
                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("Delete Photo", systemImage: "trash")
                            }
                        }
                    }
                    .frame(minHeight: 420)
                }
            }
            .navigationTitle(photo.createdAt.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fullScreenCover(isPresented: $showAnnotator) {
                if let image = ProjectStore.shared.loadImage(photo, projectID: project.id) {
                    PhotoAnnotationEditor(image: image, existing: photo.annotationData) { data in
                        photo.annotationData = data
                        save()
                    }
                }
            }
            .onAppear(perform: loadRooms)
            .onDisappear { if deleting { delete() } }
            .confirmationDialog("Delete this photo?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Photo", role: .destructive) {
                    deleting = true
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This cannot be undone.")
            }
            .alert("Not Saved", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func save() {
        do {
            try ProjectStore.shared.save(project, context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Record first, then files: if the save fails the photo is still whole.
    private func delete() {
        let store = ProjectStore.shared
        let files = [store.photoURL(photo, projectID: project.id), store.thumbnailURL(photo, projectID: project.id)]
        if project.coverPhotoID == photo.id { project.coverPhotoID = nil }
        context.delete(photo)
        do {
            try store.save(project, context)
        } catch {
            context.rollback()
            AppLog.store.error("Photo not deleted: \(error.localizedDescription, privacy: .public)")
            return
        }
        for case let file? in files { try? FileManager.default.removeItem(at: file) }
    }

    private var shareURL: URL? {
        let url = ProjectStore.shared.photoURL(photo, projectID: project.id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func loadRooms() {
        guard let snapshot = try? ProjectStore.shared.activeSnapshot(for: project, context: context) else { return }
        rooms = snapshot.levels.flatMap { level in
            level.rooms.map { ($0.id, "\(level.name) — \($0.name)") }
        }
    }
}
