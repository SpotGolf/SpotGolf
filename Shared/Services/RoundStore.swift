import Foundation
import Observation
import os
import CoreLocation
import CourseDataSwift
import SwiftData

/// A change to the rounds, passed to every listener while the change is made.
enum RoundEvent {
    /// Any change to `rounds`, from either device.
    case roundsChanged
    /// A pin set on this device.
    case pinsChanged(Round)
    /// A stroke change made on this device.
    case strokesChanged(Round)
    /// A round deleted on this device, by the user, a canceled start or iCloud.
    case roundDeleted(UUID)
}

/// Holds every round and saves it with SwiftData. Every change to a round goes through here.
/// Changes made on this device are reported to listeners as `RoundEvent`s so they can be sent
/// to the other device; changes applied from the other device are only reported as
/// `roundsChanged`.
@MainActor
@Observable
class RoundStore {
    /// Every round, newest first.
    private(set) var rounds: [Round] = []

    /// Adds 1 on every change to any round, so views can react to changes inside a round.
    private(set) var revision = 0

    @ObservationIgnored private let context: ModelContext

    // Run in the order added, during the change, so messages to the other device keep its order
    @ObservationIgnored private var listeners: [(RoundEvent) -> Void] = []

    init(context: ModelContext) {
        self.context = context
        load()
    }

    /// Adds a listener for every later change. Listeners stay for the store's life.
    func addListener(_ listener: @escaping (RoundEvent) -> Void) {
        listeners.append(listener)
    }

    private func report(_ event: RoundEvent) {
        for listener in listeners {
            listener(event)
        }
    }

    /// The round being recorded.
    var activeRound: Round? {
        rounds.first(where: \.isActive)
    }

    /// The round that has not ended yet: starting, active, or ending.
    var currentRound: Round? {
        rounds.first(where: \.isInProgress)
    }

    func round(_ id: UUID) -> Round? {
        rounds.first(where: { $0.id == id })
    }

    /// Changes a round and saves. Does nothing for an unknown round.
    func update(_ id: UUID, _ change: (Round) -> Void) {
        guard let round = round(id) else { return }
        change(round)
        changed(round)
    }

    // MARK: - Rounds

    /// Adds a new round. An existing round with the same ID is returned unchanged.
    @discardableResult
    func startRound(id: UUID = UUID(), date: Date = Date(), courseSelection: CourseSelection,
                    status: RoundStatus = .active) -> Round {
        if let existing = round(id) { return existing }
        let round = Round(id: id, date: date, status: status, courseSelection: courseSelection)
        add(round)
        return round
    }

    /// Adds a round made elsewhere, such as one read from an export.
    func add(_ round: Round) {
        guard self.round(round.id) == nil else { return }
        context.insert(round)
        // Newest first: a round from an export or iCloud can be older than the others
        rounds.insert(round, at: rounds.firstIndex { $0.date < round.date } ?? rounds.count)
        changed()
    }

    /// Changes a round to match its copy from iCloud. Unlike `update`, it keeps the
    /// `changedAt` the change sets, since the change was not made on this phone.
    func replace(_ id: UUID, _ change: (Round) -> Void) {
        guard let round = round(id) else { return }
        change(round)
        changed()
    }

    func deleteRound(_ id: UUID) {
        guard let round = round(id) else { return }
        context.delete(round)
        rounds.removeAll { $0.id == id }
        changed()
        report(.roundDeleted(id))
    }

    // MARK: - Tee

    /// Picks another of the course's tees for a round, during it or after. The tee is only shown,
    /// with its yards, so nothing else about the round changes. Does nothing for a tee the course
    /// does not have, or the tee already picked.
    func setTee(_ tee: String, roundID: UUID) {
        guard let round = round(roundID), round.courseSelection.teeName != tee,
              round.courseSelection.teeNames.contains(tee) else { return }
        round.courseSelection = round.courseSelection.with(tee: tee)
        changed(round)
    }

    // MARK: - Display hole and playing hole

    /// Phone: shows a hole. The active round when `roundID` is nil. `holds` is for a hole the
    /// user picked; see `Round.setDisplayHole`. Never sent to the watch.
    func setDisplayHole(_ index: Int, roundID: UUID? = nil, at date: Date = Date(), holds: Bool = false) {
        guard let id = roundID ?? activeRound?.id, let round = round(id),
              round.setDisplayHole(index, at: date, holds: holds) else { return }
        changed(round)
    }

    /// Phone: keeps the display hole from moving on by itself for a while, as the user edits a spot.
    func holdDisplayHole(roundID: UUID, at date: Date = Date()) {
        guard let round = round(roundID), round.holdDisplayHole(at: date) else { return }
        changed(round)
    }

    /// Watch: puts the player on a hole from `date` on, which is kept with the change. The active
    /// round when `roundID` is nil. Never sent to the phone.
    func setPlayingHole(_ index: Int, roundID: UUID? = nil, at date: Date = Date()) {
        guard let id = roundID ?? activeRound?.id, let round = round(id),
              round.setPlayingHole(index, at: date) else { return }
        changed(round)
    }

    // MARK: - Pins

    /// Sets the pin on a hole, in the active round when `roundID` is nil. Does nothing when the
    /// point is not on that hole's green.
    func setPin(_ coordinate: CLLocationCoordinate2D, holeIndex: Int, roundID: UUID? = nil, at date: Date = Date()) {
        guard let id = roundID ?? activeRound?.id, let round = round(id),
              round.setPin(coordinate, onHole: holeIndex, at: date) else { return }
        changed(round)
        report(.pinsChanged(round))
    }

    /// Gives every hole with a green and no pin a pin at the green's center, when a round starts
    /// or resumes. Reported like a pin set here, so the other device gets them too.
    func addCenterPins(roundID: UUID) {
        changePins(roundID) { $0.addCenterPins() }
    }

    /// Adds other golfers' pins, by the merge rules. Reported like a pin set here, so the other
    /// device gets them too.
    func addSharedPins(_ pins: [PinLocation?], roundID: UUID) {
        changePins(roundID) { $0.mergePins(pins) }
    }

    private func changePins(_ roundID: UUID, _ change: (Round) -> Bool) {
        guard let round = round(roundID), change(round) else { return }
        changed(round)
        report(.pinsChanged(round))
    }

    /// Takes the other device's pins that replace this one's. Returns true if any changed.
    @discardableResult
    func mergePins(_ pins: [PinLocation?], roundID: UUID) -> Bool {
        guard let round = round(roundID), round.mergePins(pins) else { return false }
        changed(round)
        return true
    }

    // MARK: - Strokes

    /// Adds a stroke. When its `hitAt` is known, a hole's first stroke starts the hole in the
    /// timeline, and an earlier one added later moves the start back.
    func addStroke(to roundID: UUID, holeIndex: Int, stroke: Stroke) {
        var added = false
        changeStrokes(roundID) { round in
            guard !round.hasStroke(id: stroke.id) else { return false }
            round.addStroke(stroke, toHoleIndex: holeIndex)
            added = true
            return true
        }
        guard added, let hitAt = stroke.hitAt, let round = round(roundID),
              round.strokeHit(onHole: holeIndex, at: hitAt) else { return }
        changed(round)
    }

    /// Moves a stroke. A manual stroke was hit where it is now, so `estimatedTime` works out its
    /// time again, from the GPS, and its hole's start follows it both ways. A stroke from a
    /// suggestion keeps the suggestion's time, so its hole's start stays.
    func moveStroke(_ stroke: Stroke, to coordinate: CLLocationCoordinate2D, in roundID: UUID,
                    estimatedTime: (Stroke) -> Date? = { _ in nil }) {
        guard let round = round(roundID), let holeIndex = round.holeIndex(containing: stroke.id),
              let existing = round.holes[holeIndex].strokes.first(where: { $0.id == stroke.id }) else { return }
        var moved = Stroke(id: existing.id, coordinate: coordinate, penaltyStrokes: existing.penaltyStrokes,
                           quality: existing.quality, club: existing.club, origin: existing.origin, hitAt: existing.hitAt)
        if moved.origin == .manual {
            moved.hitAt = estimatedTime(moved)
        }
        let replacement = moved
        changeStroke(stroke.id, in: roundID) { $0 = replacement }
        guard replacement.origin == .manual else { return }
        let movedBack = replacement.hitAt.map { round.strokeHit(onHole: holeIndex, at: $0) } ?? false
        let restarted = round.restartHole(holeIndex) { $0.hitAt ?? estimatedTime($0) }
        if movedBack || restarted {
            changed(round)
        }
    }

    /// Sets the stroke's penalty strokes, kept between 0 and `Stroke.maxPenaltyStrokes`.
    func setPenaltyStrokes(_ count: Int, strokeID: UUID, in roundID: UUID) {
        changeStroke(strokeID, in: roundID) { $0.penaltyStrokes = Stroke.clamped(penaltyStrokes: count) }
    }

    func setShotQuality(_ quality: ShotQuality, strokeID: UUID, in roundID: UUID) {
        changeStroke(strokeID, in: roundID) { $0.quality = quality }
    }

    func setStrokeClub(strokeID: UUID, club: Club?, in roundID: UUID) {
        changeStroke(strokeID, in: roundID) { $0.clubID = club?.id }
    }

    func reorderStroke(_ stroke: Stroke, to newIndex: Int, in roundID: UUID) {
        changeStrokes(roundID) { round in
            guard let holeIndex = round.holeIndex(containing: stroke.id),
                  let strokeIndex = round.holes[holeIndex].strokes.firstIndex(where: { $0.id == stroke.id }) else { return false }
            let clamped = min(max(newIndex, 0), round.holes[holeIndex].strokes.count - 1)
            guard clamped != strokeIndex else { return false }
            let removed = round.holes[holeIndex].strokes.remove(at: strokeIndex)
            round.holes[holeIndex].strokes.insert(removed, at: clamped)
            return true
        }
    }

    /// Removes a stroke. Its hole's start follows the strokes left (see `Round.restartHole`), and
    /// `estimatedTime` works out the time of a manual stroke that has none, from the GPS. A stroke
    /// from a suggestion shows the suggestion again.
    func removeStroke(_ stroke: Stroke, from roundID: UUID, estimatedTime: (Stroke) -> Date? = { _ in nil }) {
        var removedFrom: Int?
        changeStrokes(roundID) { round in
            guard let holeIndex = round.holeIndex(containing: stroke.id) else { return false }
            round.holes[holeIndex].strokes.removeAll { $0.id == stroke.id }
            removedFrom = holeIndex
            return true
        }
        guard let removedFrom, let round = round(roundID),
              round.restartHole(removedFrom, hitTime: { $0.hitAt ?? estimatedTime($0) }) else { return }
        changed(round)
    }

    /// Applies the phone's strokes on the watch when the snapshot is newer than the last one
    /// applied, or says the phone has applied a stroke change the watch still keeps. The changes
    /// the phone has not applied yet stay kept, and are made again on top of the snapshot: it is
    /// from before them. So a stroke the player just added on the watch does not vanish, and a
    /// stroke deleted on the phone after it was applied stays deleted.
    @discardableResult
    func applyStrokes(_ snapshot: StrokesSnapshot) -> Bool {
        guard let round = round(snapshot.roundID), snapshot.version >= round.strokesVersion else { return false }
        let applied = snapshot.appliedWatchChange
        guard snapshot.version > round.strokesVersion
                || round.pendingWatchChanges.contains(where: { $0.number <= applied }) else { return false }
        var holes = snapshot.holes.map { RoundHole(strokes: $0) }
        if holes.isEmpty {
            holes = [RoundHole()]
        }
        round.holes = holes
        round.pendingWatchChanges.removeAll { $0.number <= applied }
        for change in round.pendingWatchChanges {
            round.apply(change.change)
        }
        // A watch that got the round again, after deleting it, counts on from the phone's number
        round.watchChangeNumber = max(round.watchChangeNumber, applied)
        round.updateStats()
        round.strokesVersion = snapshot.version
        changed(round)
        return true
    }

    // MARK: - Strokes changed on the watch

    /// Watch: makes a stroke change on the watch's copy of the round at once, and keeps it,
    /// numbered, until a snapshot says the phone has applied it. Returns false without the round.
    @discardableResult
    func addWatchChange(_ change: StrokeChange.Change, roundID: UUID) -> Bool {
        guard let round = round(roundID) else { return false }
        round.watchChangeNumber += 1
        round.pendingWatchChanges.append(StrokeChange(number: round.watchChangeNumber, change: change))
        round.apply(change)
        round.updateStats()
        changed(round)
        return true
    }

    /// Phone: applies the watch's stroke changes numbered after the last one applied, in order.
    /// A stroke whose suggestion is a stroke already is not added again: the user took the
    /// suggestion on the phone first. Returns true when any change was new, whether or not it
    /// changed a stroke.
    @discardableResult
    func applyWatchChanges(_ changes: [StrokeChange], roundID: UUID) -> Bool {
        guard let round = round(roundID) else { return false }
        var isNew = false
        for change in changes.sorted(by: { $0.number < $1.number }) where change.number > round.watchChangeNumber {
            // Set first, so the snapshot the change sends says it is applied
            round.watchChangeNumber = change.number
            isNew = true
            switch change.change {
            case .add(let stroke, let holeIndex):
                if case .suggestion(let id) = stroke.origin, round.takenSuggestionIDs.contains(id) { continue }
                addStroke(to: roundID, holeIndex: holeIndex, stroke: stroke)
            case .setClub(let strokeID, let clubID):
                guard let club = Club.named(clubID) else { continue }
                setStrokeClub(strokeID: strokeID, club: club, in: roundID)
            }
        }
        if isNew {
            changed(round)
        }
        return isNew
    }

    private func changeStroke(_ strokeID: UUID, in roundID: UUID, _ change: @escaping (inout Stroke) -> Void) {
        changeStrokes(roundID) { round in
            guard let holeIndex = round.holeIndex(containing: strokeID),
                  let strokeIndex = round.holes[holeIndex].strokes.firstIndex(where: { $0.id == strokeID }) else { return false }
            change(&round.holes[holeIndex].strokes[strokeIndex])
            return true
        }
    }

    /// Every stroke change adds 1 to the round's strokes version, so the watch can tell newer from
    /// older, and saves the holes' stats again.
    private func changeStrokes(_ roundID: UUID, _ change: (Round) -> Bool) {
        guard let round = round(roundID), change(round) else { return }
        round.updateStats()
        round.strokesVersion += 1
        changed(round)
        report(.strokesChanged(round))
    }

    // MARK: - Saving

    private func load() {
        let newestFirst = FetchDescriptor<Round>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        do {
            rounds = try context.fetch(newestFirst)
            // Rounds saved before stats were get them once
            let missing = rounds.filter(\.needsStats)
            missing.forEach { $0.updateStats() }
            if !missing.isEmpty {
                try context.save()
            }
        } catch {
            Log.storage.error("Could not load rounds: \(String(describing: error))")
        }
    }

    /// Saves, and tells views and listeners that a round changed. `round`, when given, is the
    /// round changed on this phone, which takes the time as its `changedAt`.
    private func changed(_ round: Round? = nil) {
        round?.changedAt = Date()
        do {
            try context.save()
        } catch {
            Log.storage.error("Could not save rounds: \(String(describing: error))")
        }
        revision += 1
        report(.roundsChanged)
    }
}
