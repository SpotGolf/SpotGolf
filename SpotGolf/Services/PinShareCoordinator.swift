import Foundation
import Observation
import os

/// Shares the active round's pins with other golfers on the same course. Only one round is
/// active at a time. When a round starts or resumes, whether it
/// shares pins is decided once: only with an iCloud account and "Share Pin Locations" on. A
/// sharing round fetches the day's shared pins then, and again each time the display moves past
/// the furthest hole shown, the end of a hole, and uploads the pins the player sets on either
/// device from then on, never ones set while the round was not sharing. A failed fetch or upload
/// is only logged, not tried again. See plans/2026-10-06-shared-pins.md.
///
/// A sharing round also holds a subscription for its course and day, so a pin another golfer
/// saves is pushed to the phone, which then fetches. See plans/2026-11-28-pin-push.md.
@MainActor
@Observable
final class PinShareCoordinator {
    private let rounds: RoundStore
    private let sharing: PinSharing
    private let sharesPins: () -> Bool
    private let now: () -> Date
    private var checkScheduled = false

    /// The active round, as of the last check. Nil with no active round.
    private var roundID: UUID?
    /// The furthest hole the active round has shown.
    private var furthestHole = 0
    /// When the active round started sharing. Nil for a round that does not share, and while
    /// the iCloud account is checked.
    private var sharingSince: Date?
    /// Per hole of the active round, the time of the set pin last uploaded.
    private var uploads: [Int: Date] = [:]

    /// The push subscription the phone holds.
    private enum Subscription: Equatable {
        /// Not known yet: no change to it has succeeded since launch, and one may be left from
        /// before.
        case unknown
        case none
        case on(courseID: UUID, courseDate: String)
    }
    private var subscription = Subscription.unknown
    /// True while a round's sharing is being decided, when the subscription it needs is not
    /// known yet.
    private var isDeciding = false

    init(rounds: RoundStore, sharing: PinSharing, sharesPins: @escaping () -> Bool, now: @escaping () -> Date = Date.init) {
        self.rounds = rounds
        self.sharing = sharing
        self.sharesPins = sharesPins
        self.now = now
        // Changes from both devices: a round started, the display hole moved, a pin set
        rounds.addListener { [weak self] event in
            if case .roundsChanged = event { self?.scheduleCheck() }
        }
        // Rounds already active at launch
        scheduleCheck()
    }

    /// Several changes in a row are checked once, after the last of them.
    private func scheduleCheck() {
        guard !checkScheduled else { return }
        checkScheduled = true
        Task { [weak self] in
            guard let self else { return }
            checkScheduled = false
            await check()
        }
    }

    /// Starts sharing for a round that just started or resumed, fetches at the end of a hole,
    /// uploads new pins, and keeps the push subscription in step. Returns once all of it is done.
    func check() async {
        guard let round = rounds.activeRound else {
            // A round that ends and resumes starts over
            roundID = nil
            sharingSince = nil
            await updateSubscription()
            return
        }
        let shown = round.displayHoleIndex
        if round.id != roundID {
            roundID = round.id
            furthestHole = shown
            sharingSince = nil
            uploads = [:]
            isDeciding = true
            await decideSharing(round.id)
            isDeciding = false
        } else if shown > furthestHole {
            furthestHole = shown
            await fetch(round.id)
        }
        if let round = rounds.round(round.id) {
            await upload(round)
        }
        await updateSubscription()
    }

    /// A pin on the course was saved: the push of the subscription arrived.
    func pushed() async {
        guard let roundID else { return }
        await fetch(roundID)
    }

    /// Decides once whether a round that just started or resumed shares pins, and fetches if it does.
    private func decideSharing(_ roundID: UUID) async {
        let switchedOn = sharesPins()
        let startedAt = now()
        let shares = switchedOn ? await sharing.isAccountAvailable() : false
        Log.pins.notice("Round \(roundID) \(shares ? "shares" : "does not share") pins")
        // The round may have ended while the account was checked
        guard shares, roundID == self.roundID else { return }
        sharingSince = startedAt
        await fetch(roundID)
    }

    // MARK: - Fetch

    private func fetch(_ roundID: UUID) async {
        guard sharingSince != nil, roundID == self.roundID, let round = rounds.round(roundID) else { return }
        do {
            let shared = try await sharing.fetch(courseID: round.course.id, courseDate: SharedPin.courseDate(for: now()))
            if let round = rounds.round(roundID) {
                rounds.addSharedPins(round.pins(from: shared), roundID: roundID)
            }
        } catch {
            Log.pins.error("Could not fetch shared pins: \(String(describing: error))")
        }
    }

    // MARK: - Subscription

    /// Subscribes while the active round shares pins, for its course and today, and unsubscribes
    /// otherwise. A failed change is tried again at the next check.
    private func updateSubscription() async {
        guard !isDeciding else { return }
        var wanted = Subscription.none
        if sharingSince != nil, let round = rounds.activeRound, round.id == roundID {
            wanted = .on(courseID: round.course.id, courseDate: SharedPin.courseDate(for: now()))
        }
        guard wanted != subscription else { return }
        // Set first, so a check that runs meanwhile does not make the same change
        subscription = wanted
        do {
            if case .on(let courseID, let courseDate) = wanted {
                try await sharing.subscribe(courseID: courseID, courseDate: courseDate)
            } else {
                try await sharing.unsubscribe()
            }
        } catch {
            Log.pins.error("Could not change the pin subscription: \(String(describing: error))")
            subscription = .unknown
        }
    }

    // MARK: - Upload

    private func upload(_ round: Round) async {
        guard let since = sharingSince, round.id == roundID else { return }
        for (index, pin) in round.pins.enumerated() {
            guard let pin, pin.source == .set, pin.setAt >= since, uploads[index] != pin.setAt,
                  let shared = round.sharedPin(for: pin, holeIndex: index) else { continue }
            uploads[index] = pin.setAt
            do {
                try await sharing.upload(shared)
            } catch {
                // The pin stays on this phone and its watch
                Log.pins.error("Could not upload a pin: \(String(describing: error))")
            }
        }
    }
}
