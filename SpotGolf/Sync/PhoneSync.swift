import Foundation
import Observation
import os

/// The phone's side of the messaging: starting and ending rounds with the watch, receiving
/// the watch's stream, and keeping the pins and strokes in step. The hole each device shows is
/// never sent: the phone moves its own on from the stream's fixes (`DisplayHoleAdvance`).
@MainActor
@Observable
final class PhoneSync {
    /// How long the phone waits before sending a failed start or end request again.
    nonisolated static let defaultRetryDelay: TimeInterval = 5

    enum StartState: Equatable {
        case waiting
        /// No confirmation in time. The phone keeps sending the start; the user can also
        /// retry, which relaunches the watch app, or cancel.
        case timedOut
        /// The watch refused until these are granted on it: the user can retry or cancel.
        case needsPermissions([AppPermission])
        /// The watch app is on another version: the user installs this version on the watch,
        /// then retries, or cancels.
        case needsWatchUpdate(watchVersion: String)
        /// The watch is running its pre-round checks. The phone keeps sending the start, whose
        /// reply brings the result; there is no timeout while the watch is checking.
        case checking
        /// The watch's pre-round checks found these would not work: the user can retry, which
        /// runs the checks again, or cancel.
        case checksFailed([CheckFailure])
    }

    /// How the starting round's start stands. Nil when no round is starting; only one round
    /// can be in progress.
    private(set) var startState: StartState?

    /// The start is still being sent: waiting, or timed out but not refused. A refusal waits
    /// for the user instead.
    private var isSendingStart: Bool {
        switch startState {
        case .waiting, .timedOut, .checking: true
        case .needsPermissions, .needsWatchUpdate, .checksFailed, nil: false
        }
    }

    /// This app's version, sent with each start; the watch refuses any other. Tests set it.
    @ObservationIgnored var version = AppVersion.text()

    let sync: SyncService
    let rounds: RoundStore
    let streams: StreamStore
    let receiver: StreamReceiver
    let snapshots: SnapshotSync
    /// Moves the display hole on as the watch's fixes arrive.
    let holeAdvance: DisplayHoleAdvance

    /// False only for UI tests, which run without a watch: rounds start and end on the phone alone.
    private let requiresWatch: Bool
    private let startTimeout: TimeInterval
    private let retryDelay: TimeInterval
    /// Launches the watch app so it can take the round. `HKHealthStore.startWatchApp` in the app.
    private let launchWatchApp: () -> Void
    /// The Developer Mode setting, sent with each round start.
    @ObservationIgnored var developerMode: () -> Bool = { false }
    /// Told when the watch finished a Putt Data Sharing session, before its file arrives.
    @ObservationIgnored var onPuttSession: ((PuttSessionNotice) -> Void)?
    /// The Green Zone setting in meters, sent with each round start.
    @ObservationIgnored var greenZone: () -> Double = { HoleShape.chipZoneMargin }
    /// The Watch question timeout setting in seconds, sent with each round start.
    @ObservationIgnored var questionTimeout: () -> TimeInterval = { RoundSettingsMessage.defaultQuestionTimeout }
    /// The bag club guesses go by, sent with each round start for the watch's club pane.
    @ObservationIgnored var bag: () -> GolfBag = { GolfBag(clubs: []) }
    /// Times out the starting round's wait for the watch.
    private var startTimer: Timer?
    /// Sends the round in progress's failed start or end request again.
    private var retryTimer: Timer?

    init(sync: SyncService, rounds: RoundStore, streams: StreamStore,
         requiresWatch: Bool = true, startTimeout: TimeInterval = SyncService.startTimeout,
         retryDelay: TimeInterval = PhoneSync.defaultRetryDelay,
         launchWatchApp: @escaping () -> Void = {}) {
        self.sync = sync
        self.rounds = rounds
        self.streams = streams
        self.requiresWatch = requiresWatch
        self.startTimeout = startTimeout
        self.retryDelay = retryDelay
        self.launchWatchApp = launchWatchApp
        receiver = StreamReceiver(rounds: rounds, streams: streams)
        let advance = DisplayHoleAdvance(rounds: rounds)
        holeAdvance = advance
        receiver.onFixes = { advance.received($0, roundID: $1) }
        snapshots = SnapshotSync(sync: sync, rounds: rounds, sendsStrokes: true)
        snapshots.roundSettings = { [weak self] round in self?.roundSettings(for: round) }

        sync.handler = { [weak self] message in self?.handle(message) }
        rounds.addListener { [weak self] event in self?.roundChanged(event) }
        sync.onReachabilityChange { [weak self] in self?.reachabilityChanged() }

        // A round left starting when the app quit is sent again when the watch is reachable
        if rounds.currentRound?.status == .starting {
            startState = .timedOut
        }
    }

    /// The settings the watch follows, as they stand now.
    private func roundSettings(for round: Round) -> RoundSettingsMessage {
        RoundSettingsMessage(roundID: round.id, developerMode: developerMode(),
                             greenZone: greenZone(), questionTimeout: questionTimeout(), bag: bag().sent)
    }

    /// Sends the active round's settings to the watch, so a change made on the phone mid-round
    /// takes effect there. Called when the round is opened.
    func sendSettings() {
        guard let round = rounds.activeRound else { return }
        snapshots.sendSettings(round)
    }

    /// Sends changes made on the phone to the watch.
    private func roundChanged(_ event: RoundEvent) {
        switch event {
        case .pinsChanged(let round): snapshots.sendPins(round)
        case .strokesChanged(let round): snapshots.sendStrokes(round)
        case .roundDeleted(let id):
            // Queued, so a watch that is away deletes the round's capture later
            sync.queue(.roundDeleted(RoundDeleted(roundID: id)))
        case .roundsChanged: break
        }
    }

    // MARK: - Start

    /// Adds a round and asks the watch to start it. It becomes active once the watch confirms.
    /// Returns the round in progress instead when there is one, since only one can be.
    @discardableResult
    func startRound(courseSelection: CourseSelection) -> UUID {
        if let current = rounds.currentRound { return current.id }
        let round = rounds.startRound(courseSelection: courseSelection, status: .starting)
        Log.rounds.notice("Round \(round.id) starting")
        beginStart(round)
        return round.id
    }

    /// Resumes an ended round, through the same handshake as a new one.
    func resumeRound(_ roundID: UUID) {
        guard rounds.currentRound == nil, let round = rounds.round(roundID), round.status == .ended else { return }
        rounds.update(roundID) { round in
            round.status = .starting
            round.resumedFromEnd = round.endedAt
            round.endedAt = nil
            round.lastSeq = nil
            round.endConfirmed = false
        }
        beginStart(round)
    }

    func retryStart(_ roundID: UUID) {
        guard let round = rounds.round(roundID), round.status == .starting else { return }
        beginStart(round)
    }

    /// Gives up on a round that has not started. If the watch did start it, it deletes it.
    /// A resumed round goes back to ended instead, and keeps its data.
    func cancelStart(_ roundID: UUID) {
        guard let round = rounds.round(roundID) else { return }
        cancelStart(round)
    }

    private func cancelStart(_ round: Round) {
        guard round.status == .starting else { return }
        let roundID = round.id
        Log.rounds.notice("Round \(roundID) start cancelled")
        stopWaiting()
        if let endedAt = round.resumedFromEnd {
            rounds.update(roundID) { round in
                round.status = .ended
                round.endedAt = endedAt
                round.resumedFromEnd = nil
                round.endConfirmed = false
            }
            // If the watch did resume it, it ends it again and says where its stream ends
            let request = SyncMessage.endRequest(EndRequest(roundID: roundID, endedAt: endedAt))
            sync.send(request, reply: { [weak self] in self?.receiveReply($0) })
            sync.queue(request)
            return
        }
        rounds.deleteRound(roundID)
        streams.delete(roundID)
        let message = SyncMessage.cancelRound(CancelRound(roundID: roundID))
        sync.send(message)
        sync.queue(message)
    }

    private func beginStart(_ round: Round) {
        guard requiresWatch else {
            rounds.update(round.id) { $0.status = .starting }
            started(round)
            return
        }
        let roundID = round.id
        startState = .waiting
        startTimer?.invalidate()
        startTimer = Timer.scheduledTimer(withTimeInterval: startTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.startState == .waiting else { return }
                // The start is still sent again after this, until the user cancels. The
                // phone can take a while to see a watch app it launched as reachable.
                Log.rounds.error("Round \(roundID): watch did not confirm the start in time")
                self.startState = .timedOut
            }
        }
        launchWatchApp()
        sendStart(round)
    }

    private func sendStart(_ round: Round) {
        guard round.status == .starting else { return }
        let course: Data
        do {
            course = try JSONEncoder().encode(round.courseSelection.trimmed).gzipCompressed()
        } catch {
            Log.sync.error("Could not encode the course for round \(round.id): \(String(describing: error))")
            sync.syncError = String(localized: "Could not send the round to the watch.")
            return
        }
        let start = StartRound(roundID: round.id, date: round.date, course: course,
                               pins: round.pins,
                               strokes: round.strokesSnapshot,
                               streamBase: receiver.have(for: round.id),
                               version: version,
                               developerMode: developerMode(),
                               greenZone: greenZone(),
                               questionTimeout: questionTimeout(),
                               bag: bag().sent)
        sync.send(.startRound(start), reply: { [weak self] in self?.receiveReply($0) }, failure: { [weak self] _ in
            // SyncService logs the failure. Sent again after a short wait, and when the watch
            // becomes reachable, until the watch confirms or the user cancels
            self?.retryLater()
        })
    }

    /// Sends the round in progress's failed start or end request again after `retryDelay`, if
    /// it is still needed then.
    private func retryLater() {
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: retryDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.retryTimer = nil
                guard let round = self.rounds.currentRound else { return }
                switch round.status {
                case .starting where self.isSendingStart:
                    self.sendStart(round)
                case .ending:
                    self.sendEndRequest(round)
                default:
                    break
                }
            }
        }
    }

    private func started(_ round: Round) {
        guard round.status == .starting else { return }
        stopWaiting()
        Log.rounds.notice("Round \(round.id) active: watch confirmed")
        rounds.update(round.id) { round in
            round.status = .active
            round.resumedFromEnd = nil
        }
        // Holes without a pin show the green's center until a real pin is known
        rounds.addCenterPins(roundID: round.id)
        snapshots.updateContext(round)
    }

    /// The watch is checking that it can record the round. The start goes again every
    /// `retryDelay`, and its reply brings the result.
    private func checking(_ round: Round) {
        guard round.status == .starting, isSendingStart else { return }
        stopStartTimer()
        if startState != .checking {
            Log.rounds.notice("Round \(round.id): watch is running its pre-round checks")
            startState = .checking
        }
        retryLater()
    }

    /// The watch refused the round. It waits for the user to retry or cancel.
    private func refused(_ round: Round, reason: StartRoundRefused.Reason) {
        guard round.status == .starting else { return }
        stopStartTimer()
        switch reason {
        case .missingPermissions(let missing):
            Log.rounds.error("Round \(round.id): watch is missing \(missing.map(\.rawValue).joined(separator: ", "))")
            startState = .needsPermissions(missing)
        case .versionMismatch(let watchVersion):
            Log.rounds.error("Round \(round.id): watch app is version \(watchVersion), this app \(self.version)")
            startState = .needsWatchUpdate(watchVersion: watchVersion)
        case .checksFailed(let failures):
            Log.rounds.error("Round \(round.id): watch pre-round checks failed: \(failures.map(\.text).joined(separator: ", "))")
            startState = .checksFailed(failures)
        }
    }

    private func stopStartTimer() {
        startTimer?.invalidate()
        startTimer = nil
    }

    private func stopWaiting() {
        stopStartTimer()
        retryTimer?.invalidate()
        retryTimer = nil
        startState = nil
    }

    // MARK: - End

    /// Ends the round on the phone. It stays ending until the watch's stream has fully arrived.
    func endRound(_ roundID: UUID) {
        guard let round = rounds.round(roundID) else { return }
        switch round.status {
        case .starting:
            cancelStart(round)
        case .active:
            Log.rounds.notice("Round \(roundID) ending on the phone")
            let endedAt = Date()
            rounds.update(roundID) { round in
                round.status = .ending
                round.endedAt = endedAt
            }
            guard requiresWatch else {
                finish(round)
                return
            }
            sendEndRequest(round)
            // The queued copy reaches the watch even if it is not running now
            sync.queue(.endRequest(EndRequest(roundID: roundID, endedAt: endedAt)))
        case .ending, .ended:
            break
        }
    }

    /// Ends the round now, without waiting for the watch. Late records up to the end time are still kept.
    func forceEnd(_ roundID: UUID) {
        guard let round = rounds.round(roundID), round.status == .ending else { return }
        Log.rounds.notice("Round \(roundID) force ended before the watch sent everything")
        finish(round)
    }

    private func sendEndRequest(_ round: Round) {
        guard round.status == .ending, !round.endConfirmed, let endedAt = round.endedAt else { return }
        sync.send(.endRequest(EndRequest(roundID: round.id, endedAt: endedAt)),
                  reply: { [weak self] in self?.receiveReply($0) },
                  failure: { [weak self] _ in
            // SyncService logs the failure
            self?.retryLater()
        })
    }

    /// The watch has ended the round, and `lastSeq` is its last record.
    private func watchEnded(_ round: Round, lastSeq: Int?) {
        rounds.update(round.id) { round in
            if let lastSeq {
                round.lastSeq = lastSeq
            }
            round.endConfirmed = true
        }
        // Records past the watch's last one were dropped on the watch. Nil also means the
        // watch no longer knows the round, so nothing is removed then.
        if let lastSeq {
            streams.truncate(round.id, to: lastSeq + 1)
        }
        finishIfComplete(round)
    }

    /// An ending round is done once every record up to the watch's last one has arrived.
    private func finishIfComplete(_ round: Round) {
        guard round.status == .ending, round.endConfirmed,
              receiver.have(for: round.id) > (round.lastSeq ?? -1) else { return }
        finish(round)
    }

    private func finish(_ round: Round) {
        Log.rounds.notice("Round \(round.id) ended, \(self.receiver.have(for: round.id)) records")
        rounds.update(round.id) { $0.end(at: Date()) }
    }

    // MARK: - Import

    /// Adds an active round read from an export, with its stream.
    /// Returns false when another round is in progress, since only one can be.
    @discardableResult
    func importRound(_ round: Round, records: [StreamRecord]) -> Bool {
        guard rounds.currentRound == nil else { return false }
        rounds.add(round)
        rounds.addCenterPins(roundID: round.id)
        streams.append(records, roundID: round.id)
        return true
    }

    // MARK: - Receive

    private func handle(_ message: SyncMessage) -> SyncMessage? {
        switch message {
        case .endRound(let end):
            receiveEndRound(end)
            return .endAck(EndAck(roundID: end.roundID, lastSeq: nil))
        case .streamBatch(let batch):
            let ack = receiver.receive(batch)
            if let round = rounds.round(batch.roundID) {
                finishIfComplete(round)
            }
            return .streamAck(ack)
        case .pins(let pins):
            snapshots.apply(pins)
            return nil
        case .context(let context):
            snapshots.apply(context)
            return nil
        case .startRoundAck, .startRoundRefused, .startRoundChecking, .endAck:
            receiveReply(message)
            return nil
        case .puttSession(let notice):
            onPuttSession?(notice)
            return nil
        case .strokeChanges(let changes):
            return receiveStrokeChanges(changes)
        case .startRound, .cancelRound, .roundDeleted, .endRequest, .streamAck, .strokes, .settings, .chunk, .phoneSettings, .sendLog:
            return nil
        }
    }

    /// The watch's answer to a start or an end request, as the reply to the request or as its
    /// own message. One for a round the phone no longer has is dropped.
    private func receiveReply(_ reply: SyncMessage) {
        switch reply {
        case .startRoundAck(let ack):
            if let round = rounds.round(ack.roundID) { started(round) }
        case .startRoundRefused(let refused):
            if let round = rounds.round(refused.roundID) { self.refused(round, reason: refused.reason) }
        case .startRoundChecking(let checking):
            if let round = rounds.round(checking.roundID) { self.checking(round) }
        case .endAck(let ack):
            if let round = rounds.round(ack.roundID) { watchEnded(round, lastSeq: ack.lastSeq) }
        default:
            break
        }
    }

    /// Applies the stroke changes the player made on the watch, and replies with the phone's
    /// strokes, which say how far it has applied them. The hole the phone shows stays as it is.
    private func receiveStrokeChanges(_ changes: StrokeChanges) -> SyncMessage? {
        guard let round = rounds.round(changes.roundID) else {
            Log.rounds.error("Watch changed strokes of unknown round \(changes.roundID)")
            return nil
        }
        let version = round.strokesVersion
        let isNew = rounds.applyWatchChanges(changes.changes, roundID: changes.roundID)
        if isNew {
            Log.rounds.notice("Round \(round.id): applied the watch's stroke changes up to \(round.watchChangeNumber)")
        }
        // A change to a stroke sends the strokes by itself. One that changed nothing, such as a
        // suggestion already taken on the phone, must still be heard as applied
        if isNew, round.strokesVersion == version {
            snapshots.sendStrokes(round)
        }
        return .strokes(round.strokesSnapshot)
    }

    private func receiveEndRound(_ end: EndRound) {
        guard let round = rounds.round(end.roundID) else {
            Log.rounds.error("Watch ended unknown round \(end.roundID)")
            return
        }
        Log.rounds.notice("Round \(end.roundID) ended on the watch")
        let wasStarting = round.status == .starting
        rounds.update(end.roundID) { round in
            if round.status == .starting || round.status == .active {
                round.status = .ending
            }
            if round.endedAt == nil {
                round.endedAt = end.endedAt
            }
        }
        if wasStarting {
            stopWaiting()
        }
        watchEnded(round, lastSeq: end.lastSeq)
    }

    // MARK: - Reachability

    private func reachabilityChanged() {
        guard sync.transport.isReachable else { return }
        guard let round = rounds.currentRound else { return }
        switch round.status {
        case .starting where isSendingStart:
            sendStart(round)
        case .active:
            // Tells the watch where to continue, without waiting for its next fix
            sync.send(.streamAck(receiver.ack(for: round.id)))
        case .ending:
            sendEndRequest(round)
            sync.send(.streamAck(receiver.ack(for: round.id)))
        default:
            break
        }
    }
}
