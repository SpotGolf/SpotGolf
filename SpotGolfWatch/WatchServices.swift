import CoreLocation
import Foundation
import Observation
import os
import SensorSources
import SwiftData

/// Every service the watch app runs, built and wired together once at launch. Owned by the app
/// delegate, so recording resumes as soon as the app launches, even when watchOS launches it in
/// the background (a round started on the phone, or a relaunch after a crash) and no view
/// appears. Views read it from the environment.
@Observable
@MainActor
final class WatchServices {
    let roundStore: RoundStore
    let locationManager = LocationManager()
    let syncService = SyncService()
    let workoutManager = WorkoutManager()
    /// The sensors and the microphone, shared by swing detection, contact detection and Developer Mode.
    let sensors = SensorInputs()
    let streamStore: StreamStore
    /// Sends the watch's log to the phone in chunks.
    let logChunks: LogChunkSender
    /// Where rounds and streams are saved. UI tests start each run empty, unless a test
    /// relaunches mid-round with --keep-rounds and needs the round it saved.
    let container: ModelContainer
    let contactMonitor: ContactMonitor
    let watchSync: WatchSync
    let puttCapture: PuttCaptureRecorder
    /// Putt Data Sharing's drill sessions, outside rounds.
    let drills: DrillRecorder
    let permissions: PermissionChecker
    /// What must work before the watch takes a round.
    let preRoundChecks: PreRoundChecks
    /// Shows the workout's status, which UI tests read to check recovery after a relaunch.
    let showsWorkoutStatus: Bool
    @ObservationIgnored private let swingDetector: SwingDetector
    @ObservationIgnored private var holeAdvancer = HoleAdvancer(moving: .playingHole)
    /// Asks the player to end the active round once they have left its final green.
    @ObservationIgnored private var roundEndPrompter: RoundEndPrompter?
    /// Checks the prompter's waits while no fixes come in.
    @ObservationIgnored private var roundEndTimer: Timer?
    /// Keeps the workout, and so mirroring, running after a round ends until the phone has it all.
    @ObservationIgnored private let workoutEndWait: WorkoutEndWait
    /// Asks the player to turn the active round's stroke suggestions into strokes.
    @ObservationIgnored private var strokePrompter: StrokePrompter?
    /// Checks the stroke pane's time while one is up.
    @ObservationIgnored private var strokePaneTimer: Timer?
    /// The app is on a lit screen, as far as it has been told.
    @ObservationIgnored private var isScreenAwake = false
    /// UI tests: ask about a shot and a putt on the first change of the playing hole.
    @ObservationIgnored private let asksAboutStrokes: Bool
    /// UI tests: the next change of the playing hole asks.
    @ObservationIgnored private var asksAboutStrokesNext = false
    /// UI tests: the standard bag, since no phone sends one.
    @ObservationIgnored private let usesStandardBag: Bool

    // The last values acted on, so only changes are acted on. Swing detection starts off.
    @ObservationIgnored private var hasLaunched = false
    @ObservationIgnored private var activeRoundID: UUID?
    /// The playing hole last written to Developer Mode's events.
    @ObservationIgnored private var recordedPlayingHole: Int?
    @ObservationIgnored private var detectsSwings = false
    /// The Developer Mode setting the active round runs with, so only a change starts or stops
    /// the capture. The round shows the Developer Mode page while it is on.
    private(set) var developerModeInRound = false
    /// The round screen shows the end round prompt while this is set.
    private(set) var asksToEndRound = false
    /// The stroke question or the club pane the round screen shows, or nil.
    private(set) var strokePane: StrokePrompter.Pane?

    init(options: LaunchOptions = .current) {
        container = Storage.container(for: options)
        let rounds = RoundStore(context: container.mainContext)
        streamStore = StreamStore(context: container.mainContext)
        let chunks = LogChunkSender(file: LogFile(maxFileBytes: LogChunkSender.maxFileBytes, keptFiles: 0),
                                    transport: syncService.transport)
        logChunks = chunks
        Log.setSink { line in
            chunks.file.write(line)
            Task { @MainActor in chunks.lineWritten() }
        }
        // Rounds start on the phone, so UI tests pass --start-round to begin one on the watch alone
        if options.isUITesting, options.startsRound {
            rounds.startRound(courseSelection: .uiTestCourse)
        }
        // UI tests run on simulators, which can't grant every permission
        permissions = PermissionChecker(source: options.isUITesting
                                        ? GrantedPermissionSource() : SystemPermissionSource())
        showsWorkoutStatus = options.isUITesting
        asksAboutStrokes = options.isUITesting && options.asksAboutStrokes
        usesStandardBag = options.isUITesting
        roundStore = rounds
        // Each line carries the active round; `recordingInputsChanged` keeps it up to date
        Log.roundID = rounds.activeRound?.id

        let workouts = workoutManager
        let inputs = sensors
        swingDetector = SwingDetector(sensors: inputs)
        contactMonitor = ContactMonitor(sensors: inputs) { workouts.isRunning }
        watchSync = WatchSync(sync: syncService, rounds: rounds, streams: streamStore)
        puttCapture = PuttCaptureRecorder(sensors: inputs)
        drills = DrillRecorder(sensors: inputs, workouts: workouts, sync: syncService) {
            rounds.activeRound != nil
        }
        if options.isUITesting {
            let consent = PhoneSettingsMessage(consentVersion: PuttSharing.consentVersion, sharerID: UUID(),
                                               equipment: PuttSharing.Equipment())
            let hasConsent = options.hasDrillConsent
            drills.settings = { hasConsent ? consent : nil }
        }
        preRoundChecks = PreRoundChecks(sensors: inputs, permissions: permissions, workout: workouts, location: locationManager)
        workoutManager.mirror = syncService.mirror
        // The phone reachable over WatchConnectivity is likely back in range for mirroring
        let routing = syncService.transport as? RoutingTransport
        syncService.onReachabilityChange { [weak routing, weak workouts] in
            guard let routing, routing.fallback.isReachable else { return }
            workouts?.phoneBecameReachable()
        }
        let drillRecorder = drills
        // UI tests run without a phone, so nothing would ever get the stream
        workoutEndWait = WorkoutEndWait(maxWait: options.isUITesting ? 0 : WorkoutEndWait.maxWait) { [weak rounds] in
            // A new round or a drill session needs the workout now
            guard rounds?.activeRound == nil, drillRecorder.state == .idle else { return }
            workouts.stop()
        }
    }

    /// Starts recording and syncing. Called once the app has launched.
    func start() {
        let sync = watchSync
        // The sensor sources' own lines, such as the microphone starting, go into the round's log
        SensorLog.handler = { level, message in
            switch level {
            case .notice: Log.sensors.notice("\(message)")
            case .error: Log.sensors.error("\(message)")
            }
        }
        // Rounds from the phone start only once the pre-round checks pass. Once the round has
        // started and its detectors have subscribed, the checks let go of the sensors.
        let checks = preRoundChecks
        sync.preRoundCheck = { checks.state(for: $0) }
        sync.runPreRoundChecks = { checks.run(roundID: $0) }
        checks.onFinished = { [weak self] roundID in
            guard let self else { return }
            self.watchSync.preRoundChecksFinished(roundID)
            if self.roundStore.activeRound?.id == roundID {
                checks.releaseSensors()
            }
        }
        locationManager.setUpdatesInBackground()
        let location = locationManager
        drills.startLocation = { location.startUpdating(for: "drills") }
        drills.stopLocation = { location.stopUpdating(for: "drills") }
        drills.locationDenied = { [.denied, .restricted].contains(location.authorizationStatus) }
        // Files sent are chunks of the log or drill sessions
        syncService.fileTransferFinished = { [weak self] metadata, error in
            guard let self, !self.logChunks.transferFinished(metadata, error: error) else { return }
            self.drills.transferFinished(metadata, error: error)
        }
        sync.onSendLog = { [weak self] in self?.logChunks.closeChunk() }
        sync.onStreamComplete = { [weak self] in self?.workoutEndWait.streamComplete($0) }
        locationManager.onRawLocations = { [weak self] locations in
            self?.drills.record(locations)
            // Outside a round there is no stream to record them in
            if self?.roundStore.activeRound != nil {
                sync.record(locations)
            }
            self?.preRoundChecks.received(locations)
            self?.puttCapture.record(locations)
            // Every fix, so leaving the green is seen over its whole time window
            for location in locations {
                self?.advanceHole(location)
                self?.promptRoundEnd(location)
                self?.promptStrokes(location)
                if let self, let round = self.roundStore.activeRound {
                    self.contactMonitor.update(location: location, round: round)
                }
            }
        }
        // Recorded first, so the stream has each swing and contact when the prompter looks for strokes
        swingDetector.onSwing = { [weak self] swing in
            sync.record(swing)
            self?.strokePrompter?.swing(swing)
            self?.puttCapture.record(event: "swing", value: Double(swing.peakG ?? 0), at: swing.timestamp)
        }
        contactMonitor.onContact = { [weak self] contact in
            sync.record(contact)
            self?.strokePrompter?.contact(contact)
        }
        // Developer Mode records a segment for each of the monitor's sessions on a green
        contactMonitor.onSession = { [weak self] in self?.puttCapture.sessionChanged($0) }
        contactMonitor.onDetectorContact = { [weak self] in self?.puttCapture.detectorContact($0) }
        contactMonitor.onDetectorCandidate = { [weak self] in self?.puttCapture.detectorCandidate($0) }
        contactMonitor.recordsCandidates = { [weak self] in self?.puttCapture.recordsRound ?? false }
        let monitor = contactMonitor
        puttCapture.greenZone = { monitor.zoneMargin }
        // Developer Mode's events: taps, haptics, swings, playing hole changes and the stream's events
        sensors.onGuarded = { [weak self] in self?.puttCapture.record(event: $0, value: $1) }
        // Settings changed on the phone mid-round take effect at once
        sync.onSettings = { [weak self] in self?.applyRoundSettings($0) }
        sync.onRoundDeleted = { [weak self] in self?.puttCapture.deleteCaptures(roundID: $0) }
        sync.onPhoneSettings = { [weak self] _ in self?.drills.settingsChanged() }
        // The watch's own account of its workout and sensors goes into the round's stream
        let record: (StreamEvent) -> Void = { [weak self] event in
            sync.record(event)
            self?.puttCapture.record(event)
        }
        workoutManager.onEvent = record
        preRoundChecks.onEvent = record
        sensors.onEvent = record
        swingDetector.onEvent = record
        contactMonitor.onEvent = record
        // A batched sensor that stays dead through its own restarts needs a new workout session
        sensors.onStalled = { [weak self] input in
            guard input != .microphone else { return }
            self?.workoutManager.restart(reason: "\(input.rawValue) stalled")
        }
        sync.sender.minBatchInterval = 5
        sync.sender.startRetryTimer()
        sync.sender.pump()
        // Segments left open by a kill
        puttCapture.recoverUnfinished()
        drills.recoverAtLaunch()
        logChunks.recoverAtLaunch()

        roundStore.addListener { [weak self] event in
            guard case .roundsChanged = event, let self else { return }
            self.recordingInputsChanged()
            // Developer Mode's events: the playing hole, however it changed
            let hole = self.roundStore.activeRound?.playingHoleNumber
            if hole != self.recordedPlayingHole {
                self.recordedPlayingHole = hole
                if let hole { self.puttCapture.record(event: "playingHole", value: Double(hole)) }
            }
            self.askAboutStrokesForUITest()
        }
        workoutManager.addRunningListener { [weak self] _ in self?.recordingInputsChanged() }
        // A round already active at launch, after a crash or a relaunch by watchOS
        recordingInputsChanged()
    }

    /// The phone's settings for the active round, sent mid-round: the zone changes at once, and
    /// Developer Mode starts or stops the capture when it changes.
    private func applyRoundSettings(_ settings: RoundSettingsMessage) {
        guard let round = roundStore.activeRound, round.id == settings.roundID else { return }
        contactMonitor.zoneMargin = settings.greenZone
        strokePrompter?.zoneMargin = settings.greenZone
        strokePrompter?.timeout = settings.questionTimeout
        guard settings.developerMode != developerModeInRound else { return }
        developerModeInRound = settings.developerMode
        if settings.developerMode {
            puttCapture.startInRound(roundID: round.id)
        } else {
            puttCapture.stop()
        }
    }

    /// Moves the playing hole on once the player has walked to the next tee. Runs here rather
    /// than in a view, so it works while watchOS runs the app in the background and no view is on
    /// screen. Nothing holds it back: a hole picked with the arrows is the hole the player is on,
    /// and it moves on from there like any other. The timeline is set by the strokes added on
    /// the phone.
    private func advanceHole(_ location: CLLocation) {
        guard let round = roundStore.activeRound,
              let next = holeAdvancer.advance(location: location, courseSelection: round.courseSelection,
                                              holeIndex: round.playingHoleIndex) else { return }
        Log.rounds.notice("Round \(round.id): the player walked to hole \(round.holeNumber(at: next))")
        // The fix's time, since shots and putts are placed by the times of the fixes
        roundStore.setPlayingHole(next, at: location.timestamp)
    }

    /// How often the end round prompt's waits are checked without fixes.
    static let roundEndCheckInterval: TimeInterval = 30

    /// Asks the player to end the round once they have left the final green, and ends it when
    /// they don't answer. See plans/2026-11-02-end-round-prompt.md.
    private func promptRoundEnd(_ location: CLLocation) {
        guard let change = roundEndPrompter?.update(location: location) else { return }
        roundEndChanged(change)
    }

    private func checkRoundEnd() {
        guard let change = roundEndPrompter?.check(at: Date()) else { return }
        roundEndChanged(change)
    }

    private func roundEndChanged(_ change: RoundEndPrompter.Change) {
        guard let round = roundStore.activeRound else { return }
        switch change {
        case .ask:
            let lastOnGreen = roundEndPrompter?.endTime?.formatted(.iso8601) ?? "unknown"
            Log.rounds.notice("Round \(round.id) asking to end: left the final green, last on it at \(lastOnGreen)")
            sensors.play(.notification)
            asksToEndRound = true
        case .stopAsking:
            Log.rounds.notice("Round \(round.id) no longer asking to end: back on the final green")
            asksToEndRound = false
        case .end(let date):
            Log.rounds.notice("Round \(round.id) ended automatically, at the last fix on the final green (\(date.formatted(.iso8601)))")
            asksToEndRound = false
            watchSync.endRound(at: date)
        }
    }

    /// The prompt's End Round: ends the round at the last fix on the final green.
    func endRoundFromPrompt() {
        asksToEndRound = false
        let endTime = roundEndPrompter?.endTime ?? Date()
        if let round = roundStore.activeRound {
            Log.rounds.notice("Round \(round.id) ended from the prompt, at the last fix on the final green (\(endTime.formatted(.iso8601)))")
        }
        watchSync.endRound(at: endTime)
    }

    /// The prompt's Keep Playing: no more asking this round.
    func keepPlaying() {
        if let round = roundStore.activeRound {
            Log.rounds.notice("Round \(round.id) keeps playing: no more asking to end")
        }
        asksToEndRound = false
        roundEndPrompter?.keepPlaying()
    }

    // MARK: - Stroke prompts

    /// How often the stroke pane's time is checked while one is up.
    static let strokePaneCheckInterval: TimeInterval = 1

    /// The player's bag as the phone last sent it, for the club guess and the club pane.
    private var strokeBag: GolfBag {
        usesStandardBag ? .standard : WatchSync.bag
    }

    /// What the watch has recorded of the round, for `StrokeFinder`.
    private func recording(of round: Round) -> StrokePrompter.Recording {
        StrokePrompter.Recording(points: streamStore.points(for: round.id), swings: streamStore.swings(for: round.id),
                                 contacts: streamStore.contacts(for: round.id), events: streamStore.events(for: round.id))
    }

    /// Asks about the shots and putts the player has walked away from, with a wrist tap. Runs
    /// here like `advanceHole`, so it works while no view is on screen.
    /// See plans/2026-11-19-watch-stroke-prompts.md.
    private func promptStrokes(_ location: CLLocation) {
        guard let round = roundStore.activeRound, strokePrompter != nil else { return }
        let tapsWrist = strokePrompter?.fix(location, now: Date(), round: round) { self.recording(of: round) } ?? false
        strokePaneChanged(tapsWrist: tapsWrist)
    }

    /// The app came onto a lit screen, or left it. A look at the watch at a shot's or a putt's
    /// spot asks about it, and a pane's time counts only while the screen is lit.
    func screenChanged(isAwake: Bool) {
        guard isAwake != isScreenAwake else { return }
        isScreenAwake = isAwake
        guard let round = roundStore.activeRound, strokePrompter != nil else { return }
        if isAwake {
            strokePrompter?.screenWoke(now: Date(), round: round) { self.recording(of: round) }
        } else {
            strokePrompter?.screenSlept(now: Date())
        }
        strokePaneChanged()
    }

    /// Yes or No on the stroke question. Yes adds the stroke at once.
    func answerStrokeQuestion(yes: Bool) {
        sensors.tapped()
        guard let round = roundStore.activeRound else { return }
        if yes {
            if let added = strokePrompter?.yes(now: Date(), round: round, bag: strokeBag) {
                Log.rounds.notice("Round \(round.id): the player confirmed a stroke on hole \(round.holeNumber(at: added.holeIndex))")
                watchSync.addStroke(added.stroke, holeIndex: added.holeIndex)
            }
        } else {
            Log.rounds.notice("Round \(round.id): the player answered No to a stroke question")
            strokePrompter?.no(now: Date())
        }
        strokePaneChanged()
    }

    /// A club picked on the club pane, for the stroke just added.
    func pickStrokeClub(_ club: Club) {
        sensors.tapped()
        if let change = strokePrompter?.pickClub(club, now: Date()) {
            watchSync.setStrokeClub(strokeID: change.strokeID, club: change.club)
        }
        strokePaneChanged()
    }

    private func checkStrokePane() {
        guard strokePrompter?.check(now: Date()) == true else { return }
        if let round = roundStore.activeRound {
            Log.rounds.notice("Round \(round.id): a stroke pane closed with no tap")
        }
        strokePaneChanged()
    }

    /// Shows what the prompter has on its pane, taps the wrist when it asks, and checks the
    /// pane's time while one is up.
    private func strokePaneChanged(tapsWrist: Bool = false) {
        let pane = strokePrompter?.pane
        if tapsWrist {
            sensors.play(.notification)
        }
        if pane != strokePane {
            if case .question(let question) = pane, let round = roundStore.activeRound {
                Log.rounds.notice("Round \(round.id) asking about a \(question.candidate.isPutt ? "putt" : "shot") on hole \(question.holeNumber), wrist tap: \(tapsWrist)")
            }
            strokePane = pane
        }
        if pane == nil {
            strokePaneTimer?.invalidate()
            strokePaneTimer = nil
        } else if strokePaneTimer == nil {
            strokePaneTimer = Timer.scheduledTimer(withTimeInterval: Self.strokePaneCheckInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkStrokePane() }
            }
        }
    }

    /// A new prompter for the round that just became active. It asks about nothing hit before
    /// now: its answers are not saved, so after a relaunch the round's earlier suggestions would
    /// all be asked about again.
    private func startStrokePrompter(for round: Round) {
        var prompter = StrokePrompter(since: Date())
        prompter.timeout = WatchSync.questionTimeout
        prompter.zoneMargin = WatchSync.greenZone
        if isScreenAwake {
            prompter.screenWoke(now: Date(), round: round) { StrokePrompter.Recording() }
        }
        strokePrompter = prompter
        asksAboutStrokesNext = asksAboutStrokes
        strokePaneChanged()
    }

    /// UI tests: asks about a shot and then a putt on the first hole, once, when the playing
    /// hole first changes. A test's tap on an arrow then stands for walking away from them, with
    /// no GPS: the simulator's first fixes can be from wherever the last test left it.
    private func askAboutStrokesForUITest() {
        guard asksAboutStrokesNext, let round = roundStore.activeRound, !round.playingHoleChanges.isEmpty else { return }
        asksAboutStrokesNext = false
        let now = Date()
        let spot = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let shot = StrokeSuggestion(timestamp: now.addingTimeInterval(-60), kind: .swing(peakG: 20), coordinate: spot)
        let putt = StrokeSuggestion(timestamp: now.addingTimeInterval(-30), kind: .contact(score: 5), coordinate: spot)
        strokePrompter?.ask([shot, putt].map { StrokePrompter.Candidate(suggestion: $0, holeIndex: 0) }, now: now, round: round)
        strokePaneChanged()
    }

    private func stopStrokePrompter() {
        strokePrompter = nil
        strokePaneChanged()
    }

    /// How long a workout launched by the phone waits for its round. The phone keeps sending
    /// the start while the user leaves it, and the workout keeps the watch reachable for it.
    static let roundWaitTime: TimeInterval = 3 * 60

    /// When the workout launched by the phone gives up waiting for a round. Each launch moves it.
    @ObservationIgnored private var roundWaitDeadline: Date?

    /// The workout keeps the app running for the round; if no round is active in time, it is not needed.
    func startWorkoutWaitingForRound() {
        workoutManager.start()
        let deadline = Date().addingTimeInterval(Self.roundWaitTime)
        roundWaitDeadline = deadline
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.roundWaitTime))
            // A later launch moved the deadline; its own wait stops the workout
            guard let self, self.roundWaitDeadline == deadline, self.roundStore.activeRound == nil else { return }
            Log.workout.notice("No round arrived after the workout launch; stopping the workout")
            self.workoutManager.stop()
        }
    }

    /// Starts and stops recording, and swing detection, as the active round and workout change.
    private func recordingInputsChanged() {
        let activeID = roundStore.activeRound?.id
        let isActive = activeID != nil
        let isFirst = !hasLaunched
        hasLaunched = true
        if isFirst || activeID != activeRoundID {
            let endedRoundID = activeRoundID
            activeRoundID = activeID
            Log.roundID = activeID
            activeRoundChanged(isActive, endedRoundID: endedRoundID)
            // The round's lines go to the phone now, rather than when the chunk fills or ages
            if endedRoundID != nil {
                logChunks.closeChunk()
            }
        }
        // Batched accelerometer data only arrives while the workout runs, which is some time
        // after it is asked to start
        let detect = isActive && workoutManager.isRunning
        if detect != detectsSwings {
            detectsSwings = detect
            Log.swings.notice("Swing detection wanted: \(detect)")
            if detect {
                swingDetector.start()
            } else {
                swingDetector.stop()
            }
        }
    }

    /// Records while a round is active, and stops everything once it is not. The workout stops
    /// once the phone has the ended round's stream.
    private func activeRoundChanged(_ isActive: Bool, endedRoundID: UUID?) {
        Log.rounds.notice("Active round: \(isActive)")
        if isActive, let round = roundStore.activeRound {
            // What it saw of the last round's holes says nothing about this one's
            holeAdvancer = HoleAdvancer(moving: .playingHole)
            contactMonitor.zoneMargin = WatchSync.greenZone
            // A round takes the workout and the sensors from a drill session, which ends and is sent
            drills.stop()
            // Old captures go first, whether or not this round records one
            puttCapture.pruneCaptures(keeping: round.id)
            developerModeInRound = WatchSync.developerMode
            if developerModeInRound {
                puttCapture.startInRound(roundID: round.id)
            } else {
                puttCapture.stop()
            }
            locationManager.startUpdating()
            workoutEndWait.cancel()
            workoutManager.start()
            roundEndPrompter = RoundEndPrompter(courseSelection: round.courseSelection, lastHoleIndex: round.lastHoleIndex)
            asksToEndRound = false
            startStrokePrompter(for: round)
            roundEndTimer?.invalidate()
            roundEndTimer = Timer.scheduledTimer(withTimeInterval: Self.roundEndCheckInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkRoundEnd() }
            }
        } else {
            // The monitor's stop closes the open segment, after the contact it flushes; the capture ends after both
            contactMonitor.roundEnded()
            developerModeInRound = false
            roundEndPrompter = nil
            asksToEndRound = false
            roundEndTimer?.invalidate()
            roundEndTimer = nil
            stopStrokePrompter()
            let capturedRound = puttCapture.captureRoundID
            contactMonitor.afterPending { [weak self] in self?.puttCapture.roundEnded(roundID: capturedRound) }
            locationManager.stopUpdating()
            if let endedRoundID {
                workoutEndWait.roundEnded(endedRoundID, hasStream: streamStore.roundIDs().contains(endedRoundID))
            } else {
                workoutManager.stop()
            }
        }
    }
}
