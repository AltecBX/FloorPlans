import SwiftUI
import SwiftData
import FieldPlanCore

/// Quick field notes (spec §21). Fast entry with common contractor phrases;
/// dictation comes free with the keyboard microphone.
struct NotesScreen: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord
    var roomFilter: UUID? = nil
    var roomName: String? = nil

    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var deleteTarget: NoteRecord? = nil
    @State private var errorMessage: String? = nil

    static let quickPhrases = [
        "Replace flooring", "Skim coat walls", "Remove soffit",
        "New recessed lighting", "Convert tub to shower", "Relocate refrigerator",
        "Remove closet", "Patch ceiling", "New subpanel", "Level floor",
    ]

    private var notes: [NoteRecord] {
        project.noteRecords
            .filter { roomFilter == nil || $0.roomID == roomFilter }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                if notes.isEmpty {
                    ContentUnavailableView("No Notes", systemImage: "note.text",
                                           description: Text("Type below or use the mic key to dictate."))
                }
                ForEach(notes) { note in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(note.text)
                        Text(note.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        Button {
                            deleteTarget = note
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .tint(.red)
                    }
                }
            }

            VStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Self.quickPhrases, id: \.self) { phrase in
                            Button(phrase) {
                                add(text: phrase)
                            }
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color(.tertiarySystemFill)))
                        }
                    }
                    .padding(.horizontal)
                }
                HStack {
                    TextField("Add note (mic key dictates)…", text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                    Button {
                        // Kept in the box if it could not be saved.
                        if add(text: draft) { draft = "" }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title)
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Add note")
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            .background(.bar)
        }
        .navigationTitle(roomName.map { "\($0) Notes" } ?? "Notes")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Delete this note?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible, presenting: deleteTarget
        ) { note in
            Button("Delete Note", role: .destructive) { delete(note) }
            Button("Cancel", role: .cancel) {}
        } message: { note in
            Text(note.text)
        }
        .alert("Not Saved", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func delete(_ note: NoteRecord) {
        context.delete(note)
        do {
            try ProjectStore.shared.save(project, context)
        } catch {
            errorMessage = "The note was not deleted. \(error.localizedDescription)"
        }
    }

    @discardableResult
    private func add(text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let note = NoteRecord(text: trimmed, roomID: roomFilter)
        note.project = project
        context.insert(note)
        project.updatedAt = Date()
        do {
            try ProjectStore.shared.save(project, context)
            return true
        } catch {
            context.delete(note)
            errorMessage = "The note was not saved. \(error.localizedDescription)"
            AppLog.store.error("Note save failed: \(error.localizedDescription)")
            return false
        }
    }
}
