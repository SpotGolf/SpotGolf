import Foundation
import Observation
import os
import CoreLocation

/// The watch's side of the messaging: taking rounds the phone starts, recording the stream
/// and sending it, ending rounds, and keeping the timeline and strokes in step.
@MainActor
@Observable
final class WatchSync {
    let sync: SyncService
    let rounds: RoundStore
    let streams: StreamStore
    let sender: StreamSender
    let snapshots: SnapshotSync

    /// Where the pre-round checks are for a round. A new round starts only once they pass.
    /// Without checks set, as in tests of other flows, every round passes.
    @ObservationIgnored var preRoundCheck: (UUID) -> PreRoundCheckState = { _ in .passed }

    /// Starts the pre-round checks for a round. Whoever runs them calls
    /// `preRoundChecksFinished` when they end.
    @ObservationIgnored var runPreRoundChecks: (UUID) -> Void = { _ in }

    /// The latest start for each round whose checks are running, finished once they end.
    @ObservationIgnored private var checkingStarts: [UUID: StartRound] = [:]

    /// Called on the main actor with the phone's settings each time they arrive for the active
    /// round: with the start, when the round is opened on the phone, and in the context.
    @ObservationIgnored var onSettings: ((RoundSettingsMessage) -> Void)?

    /// Called on the main actor when the phone deleted or canceled a round, so its captures go too.
    @ObservationIgnored var onRoundDeleted: ((UUID) -> Void)?

    /// Called on the main actor when the phone's Putt Data Sharing settings arrive.
    @ObservationIgnored var onPhoneSettings: ((PhoneSettingsMessage) -> Void)?

    /// Called on the main actor when the phone asks for the log written so far.
    @ObservationIgnored var onSendLog: (() -> Void)?

    /// Called on the main actor with an ended round once the phone has its whole stream.
    @ObservationIgnored var onStreamComplete: ((UUID) -> Void)?

    /// This app's version. A round from a phone app on any other version is refused, so the two
    /// never record with different code. Tests set it.
    @ObservationIgnored var version = AppVersion.text()

    /// Events from before a round is active, kept for the round that comes: the workout the
    /// phone launches starts before the round arrives.
    @ObservationIgnored private var pendingEvents: [StreamEvent] = []
    static let pendingEventLimit = 50
    static let pendingEventAge: TimeInterval = 5 * 60

    /// Where the phone's Developer Mode setting is kept, for a round resumed after a relaunch.
    static let developerModeKey = "developerMode"

    /// The last Developer Mode setting the phone sent. Off until the phone says otherwise.
    static var developerMode: Bool {
        UserDefaults.standard.bool(forKey: developerModeKey)
    }
    /// Where the phone's Putt Data Sharing settings are kept.
    static let phoneSettingsKey = "puttSharingSettings"

    /// The last Putt Data Sharing settings the phone sent, or nil before any.
    static var phoneSettings: PhoneSettingsMessage? {
        UserDefaults.standard.data(forKey: phoneSettingsKey).flatMap { try? JSONDecoder().decode(PhoneSettingsMessage.self, from: $0) }
    }

    /// Where the phone's Green Zone setting is kept, for a round resumed after a relaunch.
    static let greenZoneKey = "greenZone"

    /// The last Green Zone setting the phone sent, in meters. The default until the phone says.
    static var greenZone: Double {
        UserDefaults.standard.object(forKey: greenZoneKey) as? Double ?? HoleShape.chipZoneMargin
    }

    /// Where the phone's Watch question timeout setting is kept, for a round resumed after a relaunch.
    static let questionTimeoutKey = "questionTimeout"

    /// The last Watch question timeout the phone sent, in seconds. The default until the phone says.
    static var questionTimeout: TimeInterval {
        // Read as a number: a UI test's launch argument is text
        UserDefaults.standard.object(forKey: questionTimeoutKey) == nil
            ? RoundSettingsMessage.defaultQuestionTimeout : UserDefaults.standard.double(forKey: questionTimeoutKey)
    }

    /// Where the player's bag is kept, as the phone sent it.
    static let bagKey = "golfBag"

    /// The last bag the phone sent, for the club pane and the club guess. Empty before any.
    static var bag: GolfBag {
        let sent = UserDefaults.standard.data(forKey: bagKey).flatMap { try? JSONDecoder().decode([BagClub].self, from: $0) }
        return GolfBag(sent ?? [])
    }

    init(sync: SyncService, rounds: RoundStore, streams: StreamStore) {
        self.sync = sync
        self.rounds = rounds
        self.streams = streams
        sender = StreamSender(sync: sync, rounds: rounds, streams: streams)
        snapshots = SnapshotSync(sync: sync, rounds: rounds, sendsStrokes: false)

        sync.handler = { [weak self] message in self?.handle(message) }
        rounds.addListener { [weak self] event in self?.roundChanged(event) }
        sync.onReachabilityChange { [weak self] in self?.reachabilityChanged() }
        sender.onStreamDeleted = { [weak self] roundID in
            self?.pruneFinishedRounds()
            self?.onStreamComplete?(roundID)
        }
        pruneFinishedRounds()
    }

    /// Sends changes made on the watch to the phone. Strokes change only on the phone.
    private func roundChanged(_ event: RoundEvent) {
        switch event {
        case .pinsChanged(let round): snapshots.sendPins(round)
        case .strokesChanged, .roundsChanged, .roundDeleted: break
        }
    }

    // MARK: - Recording

    /// Stores GPS fixes for the active round and sends them.
    func record(_ locations: [CLLocation]) {
        guard let round = rounds.activeRound else {
            Log.location.error("Dropped \(locations.count) fixes: no active round")
            return
        }
        streams.append(locations.map { .fix(TrackPoint(location: $0)) }, roundID: round.id)
        sender.pump()
    }

    func record(_ swing: StrokeSuggestion) {
        guard let round = rounds.activeRound else {
            Log.swings.error("Dropped a swing: no active round")
            return
        }
        streams.append([.swing(swing)], roundID: round.id)
        sender.pump()
    }

    func record(_ contact: ContactEvent) {
        guard let round = rounds.activeRound else {
            Log.contacts.error("Dropped a contact: no active round")
            return
        }
        streams.append([.contact(contact)], roundID: round.id)
        sender.pump()
    }

    /// Stores a workout or sensor event for the active round, or keeps it for the next round.
    func record(_ event: StreamEvent) {
        guard let round = rounds.activeRound else {
            pendingEvents.append(event)
            if pendingEvents.count > Self.pendingEventLimit {
                pendingEvents.removeFirst(pendingEvents.count - Self.pendingEventLimit)
            }
            return
        }
        streams.append([.event(event)], roundID: round.id)
        sender.pump()
    }

    // MARK: - Strokes

    /// Adds a stroke the player confirmed on the watch to the active round. The watch's copy has
    /// it at once; the phone, which owns the strokes, gets it now or when it is next in reach.
    func addStroke(_ stroke: Stroke, holeIndex: Int) {
        change(.add(stroke: stroke, holeIndex: holeIndex))
    }

    /// Sets the club of a stroke the watch added, in the active round.
    func setStrokeClub(strokeID: UUID, club: Club) {
        change(.setClub(strokeID: strokeID, clubID: club.id))
    }

    private func change(_ change: StrokeChange.Change) {
        guard let round = rounds.activeRound else {
            Log.rounds.error("Dropped a stroke change: no active round")
            return
        }
        rounds.addWatchChange(change, roundID: round.id)
        sendStrokeChanges(round.id, queues: true)
    }

    /// Sends every stroke change the phone has not said it applied. Queued too when a change is
    /// new, so it arrives even if either app quits first.
    private func sendStrokeChanges(_ roundID: UUID, queues: Bool) {
        guard let round = rounds.round(roundID), !round.pendingWatchChanges.isEmpty else { return }
        let message = SyncMessage.strokeChanges(StrokeChanges(roundID: roundID, changes: round.pendingWatchChanges))
        sync.send(message, reply: { [weak self] reply in
            if case .strokes(let strokes) = reply {
                self?.snapshots.apply(strokes)
            }
        })
        if queues {
            sync.queue(message)
        }
    }

    // MARK: - End

    /// The user ended the round on the watch, or the end round prompt did. Records after an end
    /// time in the past are dropped. The watch is done right away; the phone is told the last
    /// record so it knows when the stream is complete.
    func endRound(at date: Date = Date()) {
        guard let round = rounds.activeRound else { return }
        Log.rounds.notice("Round \(round.id) ended on the watch")
        streams.truncate(round.id, after: date)
        end(round.id, at: date)
        sendEndRound(round.id)
        if let end = endRoundMessage(round.id) {
            sync.queue(.endRound(end))
        }
    }

    private func end(_ roundID: UUID, at date: Date) {
        guard let round = rounds.round(roundID) else { return }
        let lastSeq = sender.end(of: round) - 1
        rounds.update(roundID) { round in
            round.lastSeq = lastSeq >= 0 ? lastSeq : nil
            round.end(at: date)
        }
        sender.deleteIfComplete(roundID)
    }

    private func endRoundMessage(_ roundID: UUID) -> EndRound? {
        guard let round = rounds.round(roundID), round.status == .ended, let endedAt = round.endedAt else { return nil }
        return EndRound(roundID: roundID, endedAt: endedAt, lastSeq: round.lastSeq)
    }

    private func sendEndRound(_ roundID: UUID) {
        guard let end = endRoundMessage(roundID), rounds.round(roundID)?.endConfirmed == false else { return }
        sync.send(.endRound(end), reply: { [weak self] reply in
            if case .endAck(let ack) = reply {
                self?.rounds.update(ack.roundID) { $0.endConfirmed = true }
                self?.pruneFinishedRounds()
            }
        })
    }

    /// The ended round the phone does not have all of yet: its end is not confirmed, or part of
    /// its stream is still on the watch. The newest, when there are several.
    var unsentRound: Round? {
        // Read so views update: the stream's counts are not observed, and a round's own fields may not be
        _ = streams.revision
        _ = rounds.revision
        return rounds.rounds
            .filter { $0.status == .ended && (!$0.endConfirmed || streams.hasStream(for: $0.id)) }
            .max { $0.date < $1.date }
    }

    // MARK: - Receive

    private func handle(_ message: SyncMessage) -> SyncMessage? {
        switch message {
        case .startRound(let start):
            return startRound(start)
        case .cancelRound(let cancel):
            Log.rounds.notice("Round \(cancel.roundID) cancelled by the phone")
            rounds.deleteRound(cancel.roundID)
            streams.delete(cancel.roundID)
            onRoundDeleted?(cancel.roundID)
            return nil
        case .roundDeleted(let deleted):
            Log.rounds.notice("Round \(deleted.roundID) deleted on the phone")
            onRoundDeleted?(deleted.roundID)
            return nil
        case .endRequest(let request):
            return .endAck(endRequested(request))
        case .endAck(let ack):
            rounds.update(ack.roundID) { $0.endConfirmed = true }
            pruneFinishedRounds()
            return nil
        case .streamAck(let ack):
            sender.handle(ack)
            return nil
        case .pins(let pins):
            snapshots.apply(pins)
            return nil
        case .strokes(let strokes):
            snapshots.apply(strokes)
            return nil
        case .context(let context):
            snapshots.apply(context)
            if let settings = context.settings {
                apply(settings)
            }
            return nil
        case .settings(let settings):
            apply(settings)
            return nil
        case .phoneSettings(let settings):
            Log.sync.notice("Putt Data Sharing settings: consent \(settings.consentVersion.map(String.init) ?? "none")")
            UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: Self.phoneSettingsKey)
            onPhoneSettings?(settings)
            return nil
        case .sendLog:
            onSendLog?()
            return nil
        case .startRoundAck, .startRoundRefused, .startRoundChecking, .endRound, .streamBatch, .chunk, .puttSession,
             .strokeChanges:
            return nil
        }
    }

    /// Takes the round the phone started once the pre-round checks pass, or refuses it while
    /// the phone app is another version or the checks failed. While the checks run, the reply
    /// says so, and the ack or refusal follows as its own message. A failed check runs again on
    /// the next start, which is the phone's Retry. A repeat of the same start for a round
    /// already recording just confirms again.
    private func startRound(_ start: StartRound) -> SyncMessage? {
        guard start.version == version else {
            Log.rounds.error("Round \(start.roundID) refused: the phone app is version \(start.version), this watch app \(self.version)")
            return .startRoundRefused(StartRoundRefused(roundID: start.roundID, reason: .versionMismatch(watchVersion: version)))
        }
        if rounds.round(start.roundID)?.isActive != true {
            switch preRoundCheck(start.roundID) {
            case .passed:
                break
            case .running:
                checkingStarts[start.roundID] = start
                return .startRoundChecking(StartRoundChecking(roundID: start.roundID))
            case .notRun, .failed:
                Log.rounds.notice("Round \(start.roundID): running the pre-round checks")
                checkingStarts[start.roundID] = start
                runPreRoundChecks(start.roundID)
                // Checks that end at once have already answered
                guard checkingStarts[start.roundID] != nil else { return nil }
                return .startRoundChecking(StartRoundChecking(roundID: start.roundID))
            }
        }
        return beginRound(start)
    }

    /// The pre-round checks for a round ended: the round starts and the phone hears the ack, or
    /// the phone hears why it was refused.
    func preRoundChecksFinished(_ roundID: UUID) {
        guard let start = checkingStarts.removeValue(forKey: roundID) else { return }
        switch preRoundCheck(roundID) {
        case .passed:
            _ = beginRound(start)
        case .failed(let reason):
            Log.rounds.error("Round \(roundID) refused: the pre-round checks failed")
            sync.send(.startRoundRefused(StartRoundRefused(roundID: roundID, reason: reason)))
        case .notRun, .running:
            checkingStarts[roundID] = start
        }
    }

    /// Starts recording the round, and confirms it to the phone.
    private func beginRound(_ start: StartRound) -> SyncMessage? {

        let selection: CourseSelection
        do {
            selection = try JSONDecoder().decode(CourseSelection.self, from: start.course.gzipDecompressed())
        } catch {
            Log.sync.error("Could not decode the course for round \(start.roundID): \(String(describing: error))")
            return nil
        }

        Log.rounds.notice("Round \(start.roundID) started by the phone")
        store(start.settings)

        // Another round still recording ends the usual way first
        if let other = rounds.activeRound, other.id != start.roundID {
            end(other.id, at: Date())
            sendEndRound(other.id)
            if let end = endRoundMessage(other.id) {
                sync.queue(.endRound(end))
            }
        }

        if rounds.round(start.roundID) == nil {
            rounds.startRound(id: start.roundID, date: start.date, courseSelection: selection)
            rounds.update(start.roundID) { $0.pins = start.pins }
        } else {
            rounds.update(start.roundID) { round in
                round.status = .active
                round.endedAt = nil
                round.lastSeq = nil
                round.endConfirmed = false
                round.mergePins(start.pins)
            }
        }
        // A stream still on the watch keeps its own base; the phone holds only part of it
        if !streams.hasStream(for: start.roundID) {
            rounds.update(start.roundID) { $0.streamBase = start.streamBase }
        }
        // The workout start that came before the round, and anything else recent
        let recent = pendingEvents.filter { Date().timeIntervalSince($0.timestamp) <= Self.pendingEventAge }
        pendingEvents = []
        if !recent.isEmpty {
            streams.append(recent.map { .event($0) }, roundID: start.roundID)
        }
        rounds.applyStrokes(start.strokes)
        sender.pump()
        // The reply can be lost, and the watch can't send a reply again. The confirmation
        // also goes as its own message, so the phone hears either way.
        let ack = StartRoundAck(roundID: start.roundID)
        sync.send(.startRoundAck(ack))
        return .startRoundAck(ack)
    }

    /// Keeps the phone's settings, which outlive the round for rounds resumed before the next start.
    private func store(_ settings: RoundSettingsMessage) {
        UserDefaults.standard.set(settings.developerMode, forKey: Self.developerModeKey)
        UserDefaults.standard.set(settings.greenZone, forKey: Self.greenZoneKey)
        UserDefaults.standard.set(settings.questionTimeout, forKey: Self.questionTimeoutKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(settings.bag), forKey: Self.bagKey)
    }

    /// Settings sent mid-round. Ignored for any round but the active one.
    private func apply(_ settings: RoundSettingsMessage) {
        guard rounds.activeRound?.id == settings.roundID else { return }
        Log.rounds.notice("Settings for round \(settings.roundID): Developer Mode \(settings.developerMode), green zone \(settings.greenZone) m, question timeout \(settings.questionTimeout) s, \(settings.bag.count) clubs")
        store(settings)
        onSettings?(settings)
    }

    /// The phone ended the round. Records after its end time are dropped, and the reply
    /// gives the last record so the phone knows when it has everything.
    private func endRequested(_ request: EndRequest) -> EndAck {
        guard let round = rounds.round(request.roundID) else {
            Log.rounds.notice("End request for unknown round \(request.roundID)")
            return EndAck(roundID: request.roundID, lastSeq: nil)
        }
        if round.isActive {
            Log.rounds.notice("Round \(round.id) ended by the phone")
            streams.truncate(round.id, after: request.endedAt)
            end(round.id, at: request.endedAt)
            // The request may have come through the queue, which has no reply. The queued
            // copy of the end tells the phone the last record either way.
            if let end = endRoundMessage(round.id) {
                sync.queue(.endRound(end))
            }
        }
        rounds.update(round.id) { $0.endConfirmed = true }
        let lastSeq = rounds.round(round.id)?.lastSeq
        pruneFinishedRounds()
        return EndAck(roundID: round.id, lastSeq: lastSeq)
    }

    /// Rounds the phone has fully are kept this long, so late repeats of the end still get
    /// the real last record.
    static let finishedRoundKeepTime: TimeInterval = 24 * 60 * 60

    /// Deletes rounds the phone has fully: ended a day ago, end confirmed, and stream sent
    /// and deleted. Each round holds its whole course, so the watch must not keep them round
    /// after round. A resume on the phone sends the round again.
    func pruneFinishedRounds(now: Date = Date()) {
        for round in rounds.rounds where round.status == .ended && round.endConfirmed
            && (round.endedAt.map { now.timeIntervalSince($0) > Self.finishedRoundKeepTime } ?? true)
            && !streams.hasStream(for: round.id) {
            rounds.deleteRound(round.id)
        }
    }

    // MARK: - Reachability

    private func reachabilityChanged() {
        guard sync.transport.isReachable else { return }
        for round in rounds.rounds where round.status == .ended && !round.endConfirmed {
            sendEndRound(round.id)
        }
        // The queued copies may still be on their way: the phone applies each change once
        for round in rounds.rounds where !round.pendingWatchChanges.isEmpty {
            sendStrokeChanges(round.id, queues: false)
        }
        sender.pump()
    }
}
