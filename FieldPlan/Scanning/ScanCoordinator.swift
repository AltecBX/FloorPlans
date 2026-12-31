import ARKit
import Combine
import RoomPlan
import SwiftUI
import UIKit
import FieldPlanCore

// MARK: - Scan coordinator
//
// Owns the RoomCaptureView and session across a multi-room walk. The
// ARSession is kept alive between rooms (stop(pauseARSession: false)) so all
// rooms in one walk share a coordinate space and fit together (spec §8). A
// ScanRecorder rides on the same ARSession and keeps the sensor stream, the
// live quality advice and the coverage map (spec §4–§6).
//
// Two rules shape everything here. A room is written to disk the moment the
// scanner has it, before anyone is asked anything. And the phone never claims
// two rooms fit together unless it knows they do: whenever its sense of place
// may have slipped, it either proves it is back (relocalization) or starts a
// new frame, which `ScanMerge` then keeps apart from the old one.

@MainActor
final class ScanCoordinator: NSObject, ObservableObject {

    enum Phase: Equatable {
        case ready               // waiting to start a room
        case scanning
        case processing
        case review              // room saved: next, done or redo
        case saving              // putting the rooms on the plan
        case interrupted         // stopped mid-room; the walk can go on
        case relocalizing        // finding the place again before going on
        case lost                // could not find it
        case cameraDenied
        case failed(String)
    }

    /// A room captured on this walk and not yet on the plan.
    struct ScannedRoom: Identifiable {
        var id: UUID
        var name: String
        var summary: String
        var lowConfidenceWalls = 0
        /// Kept only when writing to disk failed, as the last copy there is.
        var unsaved: CapturedRoom? = nil
        var frameID: UUID
        var sessionID: UUID?
        var capturedAt = Date()
    }

    @Published var phase: Phase = .ready { didSet { updateIdleTimer() } }
    @Published var instructionText: String? = nil
    @Published var liveWallCount = 0
    @Published private(set) var rooms: [ScannedRoom] = []
    @Published private(set) var recorder: ScanRecorder? = nil
    @Published private(set) var relocalization: RelocalizationState = .idle
    /// Set when a room could not be written to disk. The flow must not
    /// pretend that room is safe.
    @Published var saveFailure: String? = nil
    /// Why the last room stopped early, when it did.
    @Published private(set) var cutShort: String? = nil
    @Published private(set) var isHot = false

    /// FieldPlan owns the ARSession and hands it to RoomPlan (build 15).
    let spatial = SpatialSession()
    lazy var captureView: RoomCaptureView = {
        let view = spatial.makeCaptureView()
        view.delegate = self
        view.captureSession.delegate = self
        return view
    }()

    private(set) var projectID: UUID?
    /// The level picked for the first room. Later floors are told apart by
    /// their height, so nothing needs picking again on the stairs.
    private(set) var levelID: UUID?

    /// Which walk new rooms belong to. See `ScanMerge`.
    private var frameID = UUID()
    private var frameHasRooms = false
    /// The phone may have lost its place since the last room.
    private var placeUncertain = false
    /// Start a room as soon as the place is found again.
    private var startWhenFound = false
    /// The next start follows a relocalization and has to be double-checked.
    private var justRelocalized = false

    private var captureRunning = false
    /// Between tapping Scan and the camera starting, a second tap is ignored.
    private var starting = false
    /// The capture view is only made once it is needed: making one is what
    /// turns the camera on, and phones without LiDAR cannot make one at all.
    private var hasCaptured = false
    /// A stopped room is still being processed and its result is wanted.
    private var awaitingResult = false
    private var scanningFrameID = UUID()
    private var scanningSessionID: UUID?
    private var processingTimeout: Task<Void, Never>?
    private var lastLiveRoomForward: TimeInterval = 0
    private var subscriptions: Set<AnyCancellable> = []
    nonisolated private let discards = DiscardRequest()

    override init() {
        super.init()
        spatial.$relocalization
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.relocalizationChanged(state) }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkTemperature() }
            .store(in: &subscriptions)
        checkTemperature()
    }

    /// True while leaving the screen would lose something.
    var isBusy: Bool {
        switch phase {
        case .scanning, .processing, .saving: return true
        default: return false
        }
    }

    var currentRoomLabel: String { "Room \(rooms.count + 1)" }

    // MARK: Starting

    func configure(projectID: UUID, levelID: UUID?) {
        self.projectID = projectID
        if rooms.isEmpty, !frameHasRooms { self.levelID = levelID }
        spatial.configure(
            projectID: projectID, levelID: self.levelID, scanSessionID: recorder?.sessionID,
            mapsDirectory: ScanCheckpointStore.shared.worldMapsDir(projectID))
    }

    /// Starts the next room, first making sure the camera is allowed and the
    /// phone still knows where it is.
    func startRoom() {
        switch phase {
        case .scanning, .processing, .saving, .relocalizing: return
        default: break
        }
        guard !starting else { return }
        starting = true
        Task {
            defer { starting = false }
            guard await CameraAccess.request() else {
                phase = .cameraDenied
                return
            }
            if placeUncertain, frameHasRooms {
                findPlaceAgain(thenStart: true)
                return
            }
            if placeUncertain { await beginNewFrame() }
            runCapture()
        }
    }

    private func runCapture() {
        guard let projectID else { return }
        cutShort = nil
        instructionText = nil
        liveWallCount = 0
        awaitingResult = false

        var configuration = RoomCaptureSession.Configuration()
        configuration.isCoachingEnabled = true
        captureView.captureSession.run(configuration: configuration)
        captureRunning = true
        hasCaptured = true

        // One recorder per frame: it observes the session FieldPlan owns, so
        // every room scanned in this walk lands in one log.
        if recorder == nil, SettingsStore.shared.recordSensorData {
            let recorder = ScanRecorder(
                projectID: projectID, levelID: levelID,
                directory: ProjectStore.shared.sessionsDir(projectID))
            recorder.spatial = spatial
            recorder.attach(to: spatial.arSession)
            self.recorder = recorder
            spatial.recorderDelegate = recorder
            // RoomPlan configures the session it was handed; if it also takes
            // the delegate, rejoin behind it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak recorder] in
                recorder?.ensureAttached()
            }
        }
        spatial.configure(
            projectID: projectID, levelID: levelID, scanSessionID: recorder?.sessionID,
            mapsDirectory: ScanCheckpointStore.shared.worldMapsDir(projectID))
        scanningFrameID = frameID
        scanningSessionID = recorder?.sessionID
        recorder?.record(.roomStarted, detail: currentRoomLabel)

        if justRelocalized {
            justRelocalized = false
            confirmPlaceSurvivedStart()
        } else {
            spatial.plantOriginAnchor()
        }
        phase = .scanning
    }

    /// Apple does not document whether a restored place survives RoomPlan
    /// starting its own capture. The anchor planted at the origin does or does
    /// not: if it is gone, so is the place, and this room starts a new frame.
    private func confirmPlaceSurvivedStart() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.phase == .scanning else { return }
            if !self.spatial.hasOriginAnchor {
                self.frameID = UUID()
                self.scanningFrameID = self.frameID
                self.spatial.startFresh()
                self.recorder?.record(.relocalizationFailed, detail: "place lost when capture started")
            }
            self.spatial.plantOriginAnchor()
        }
    }

    // MARK: Ending a room

    func finishRoom() {
        guard phase == .scanning else { return }
        stopCaptureKeepingRoom()
        phase = .processing
    }

    /// Throws away the room being scanned.
    func cancelRoom() {
        guard phase == .scanning else { return }
        // RoomPlan hands back a finished room after any stop, wanted or not.
        discards.arm()
        captureView.captureSession.stop(pauseARSession: false)
        captureRunning = false
        awaitingResult = false
        recorder?.record(.roomDiscarded, detail: currentRoomLabel)
        phase = .ready
    }

    private func stopCaptureKeepingRoom() {
        awaitingResult = true
        captureView.captureSession.stop(pauseARSession: false)
        captureRunning = false
        startProcessingTimeout()
    }

    /// Without this, a scanner that never answers would leave "Processing"
    /// on the screen for good, with no way out but quitting the app.
    private func startProcessingTimeout() {
        processingTimeout?.cancel()
        processingTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard let self, !Task.isCancelled, self.awaitingResult else { return }
            self.awaitingResult = false
            if self.phase == .processing {
                self.phase = .failed("The scanner did not finish this room. Please scan it again. Rooms already saved are safe.")
            }
        }
    }

    private func received(_ room: CapturedRoom, error: Error?) {
        guard awaitingResult else { return }
        awaitingResult = false
        processingTimeout?.cancel()
        guard !room.walls.isEmpty else {
            if phase == .processing {
                phase = .failed(error.map { "This room could not be processed: \($0.localizedDescription)" }
                    ?? "No walls were found. Try again, keeping the walls and the floor line in view.")
            }
            return
        }
        keep(room)
        if phase == .processing { phase = .review }
    }

    /// Writes a room to disk before anything else happens to it.
    private func keep(_ room: CapturedRoom) {
        guard let projectID else { return }
        var entry = ScannedRoom(
            id: room.identifier, name: "",
            summary: "\(room.walls.count) walls · \(room.doors.count) doors · \(room.windows.count) windows",
            lowConfidenceWalls: room.walls.filter { $0.confidence == .low }.count,
            frameID: scanningFrameID, sessionID: scanningSessionID)
        recorder?.noteAcceptedRoom(room.identifier)
        recorder?.record(.roomFinished, detail: currentRoomLabel)
        do {
            try ScanCheckpointStore.shared.checkpoint(
                room: room, name: "", projectID: projectID, levelID: levelID,
                scanSessionID: scanningSessionID, frameID: scanningFrameID,
                worldMapCheckpointID: spatial.bestCheckpoint?.id,
                cameraTransform: spatial.arSession.currentFrame.map { SpatialSession.floats($0.camera.transform) },
                floorCoverage: recorder?.live.observedFloorArea, wallCoverage: nil,
                meshChunkCount: recorder?.live.meshAnchorCount)
            recorder?.record(.checkpoint, detail: currentRoomLabel)
        } catch {
            entry.unsaved = room
            saveFailure = "\(error.localizedDescription)\n\nThis room is only in memory. Free up some space, then tap Done now — do not close the app first."
        }
        if scanningFrameID == frameID { frameHasRooms = true }
        rooms.append(entry)
        // A map taken right after a room is the best place to resume from.
        saveWorldMap(minimumInterval: 0)
    }

    private func saveWorldMap(minimumInterval: TimeInterval) {
        guard let projectID else { return }
        let frame = frameID
        spatial.checkpointWorldMap(
            acceptedRoomCount: rooms.count, lastAcceptedRoomID: rooms.last?.id,
            referenceKeyframe: nil, minimumInterval: minimumInterval
        ) { checkpoint in
            guard let checkpoint else { return }
            do {
                try ScanCheckpointStore.shared.updateFrames(for: projectID) { $0.maps[checkpoint.id] = frame }
            } catch {
                AppLog.scan.error("World map not indexed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: After a room

    /// Drops the last room and scans it again.
    func redoLastRoom() {
        guard let last = rooms.last, let projectID else { return }
        do {
            if last.unsaved == nil { try ScanCheckpointStore.shared.forget(last.id, projectID: projectID) }
        } catch {
            saveFailure = error.localizedDescription
            return
        }
        rooms.removeLast()
        recorder?.record(.roomDiscarded, detail: "scanning again")
        startRoom()
    }

    func renameLastRoom(_ name: String) {
        guard let projectID, let last = rooms.indices.last else { return }
        let name = name.trimmingCharacters(in: .whitespaces)
        do {
            if rooms[last].unsaved == nil {
                try ScanCheckpointStore.shared.rename(rooms[last].id, to: name, projectID: projectID)
            }
            rooms[last].name = name
        } catch {
            saveFailure = "The name was not saved. \(error.localizedDescription)"
        }
    }

    /// Takes a positioned photo from the next camera frame (spec §17).
    func takePhoto() { recorder?.takePhoto() }

    /// Called once the rooms are on the plan.
    func clearRooms() { rooms.removeAll() }

    // MARK: Interruptions

    /// The app has gone to the background — a phone call taken full screen,
    /// or a switch to another app. Smaller things (a banner, Control Center,
    /// a permission question) leave the camera running and are ignored.
    func wentToBackground() {
        placeUncertain = true
        guard phase == .scanning else { return }
        recorder?.record(.interrupted, detail: "app in background")
        cutShort = "The scan stopped when you left the app."
        saveWorldMap(minimumInterval: 0)
        // What was captured so far is processed like any other room. It may
        // be half a room, but half a room can be redone and nothing cannot.
        stopCaptureKeepingRoom()
        phase = .interrupted
    }

    /// Recognises the place from the last saved map. New rooms wait for it.
    private func findPlaceAgain(thenStart: Bool) {
        startWhenFound = thenStart
        guard spatial.bestCheckpoint != nil else {
            phase = .lost
            return
        }
        recorder?.record(.interruptionEnded, detail: "finding the place again")
        phase = .relocalizing
        spatial.beginRelocalization()
    }

    private func relocalizationChanged(_ state: RelocalizationState) {
        relocalization = state
        guard phase == .relocalizing else { return }
        switch state {
        case .succeeded:
            recorder?.record(.relocalized, detail: "coordinates verified")
            placeUncertain = false
            justRelocalized = true
            phase = .ready
            if startWhenFound {
                startWhenFound = false
                runCapture()
            }
        case .failed:
            recorder?.record(.relocalizationFailed, detail: "coordinates could not be verified")
            phase = .lost
        default:
            break
        }
    }

    func stopLookingForPlace() { spatial.abandonRelocalization() }

    /// Carries on without knowing how the new rooms relate to the old ones.
    /// They are kept in a frame of their own and placed beside them.
    func continueInNewFrame() {
        Task {
            await beginNewFrame()
            phase = .ready
            startRoom()
        }
    }

    private func beginNewFrame() async {
        // A sensor log describes one frame, so it ends with it.
        await finishRecorder()
        spatial.startFresh()
        frameID = UUID()
        frameHasRooms = false
        placeUncertain = false
        justRelocalized = false
    }

    // MARK: Picking up an unfinished walk

    /// Rooms from a walk that never reached Done. They are already on disk;
    /// this puts them back on the list and, when a map from the same walk was
    /// saved, lets it continue in the same coordinates.
    func adopt(_ unfinished: UnfinishedScan) {
        guard let projectID, rooms.isEmpty else { return }
        let store = ScanCheckpointStore.shared
        let frames = store.frames(for: projectID)
        let saved = unfinished.checkpoints.sorted { $0.capturedAt < $1.capturedAt }
        rooms = saved.map { checkpoint in
            ScannedRoom(
                id: checkpoint.id, name: checkpoint.typedName ?? "",
                summary: "Saved \(checkpoint.capturedAt.formatted(date: .abbreviated, time: .shortened))",
                frameID: ScanCheckpointStore.frame(of: checkpoint, in: frames),
                sessionID: checkpoint.scanSessionID, capturedAt: checkpoint.capturedAt)
        }
        levelID = saved.compactMap(\.levelID).first ?? levelID
        placeUncertain = true
        if let resume = store.resumePoint(for: projectID) {
            frameID = resume.frameID
            frameHasRooms = true
            spatial.adopt(resume.map)
        }
    }

    // MARK: Closing

    /// Closes the sensor session and hands back its log, coverage map and
    /// mesh. The next room starts a fresh one in the same frame.
    @discardableResult
    func finishRecorder() async -> ScanMerge.Session? {
        guard let recorder else { return nil }
        self.recorder = nil
        let log = await recorder.finish()
        return ScanMerge.Session(log: log, chunks: recorder.meshChunks, grid: recorder.coverageGrid)
    }

    /// Leaving the screen. Returns the sensor log, whose photos may still
    /// need bringing into the project.
    func endFlow() async -> ScanSessionLog? {
        UIApplication.shared.isIdleTimerDisabled = false
        if captureRunning { discards.arm() }
        if hasCaptured { captureView.captureSession.stop() }
        captureRunning = false
        awaitingResult = false
        processingTimeout?.cancel()
        placeUncertain = true
        spatial.arSession.pause()
        return await finishRecorder()?.log
    }

    private func updateIdleTimer() {
        let awake: Bool
        switch phase {
        case .scanning, .processing, .review, .saving, .relocalizing: awake = true
        default: awake = false
        }
        UIApplication.shared.isIdleTimerDisabled = awake && SettingsStore.shared.keepScreenAwakeDuringScan
    }

    private func checkTemperature() {
        let state = ProcessInfo.processInfo.thermalState
        let hot = state == .serious || state == .critical
        if hot, !isHot { recorder?.record(.thermalWarning, detail: "\(state.rawValue)") }
        isHot = hot
    }
}

/// Says whether the room RoomPlan is about to hand back was cancelled. RoomPlan
/// asks from outside the main actor and wants the answer at once, so this is a
/// small locked box rather than a property of the coordinator. A request
/// lapses after a few seconds: if RoomPlan never asks about the cancelled
/// room, the next good one must not be thrown away in its place.
private final class DiscardRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var armedAt: TimeInterval?

    func arm() {
        lock.lock()
        armedAt = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let armedAt else { return false }
        self.armedAt = nil
        return ProcessInfo.processInfo.systemUptime - armedAt < 5
    }
}

// MARK: - RoomPlan callbacks

extension ScanCoordinator: RoomCaptureViewDelegate {
    // RoomCaptureViewDelegate inherits NSCoding; the coordinator is never
    // actually archived, so these are inert conformances.
    nonisolated func encode(with coder: NSCoder) {}
    nonisolated convenience init?(coder: NSCoder) { return nil }

    nonisolated func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        // An error here means the scan ended early — too hot, too large, lost
        // tracking — not that there is nothing to show for it. Whatever was
        // captured is processed; a cancelled room is the only one refused.
        !discards.take()
    }

    nonisolated func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        Task { @MainActor in self.received(processedResult, error: error) }
    }
}

extension ScanCoordinator: RoomCaptureSessionDelegate {
    nonisolated func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        let text: String?
        switch instruction {
        case .moveCloseToWall: text = "Move closer to the wall"
        case .moveAwayFromWall: text = "Move farther from the wall"
        case .slowDown: text = "Move slower"
        case .turnOnLight: text = "Too dark — turn on a light"
        case .lowTexture: text = "Low detail — scan surrounding features"
        case .normal: text = nil
        @unknown default: text = nil
        }
        let kind = CapturedRoomBridge.adviceKind(for: instruction)
        Task { @MainActor in
            self.instructionText = text
            self.recorder?.setInstruction(kind)
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        let walls = room.walls.count
        let now = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
            self.liveWallCount = walls
            // The live room feeds wall coverage; once a second is plenty.
            if let recorder = self.recorder, now - self.lastLiveRoomForward >= 1.0 {
                self.lastLiveRoomForward = now
                recorder.updateLiveRoom(CapturedRoomBridge.dto(from: room, name: nil))
            }
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        guard let error else { return }
        AppLog.scan.error("Capture session ended with error: \(error.localizedDescription, privacy: .public)")
        Task { @MainActor in
            // The scanner stopped by itself. The partial room is on its way
            // through the same processing as a finished one.
            guard self.phase == .scanning else { return }
            self.recorder?.record(.warning, detail: "capture ended: \(error.localizedDescription)")
            self.cutShort = "The scanner stopped early: \(error.localizedDescription) Here is what it captured."
            self.captureRunning = false
            self.awaitingResult = true
            self.phase = .processing
            self.startProcessingTimeout()
        }
    }
}

struct RoomCaptureHostView: UIViewRepresentable {
    let coordinator: ScanCoordinator

    func makeUIView(context: Context) -> RoomCaptureView {
        coordinator.captureView
    }

    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}
