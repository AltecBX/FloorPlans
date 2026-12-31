import SwiftUI
import SwiftData
import RoomPlan
import UIKit
import FieldPlanCore

// MARK: - Scan flow screen

/// The whole scan (spec §8): tap Start, walk a room, tap Finish Room, then
/// Next Room, Done or Redo. Every room is saved as it is finished and named
/// from what is in it. Done puts them all on the Existing Conditions plan.
struct ScanFlowView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    let project: ProjectRecord
    /// Goes straight to putting an unfinished walk's rooms on the plan, for a
    /// "Finish" button outside this screen.
    var finishUnfinished = false

    @StateObject private var coordinator = ScanCoordinator()
    /// Existing Conditions: what is really there is the only plan a scan can
    /// add to, whichever version happens to be open.
    @State private var baseline: PlanSnapshot? = nil
    @State private var selectedLevelID: UUID? = nil
    @State private var errorMessage: String? = nil
    /// Told once, after the rooms are saved and before moving on.
    @State private var notice: String? = nil
    @State private var review: ScanSaver.Review? = nil
    @State private var showReview = false
    @State private var finished = false
    @State private var recovery: UnfinishedScan? = nil
    @State private var confirmCancel = false
    @State private var showRename = false
    @State private var renameText = ""

    var body: some View {
        Group {
            if ScanCapability.isRoomPlanSupported {
                scanBody
            } else {
                ManualModeIntroView(project: project)
            }
        }
        .navigationTitle("Scan")
        .navigationBarTitleDisplayMode(.inline)
        // A stray swipe or tab tap must not end a scan half way round a room.
        .navigationBarBackButtonHidden(coordinator.isBusy)
        .toolbar(.hidden, for: .tabBar)
        .onAppear(perform: load)
        .onDisappear(perform: leave)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { coordinator.wentToBackground() }
        }
        .modifier(ScanFlowMessages(
            coordinator: coordinator, errorMessage: $errorMessage, notice: $notice,
            onNoticeRead: moveOn))
        .sheet(item: $recovery) { unfinished in
            UnfinishedScanSheet(
                project: project,
                unfinished: unfinished,
                onContinue: {
                    recovery = nil
                    coordinator.adopt(unfinished)
                    coordinator.startRoom()
                },
                onFinish: {
                    recovery = nil
                    coordinator.adopt(unfinished)
                    Task {
                        // Let this sheet close first; what comes next is
                        // another sheet or alert, and two cannot overlap.
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        await finish()
                    }
                },
                onDiscard: {
                    recovery = nil
                    do {
                        try ScanCheckpointStore.shared.discardUnfinished(for: project.id)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                })
        }
        .sheet(isPresented: $showReview) {
            if let review {
                ScanReviewSheet(
                    level: review.level,
                    findings: review.findings,
                    onScanMore: { showReview = false },
                    onDone: {
                        showReview = false
                        finished = true
                    })
            }
        }
        .navigationDestination(isPresented: $finished) {
            FloorPlanScreen(project: project)
        }
    }

    @ViewBuilder
    private var scanBody: some View {
        switch coordinator.phase {
        case .ready:
            readyView
        case .scanning, .processing, .review:
            captureView
        case .saving:
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text("Building your floor plan…").font(.headline)
            }
        case .interrupted:
            interruptedView
        case .relocalizing:
            relocalizingView
        case .lost:
            lostView
        case .cameraDenied:
            CameraDeniedView(onClose: { coordinator.phase = .ready })
        case .failed(let message):
            ScanMessageView(symbol: "exclamationmark.triangle.fill", title: "Room Not Scanned", message: message) {
                Button("Scan This Room Again") { coordinator.startRoom() }
                    .buttonStyle(BigButtonStyle())
                finishButton
                Button("Not Now") { coordinator.phase = .ready }
            }
        }
    }

    // MARK: Interruption and resume (build 15, priorities 1 and 3)

    /// A phone call does not end a property visit. Every finished room is on
    /// disk, and what was captured of this one is kept too.
    private var interruptedView: some View {
        ScanMessageView(
            symbol: "pause.circle.fill", title: "Scan Paused",
            message: "\(coordinator.cutShort ?? "The scan stopped.") \(savedText)"
        ) {
            roomList
            Button {
                coordinator.startRoom()
            } label: {
                Label("Keep Scanning", systemImage: "play.fill")
            }
            .buttonStyle(BigButtonStyle())
            finishButton
        }
    }

    private var savedText: String {
        switch coordinator.rooms.count {
        case 0: return "No rooms were finished yet."
        case 1: return "1 room is saved."
        default: return "\(coordinator.rooms.count) rooms are saved."
        }
    }

    private var relocalizingView: some View {
        ScanMessageView(
            symbol: "location.viewfinder", title: "Finding Your Place",
            message: "Point the phone at a room you already scanned and move it slowly. Scanning starts by itself once the phone knows where it is."
        ) {
            ProgressView().controlSize(.large)
            Button("Stop Looking") { coordinator.stopLookingForPlace() }
                .buttonStyle(BigButtonStyle(prominent: false))
        }
    }

    private var lostView: some View {
        ScanMessageView(
            symbol: "location.slash", title: "Place Not Recognized",
            message: "Rooms already saved are safe. You can keep scanning, but the new rooms will be placed beside the earlier ones instead of joined to them."
        ) {
            finishButton
            Button("Keep Scanning Anyway") { coordinator.continueInNewFrame() }
                .buttonStyle(BigButtonStyle(prominent: false))
            Button("Back") { coordinator.phase = .ready }
        }
    }

    @ViewBuilder
    private var finishButton: some View {
        if !coordinator.rooms.isEmpty {
            Button {
                Task { await finish() }
            } label: {
                Label("Finish With \(coordinator.rooms.count) Saved Room(s)", systemImage: "checkmark.seal.fill")
            }
            .buttonStyle(BigButtonStyle(prominent: false))
        }
    }

    // MARK: Ready

    private var readyView: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let baseline, baseline.isLocked {
                    lockedCard
                } else {
                    startCard
                }
            }
            .padding(.vertical)
        }
    }

    /// Asked before the walk, not after it: an hour's scan must never end at
    /// a plan that refuses it.
    private var lockedCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.indigo)
            Text("The Existing Conditions Plan Is Locked").font(.headline)
            Text("A scan adds rooms to this plan. Unlock it to go on. You can lock it again in Plan Versions.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Unlock and Scan") { unlock() }
                .buttonStyle(BigButtonStyle())
        }
        .padding()
    }

    @ViewBuilder
    private var startCard: some View {
        // Asked only when there is a choice, and only for the first room:
        // after that, floors are told apart by their height.
        if let baseline, baseline.levels.count > 1, coordinator.rooms.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Which floor are you on?").font(.headline)
                Picker("Level", selection: Binding(
                    get: { selectedLevelID ?? baseline.levels.first?.id },
                    set: { selectedLevelID = $0 })) {
                    ForEach(baseline.levels.sorted(by: { $0.storyIndex < $1.storyIndex })) { level in
                        Text(level.name).tag(Optional(level.id))
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal)
        }

        roomList.padding(.horizontal)

        Button {
            coordinator.configure(projectID: project.id, levelID: selectedLevelID)
            coordinator.startRoom()
        } label: {
            Label(coordinator.rooms.isEmpty ? "Start Scanning" : "Scan Next Room", systemImage: "camera.viewfinder")
        }
        .buttonStyle(BigButtonStyle())
        .padding(.horizontal)

        finishButton.padding(.horizontal)

        VStack(alignment: .leading, spacing: 6) {
            Text("How to scan").font(.headline)
            Text("Start on the lowest floor. Hold the phone at chest height and walk along the walls, 5–10 ft away, with the floor line in view. Pan up slowly for cabinets and windows. Scan closets from the doorway. Rooms name themselves; you can change the names later.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(RoundedRectangle(cornerRadius: AppTheme.corner)
            .fill(Color(.secondarySystemGroupedBackground)))
        .padding(.horizontal)

        // Leaving for another screen stops the camera, so this is offered
        // only while there is no walk in progress to lose.
        if coordinator.rooms.isEmpty {
            NavigationLink {
                ManualRoomView(project: project)
            } label: {
                Label("Type In a Room Instead", systemImage: "square.and.pencil")
                    .font(.subheadline)
            }
            .padding(.top, 8)
        }
    }

    @ViewBuilder
    private var roomList: some View {
        if !coordinator.rooms.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(coordinator.rooms.enumerated()), id: \.element.id) { index, room in
                    HStack {
                        Label(room.name.isEmpty ? "Room \(index + 1)" : room.name,
                              systemImage: room.unsaved == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(room.unsaved == nil ? .green : .orange)
                        Spacer()
                        Text(room.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(RoundedRectangle(cornerRadius: AppTheme.corner)
                .fill(Color(.secondarySystemGroupedBackground)))
        }
    }

    // MARK: Capture

    private var captureView: some View {
        ZStack {
            RoomCaptureHostView(coordinator: coordinator)
                .ignoresSafeArea()

            VStack {
                if coordinator.isHot {
                    ScanBanner(text: "The phone is getting hot. Finish this room, then let it cool in the shade.", urgent: true)
                }
                liveOverlay
                switch coordinator.phase {
                case .scanning: scanningControls
                case .processing:
                    ProgressView("Saving room…")
                        .padding()
                        .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
                        .padding()
                case .review: reviewControls
                default: EmptyView()
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: coordinator.instructionText)
        .confirmationDialog("Stop and throw away this room?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Throw Away This Room", role: .destructive) { coordinator.cancelRoom() }
            Button("Keep Scanning", role: .cancel) {}
        } message: {
            Text("Rooms you already finished are kept.")
        }
        .alert("Name This Room", isPresented: $showRename) {
            TextField("e.g. Primary Bedroom", text: $renameText)
            Button("Save") { coordinator.renameLastRoom(renameText) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave it empty and the room names itself.")
        }
    }

    @ViewBuilder
    private var liveOverlay: some View {
        if let recorder = coordinator.recorder, coordinator.phase == .scanning {
            if SettingsStore.shared.fieldValidationMode {
                FieldDiagnosticsPanel(
                    recorder: recorder,
                    spatial: coordinator.spatial,
                    acceptedRooms: coordinator.rooms.count,
                    checkpointedRooms: coordinator.rooms.filter { $0.unsaved == nil }.count)
                    .padding(.horizontal, 10)
            }
            StorageBanner(recorder: recorder)
            ScanLiveOverlay(
                recorder: recorder,
                roomName: coordinator.currentRoomLabel,
                wallCount: coordinator.liveWallCount,
                onPhoto: { coordinator.takePhoto() })
        } else {
            if let instruction = coordinator.instructionText, coordinator.phase == .scanning {
                ScanBanner(text: instruction, urgent: false)
                    .transition(.opacity)
            }
            Spacer()
        }
    }

    private var scanningControls: some View {
        HStack(spacing: 12) {
            Button {
                confirmCancel = true
            } label: {
                Label("Cancel", systemImage: "xmark")
            }
            .buttonStyle(BigButtonStyle(prominent: false))
            Button {
                coordinator.finishRoom()
            } label: {
                Label("Finish Room", systemImage: "checkmark")
            }
            .buttonStyle(BigButtonStyle())
        }
        .padding()
    }

    private var reviewControls: some View {
        VStack(spacing: 10) {
            if let room = coordinator.rooms.last {
                VStack(spacing: 4) {
                    Button {
                        renameText = room.name
                        showRename = true
                    } label: {
                        Label(room.name.isEmpty ? "Room \(coordinator.rooms.count) saved" : "\(room.name) saved",
                              systemImage: "pencil")
                            .font(.headline)
                    }
                    Text(room.summary).font(.subheadline)
                    if let cutShort = coordinator.cutShort {
                        Text(cutShort).font(.footnote).foregroundStyle(.orange)
                    } else if room.lowConfidenceWalls > 0 {
                        Text("\(room.lowConfidenceWalls) wall(s) were hard to see. Tap Redo if something looks wrong.")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
            }
            Button {
                coordinator.startRoom()
            } label: {
                Label("Next Room", systemImage: "arrow.right")
            }
            .buttonStyle(BigButtonStyle())
            HStack(spacing: 12) {
                Button {
                    coordinator.redoLastRoom()
                } label: {
                    Label("Redo", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(BigButtonStyle(prominent: false))
                Button {
                    Task { await finish() }
                } label: {
                    Label("Done", systemImage: "checkmark.seal.fill")
                }
                .buttonStyle(BigButtonStyle(prominent: false))
            }
        }
        .padding()
    }

    // MARK: Data

    private func load() {
        do {
            let plan = try ProjectStore.shared.existingConditions(for: project, context: context)
            baseline = plan
            if selectedLevelID == nil || !plan.levels.contains(where: { $0.id == selectedLevelID }) {
                selectedLevelID = plan.levels.min { abs($0.storyIndex) < abs($1.storyIndex) }?.id
            }
            // Photos from a scan that was closed or cut off before Done.
            try ProjectStore.shared.recoverSessionPhotos(project: project, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
        coordinator.configure(projectID: project.id, levelID: selectedLevelID)

        // Rooms saved by a walk that never reached Done. Offered on arrival,
        // and never resolved without an explicit choice.
        guard coordinator.rooms.isEmpty, recovery == nil, !finished,
              let unfinished = ScanCheckpointStore.shared.unfinished(for: project.id) else { return }
        if finishUnfinished {
            coordinator.adopt(unfinished)
            Task { await finish() }
        } else {
            recovery = unfinished
        }
    }

    private func leave() {
        Task {
            guard let log = await coordinator.endFlow(), !log.photos.isEmpty else { return }
            do {
                try ProjectStore.shared.importSessionPhotos(log, project: project, context: context)
            } catch {
                // They stay in the scan's folder and are tried again the next
                // time this screen opens.
                AppLog.store.error("Scan photos not imported: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func unlock() {
        do {
            guard let record = project.snapshots.first(where: { $0.kind == .existingConditions }) else { return }
            try ProjectStore.shared.setLocked(false, record, project: project, context: context)
            baseline = try ProjectStore.shared.existingConditions(for: project, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Puts every saved room on the plan.
    private func finish() async {
        guard coordinator.phase != .saving else { return }
        coordinator.phase = .saving
        let session = await coordinator.finishRecorder()
        do {
            let outcome = try await ScanSaver.save(
                project: project, rooms: coordinator.rooms, liveSession: session, context: context)
            coordinator.clearRooms()
            baseline = outcome.snapshot
            review = outcome.review
            coordinator.phase = .ready
            if outcome.notices.isEmpty {
                moveOn()
            } else {
                notice = outcome.notices.joined(separator: "\n\n")
            }
        } catch {
            // The rooms are still on disk and on the list, so Finish can
            // simply be tapped again.
            coordinator.phase = .ready
            baseline = (try? ProjectStore.shared.existingConditions(for: project, context: context)) ?? baseline
            errorMessage = "The rooms were not added to the plan. \(error.localizedDescription)\n\nThey are still saved. Try Finish again."
            AppLog.scan.error("Scan save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func moveOn() {
        if review != nil {
            showReview = true
        } else {
            finished = true
        }
    }
}

/// The scan screen's alerts. Attached to the whole screen, not to one phase:
/// a message raised while the phase is changing must still be seen.
private struct ScanFlowMessages: ViewModifier {
    @ObservedObject var coordinator: ScanCoordinator
    @Binding var errorMessage: String?
    @Binding var notice: String?
    let onNoticeRead: () -> Void

    func body(content: Content) -> some View {
        content
            .background(
                Color.clear.alert("Room Not Saved", isPresented: Binding(
                    get: { coordinator.saveFailure != nil },
                    set: { if !$0 { coordinator.saveFailure = nil } })) {
                    Button("OK") { coordinator.saveFailure = nil }
                } message: {
                    Text(coordinator.saveFailure ?? "")
                })
            .background(
                Color.clear.alert("Scan", isPresented: Binding(
                    get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                    Button("OK") { errorMessage = nil }
                } message: {
                    Text(errorMessage ?? "")
                })
            .background(
                Color.clear.alert("Rooms Saved", isPresented: Binding(
                    get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                    Button("OK") {
                        notice = nil
                        onNoticeRead()
                    }
                } message: {
                    Text(notice ?? "")
                })
    }
}

/// A symbol, a sentence and what can be done about it.
private struct ScanMessageView<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 54))
                    .foregroundStyle(.orange)
                Text(title).font(.title2.weight(.semibold))
                Text(message)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                actions()
            }
            .padding(24)
        }
    }
}

private struct ScanBanner: View {
    let text: String
    let urgent: Bool

    var body: some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(urgent
                                       ? AnyShapeStyle(Color.red.opacity(0.85))
                                       : AnyShapeStyle(.ultraThinMaterial)))
            .foregroundStyle(urgent ? Color.white : Color.primary)
            .padding(.horizontal, 10)
    }
}

private struct StorageBanner: View {
    @ObservedObject var recorder: ScanRecorder

    var body: some View {
        if let storage = recorder.live.storage, let message = storage.message {
            ScanBanner(text: message, urgent: storage.level == .critical)
        }
    }
}

/// Shown on devices without RoomPlan support (spec §3 Mode B).
struct ManualModeIntroView: View {
    let project: ProjectRecord

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "iphone.slash")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                Text("Automatic Scanning Unavailable")
                    .font(.title3.weight(.semibold))
                Text("This device does not support LiDAR room scanning. You can still capture complete, accurate floor plans by entering tape-measure or laser-meter dimensions.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                NavigationLink {
                    ManualRoomView(project: project)
                } label: {
                    Label("Enter Room Measurements", systemImage: "square.and.pencil")
                }
                .buttonStyle(BigButtonStyle())
                .padding(.horizontal)
            }
            .padding(.vertical, 40)
        }
    }
}

// MARK: - Unfinished scan recovery (build 15, priority 3)

/// Shown when a project has rooms on disk from a walk that never reached
/// Finish Level. Three explicit choices, and no default that throws data
/// away: nothing is discarded unless the owner says so.
struct UnfinishedScanSheet: View {
    let project: ProjectRecord
    let unfinished: UnfinishedScan
    let onContinue: () -> Void
    let onFinish: () -> Void
    let onDiscard: () -> Void

    @State private var confirmDiscard = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 50))
                        .foregroundStyle(.orange)
                    Text("Unfinished Scan")
                        .font(.title2.weight(.semibold))
                    Text("\(unfinished.roomCount) room(s) saved")
                        .font(.headline)
                    if let at = unfinished.lastCapturedAt {
                        Text("Last scanned \(at.formatted(date: .abbreviated, time: .shortened))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(unfinished.checkpoints.sorted(by: { $0.capturedAt < $1.capturedAt }), id: \.id) { checkpoint in
                            HStack {
                                Label(checkpoint.typedName ?? "Room", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                Spacer()
                                if checkpoint.rawDataFileName == nil {
                                    Text("no raw file")
                                        .foregroundStyle(.orange)
                                }
                            }
                            .font(.subheadline)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(RoundedRectangle(cornerRadius: AppTheme.corner)
                        .fill(Color(.secondarySystemGroupedBackground)))

                    Button(action: onContinue) {
                        Label("Keep Scanning", systemImage: "play.fill")
                    }
                    .buttonStyle(BigButtonStyle())

                    Button(action: onFinish) {
                        Label("Finish With Saved Rooms", systemImage: "checkmark.seal.fill")
                    }
                    .buttonStyle(BigButtonStyle(prominent: false))

                    Button(role: .destructive) {
                        confirmDiscard = true
                    } label: {
                        Label("Throw Away These Rooms", systemImage: "trash")
                            .frame(maxWidth: .infinity, minHeight: AppTheme.bigButtonMinHeight)
                    }

                    Text(unfinished.worldMapAvailable
                         ? "If you keep scanning, start by pointing the phone at one of these rooms so the new ones join up with them."
                         : "The phone cannot find its place in this scan again, so rooms scanned now would be placed beside these ones. Finishing with what is saved is usually the better choice.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            }
            .navigationTitle(project.name)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
            .confirmationDialog(
                "Discard \(unfinished.roomCount) saved room(s)? This cannot be undone.",
                isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive, action: onDiscard)
                Button("Keep", role: .cancel) {}
            }
        }
    }
}
