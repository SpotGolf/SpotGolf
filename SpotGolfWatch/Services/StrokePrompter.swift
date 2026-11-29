import CoreLocation
import CourseDataSwift
import Foundation

/// Asks the player, on the watch, to turn stroke suggestions into strokes: a full swing made
/// while standing still (a shot), or a putt the watch heard. It holds which suggestions the
/// watch still has to ask about, when it asks, what is on the pane, and what each answer leaves
/// behind. It shows and plays nothing itself: `WatchServices` feeds it swings, contacts, fixes
/// and screen wakes, and acts on what it returns. Times are the clock's, passed in as `now`.
/// See plans/2026-11-19-watch-stroke-prompts.md for the rules, by number.
struct StrokePrompter {
    /// After a timeout, the player is back at a suggestion's spot once this close to it (rule
    /// 16). Watch GPS drifts about this much.
    static let nearRadius: CLLocationDistance = 5
    /// Trigger 2: the player has walked this far from a suggestion. Trigger 1: the screen wakes
    /// nearer than this. So every look before the wrist tap asks: players step some meters aside
    /// after a shot, to wait for the others, and a smaller limit for the look left a gap in which
    /// nothing asked.
    static let awayRadius: CLLocationDistance = 15
    /// A pane the player has not looked at for this long closes as a timeout.
    static let unseenTimeout: TimeInterval = 30
    /// A look asks about a shot only once this long has passed since the last full swing at its
    /// spot: a look right after a practice swing is for the yardage (rule 27).
    static let lookDelay: TimeInterval = 10
    /// `StrokeFinder` gets the fixes from this long before the oldest time the watch asks about,
    /// so a stop already under way then is found whole.
    static let leadTime: TimeInterval = 2 * 60

    /// What the watch has recorded of the round. Read only when `StrokeFinder` must run.
    struct Recording {
        var points: [TrackPoint] = []
        var swings: [StrokeSuggestion] = []
        var contacts: [ContactEvent] = []
        var events: [StreamEvent] = []
    }

    /// A suggestion the watch can ask about: a shot or a putt, never a stop.
    struct Candidate: Equatable, Identifiable {
        /// Placed by `StrokeFinder`, so it has a coordinate.
        let suggestion: StrokeSuggestion
        /// The hole the watch was playing when it was hit.
        let holeIndex: Int

        var id: UUID { suggestion.id }
        var isPutt: Bool { suggestion.isContact }

        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: suggestion.latitude ?? 0, longitude: suggestion.longitude ?? 0)
        }

        /// The last full swing at a shot's spot, or when a putt was hit.
        var latestAt: Date { suggestion.latestSwingAt ?? suggestion.timestamp }
    }

    /// What the question pane asks.
    struct Question: Equatable, Identifiable {
        let candidate: Candidate
        /// The number the player sees for the stroke's hole, which is not always the hole the
        /// watch is playing now: the last putt is asked about on the walk to the next tee.
        let holeNumber: Int
        /// From the spot to the hole's pin, or to its green's center: whole yards for a shot,
        /// feet to the nearest 5 for a putt. Nil when the map has no green for the hole.
        let distance: Int?

        var id: UUID { candidate.id }

        var text: String {
            switch (candidate.isPutt, distance) {
            case (true, let feet?): String(localized: "Did you putt on hole \(holeNumber) from about \(feet) feet away?")
            case (true, nil): String(localized: "Did you putt on hole \(holeNumber)?")
            case (false, let yards?): String(localized: "Did you hit a shot on hole \(holeNumber) from about \(yards) yards away?")
            case (false, nil): String(localized: "Did you hit a shot on hole \(holeNumber)?")
            }
        }
    }

    /// What the club pane offers, after Yes to a shot.
    struct ClubChoice: Equatable {
        let strokeID: UUID
        /// Every club in the bag, the putter included: a long chip can be hit with it.
        let clubs: [Club]
        /// The club the stroke was added with.
        let guess: Club?
    }

    enum Pane: Equatable {
        case question(Question)
        case club(ClubChoice)
    }

    private enum Answer {
        case yes
        case no(at: Date)
        /// No tap. `isBack` when the player had not walked away yet, or has been within
        /// `nearRadius` of the spot since: walking away then asks again.
        case timedOut(at: Date, isBack: Bool)
    }

    /// A full swing or a contact `StrokeFinder` has not looked at since the player walked away
    /// from it, with where the player was then.
    private struct Mark {
        var coordinate: CLLocationCoordinate2D?
    }

    /// The phone's Watch question timeout setting: how long a pane stays up on a lit screen.
    var timeout = RoundSettingsMessage.defaultQuestionTimeout
    /// The phone's Green Zone setting: how far from the green's edge putts are made.
    var zoneMargin = HoleShape.chipZoneMargin

    /// The pane to show, or nil.
    private(set) var pane: Pane?
    /// The questions asked after the pane's, oldest first.
    private(set) var waiting: [Question] = []

    /// Nothing hit before this is asked about: when the round started on this watch, or when the
    /// app last launched. Answers are not saved, so after a relaunch everything before it would
    /// be asked about again.
    private let since: Date
    private var candidates: [Candidate] = []
    private var answers: [UUID: Answer] = [:]
    /// The suggestions the player answered No to, which rule 26 answers No to for them too.
    private var declined: Set<UUID> = []
    /// The suggestions whose question closed without the screen ever being lit: the wrist tap was
    /// missed. The next look asks about them, wherever the player is (rule 28).
    private var missed: Set<UUID> = []
    private var marks: [Mark] = []
    private var lastLocation: CLLocation?
    private var isAwake = false
    /// How long the pane has been up on a lit screen, before `awakeSince`.
    private var seenFor: TimeInterval = 0
    /// Since when the pane has been up on a lit screen.
    private var awakeSince: Date?
    /// Since when the pane has been up on a dark screen.
    private var unseenSince: Date?

    init(since: Date) {
        self.since = since
    }

    // MARK: - Swings and contacts

    /// Takes a swing the watch felt. Only a full swing can be a shot.
    mutating func swing(_ swing: StrokeSuggestion) {
        guard let peakG = swing.peakG, peakG >= StrokeFinder.fullSwingPeak, swing.timestamp >= since else { return }
        marks.append(Mark(coordinate: lastLocation?.coordinate))
    }

    /// Takes a contact the watch heard.
    mutating func contact(_ contact: ContactEvent) {
        guard contact.timestamp >= since else { return }
        marks.append(Mark(coordinate: lastLocation?.coordinate))
    }

    // MARK: - Triggers

    /// Takes a fix. Trigger 2: the player has walked away from a suggestion the watch still has
    /// to ask about. Returns true when the question pane came up and the wrist is to be tapped.
    ///
    /// `StrokeFinder` runs only once the player is `awayRadius` from a swing or a contact, when
    /// its stop has ended (rule 20).
    mutating func fix(_ location: CLLocation, now: Date, round: Round, recording: () -> Recording) -> Bool {
        lastLocation = location
        let here = location.coordinate
        for index in marks.indices where marks[index].coordinate == nil {
            marks[index].coordinate = here
        }
        let isBehind: (Mark) -> Bool = { mark in
            mark.coordinate.map { Self.meters(from: here, to: $0) >= Self.awayRadius } ?? false
        }
        if marks.contains(where: isBehind) {
            marks.removeAll(where: isBehind)
            refresh(round: round, recording: recording())
        }
        // Rule 16: back at the spot after a timeout, so walking away asks again
        for candidate in candidates where Self.meters(from: here, to: candidate.coordinate) <= Self.nearRadius {
            if case .timedOut(let at, false) = answers[candidate.id] {
                answers[candidate.id] = .timedOut(at: at, isBack: true)
            }
        }

        let asked = Set(waiting.map(\.id) + [paneQuestionID].compactMap { $0 })
        let leftBehind = leftBehind(at: here, round: round).filter { !asked.contains($0.id) }
        guard !leftBehind.isEmpty else { return false }
        guard pane == nil else {
            // The player is answering already: these wait their turn, with no second wrist tap
            waiting += leftBehind.map { Self.question(for: $0, round: round) }
            return false
        }
        ask(leftBehind, now: now, round: round)
        return true
    }

    /// The screen woke. Trigger 1: it woke less than `awayRadius` from a suggestion the watch still
    /// has to ask about, so the question pane comes up, with no wrist tap. It also comes up for a
    /// suggestion whose wrist tap was missed, wherever the player is, once.
    mutating func screenWoke(now: Date, round: Round, recording: () -> Recording) {
        isAwake = true
        guard pane == nil else {
            if awakeSince == nil {
                awakeSince = now
                unseenSince = nil
            }
            return
        }
        guard let here = lastLocation?.coordinate else { return }
        if !marks.isEmpty {
            refresh(round: round, recording: recording())
        }
        let taken = round.takenSuggestionIDs
        let oldest = askSince(round)
        let asked = candidates.filter { candidate in
            guard isOpen(candidate, since: oldest, taken: taken) else { return false }
            if missed.contains(candidate.id), case .timedOut = answers[candidate.id] { return true }
            return asksAtALook(candidate) && Self.meters(from: here, to: candidate.coordinate) < Self.awayRadius
                && (candidate.isPutt || now.timeIntervalSince(candidate.latestAt) >= Self.lookDelay)
        }
        // Asked once: after this look, a missed one is asked again only as rules 12 and 16 say
        missed = []
        guard !asked.isEmpty else { return }
        ask(asked, now: now, round: round)
    }

    /// The screen went dark. The pane's time stops counting until it is lit again (rule 19).
    mutating func screenSlept(now: Date) {
        isAwake = false
        guard pane != nil, let awakeSince else { return }
        seenFor += now.timeIntervalSince(awakeSince)
        self.awakeSince = nil
        unseenSince = now
    }

    /// Closes the pane when its time is up: `timeout` on a lit screen, or `unseenTimeout` on a
    /// dark one. Returns true when it closed. Called about every second while a pane is up.
    mutating func check(now: Date) -> Bool {
        guard pane != nil else { return false }
        if let awakeSince {
            guard seenFor + now.timeIntervalSince(awakeSince) >= timeout else { return false }
        } else if let unseenSince {
            guard now.timeIntervalSince(unseenSince) >= Self.unseenTimeout else { return false }
        } else {
            return false
        }
        timeOut(now: now)
        return true
    }

    // MARK: - Answers

    /// Yes. Returns the stroke to add at once and its hole, with the guessed club for a shot and
    /// the putter for a putt. A shot's club pane comes up next; after a putt, the next question.
    /// Nil when the phone turned the suggestion into a stroke while the pane was up.
    mutating func yes(now: Date, round: Round, bag: GolfBag) -> (stroke: Stroke, holeIndex: Int)? {
        guard case .question(let question) = pane else { return nil }
        // A tap means the screen is lit, whether or not the watch said so
        isAwake = true
        let candidate = question.candidate
        answers[candidate.id] = .yes
        guard !round.takenSuggestionIDs.contains(candidate.id) else {
            showNext(now: now)
            return nil
        }
        let club = candidate.isPutt
            ? bag.clubs.first { $0.kind == .putter }
            : ClubGuess.club(in: bag, round: round, holeIndex: candidate.holeIndex,
                             strokeIndex: round.suggestedStrokeIndex(hitAt: candidate.suggestion.timestamp,
                                                                     holeIndex: candidate.holeIndex),
                             at: candidate.coordinate)
        let stroke = Stroke(coordinate: candidate.coordinate, club: club, origin: .suggestion(id: candidate.id),
                            hitAt: candidate.suggestion.timestamp)
        if candidate.isPutt || bag.clubs.isEmpty {
            showNext(now: now)
        } else {
            show(.club(ClubChoice(strokeID: stroke.id, clubs: bag.clubs, guess: club)), now: now)
        }
        return (stroke, candidate.holeIndex)
    }

    /// No: only closes the pane. The suggestion is not asked about again, until a newer full
    /// swing at a shot's spot (rules 10 and 11).
    mutating func no(now: Date) {
        guard case .question(let question) = pane else { return }
        isAwake = true
        answers[question.id] = .no(at: now)
        declined.insert(question.id)
        showNext(now: now)
    }

    /// A club picked on the club pane. Returns the stroke and its new club, or nil when the
    /// guess was picked.
    mutating func pickClub(_ club: Club, now: Date) -> (strokeID: UUID, club: Club)? {
        guard case .club(let choice) = pane else { return nil }
        isAwake = true
        showNext(now: now)
        return club == choice.guess ? nil : (choice.strokeID, club)
    }

    // MARK: - Suggestions

    /// The oldest time the watch asks about: when it reached the hole before the one it is
    /// playing, so the last putt of that hole is still asked about on the walk to the next tee.
    /// Anything older is left for the phone.
    ///
    /// "The hole before" is the last other hole the watch played. Going back and forth between
    /// the two, as after a wrong tap on an arrow, keeps the whole stretch.
    func askSince(_ round: Round) -> Date {
        let changes = round.playingHoleChanges
        let current = round.playingHoleIndex
        var before: Int?
        // Back through the changes, while each is to the hole being played or the one before it
        for index in changes.indices.reversed() {
            let hole = changes[index].holeIndex
            if hole == current || hole == before { continue }
            if before == nil {
                before = hole
                continue
            }
            return max(since, changes[index + 1].changedAt)
        }
        // The round starts on hole 0
        if let first = changes.first, current != 0, before != nil, before != 0 {
            return max(since, first.changedAt)
        }
        return max(since, round.date)
    }

    /// The shots and putts hit from `since` on, oldest first, each on the hole the watch was
    /// playing when it was hit, whether or not it is a stroke already. `StrokeFinder` runs for
    /// each hole played since then, over the stops the watch was playing it in.
    static func candidates(in round: Round, recording: Recording, zoneMargin: CLLocationDistance,
                           since: Date) -> [Candidate] {
        let from = since.addingTimeInterval(-leadTime)
        let points = recording.points.filter { $0.timestamp >= from }
        let swings = recording.swings.filter { $0.timestamp >= from }
        let contacts = recording.contacts.filter { $0.timestamp >= from }
        let holes = Set([round.playingHoleIndex(at: since)]
            + round.playingHoleChanges.filter { $0.changedAt > since }.map(\.holeIndex))
        func shape(_ index: Int) -> HoleShape? {
            round.courseHole(at: index).map { HoleShape(hole: $0, course: round.course) }
        }

        var found: [Candidate] = []
        for holeIndex in holes {
            // No stop is long enough for a stop suggestion: the watch never asks about one. The
            // suggestions that are strokes already are found too: the watch does not ask about
            // them, but a softer swing at the spot of one is not the shot (rule 26). So there is
            // no limit either: the strokes of a long hole must not push its putts out
            let suggestions = StrokeFinder.suggestions(
                on: HoleShape(hole: round.courseHole(at: holeIndex), course: round.course),
                previous: shape(holeIndex - 1), next: shape(holeIndex + 1),
                points: points, swings: swings, contacts: contacts, events: recording.events,
                minStop: .infinity, zoneMargin: zoneMargin, limit: .max
            ) { stop in
                round.wasPlayingHole(holeIndex, from: stop.start, to: stop.end)
            }
            found += suggestions.compactMap { suggestion in
                guard suggestion.isSwing || suggestion.isContact, suggestion.coordinate != nil,
                      suggestion.timestamp >= since,
                      round.playingHoleIndex(at: suggestion.timestamp) == holeIndex else { return nil }
                return Candidate(suggestion: suggestion, holeIndex: holeIndex)
            }
        }
        return found.sorted { $0.suggestion.timestamp < $1.suggestion.timestamp }
    }

    /// The question for a suggestion: its hole's number and its distance to the pin.
    static func question(for candidate: Candidate, round: Round) -> Question {
        let spot = CLLocation(latitude: candidate.coordinate.latitude, longitude: candidate.coordinate.longitude)
        let distance: Int?
        if candidate.isPutt {
            // Watch GPS is good to about 16 feet, so a putt's distance is rough
            distance = DistanceCalculator.feetToPin(round, holeIndex: candidate.holeIndex, from: spot)
                .map { max(5, Int(($0 / 5).rounded()) * 5) }
        } else {
            distance = DistanceCalculator.yardsToPin(round, holeIndex: candidate.holeIndex, from: spot)
        }
        return Question(candidate: candidate, holeNumber: round.holeNumber(at: candidate.holeIndex), distance: distance)
    }

    private mutating func refresh(round: Round, recording: Recording) {
        candidates = Self.candidates(in: round, recording: recording, zoneMargin: zoneMargin, since: askSince(round))
        // Rule 26: full swings at one spot more than `StrokeFinder.sameShotWindow` apart are
        // suggestions of their own: practice swings long before the shot, or swings made while
        // waiting after it. As within the window, the strongest is the shot, so the others are
        // answered No for the player, as of the last swing of the two
        for candidate in candidates where !candidate.isPutt {
            guard let shot = candidates.first(where: { isTheShot($0, atTheSpotOf: candidate) }) else { continue }
            switch answers[candidate.id] {
            case nil, .timedOut: answers[candidate.id] = .no(at: max(shot.latestAt, candidate.latestAt))
            case .yes, .no: break
            }
        }
    }

    /// Whether `other` is a stronger shot from the spot of `candidate`, on its hole. Of two as
    /// strong, the later. Never one the player answered No to: a hard practice swing they
    /// declined must not hide a softer shot hit later.
    private func isTheShot(_ other: Candidate, atTheSpotOf candidate: Candidate) -> Bool {
        guard !other.isPutt, other.id != candidate.id, other.holeIndex == candidate.holeIndex,
              !declined.contains(other.id),
              Self.meters(from: candidate.coordinate, to: other.coordinate) <= StrokeFinder.sameShotRadius,
              let force = other.suggestion.peakG, let candidateForce = candidate.suggestion.peakG else { return false }
        return force > candidateForce
            || (force == candidateForce && other.suggestion.timestamp > candidate.suggestion.timestamp)
    }

    /// Not too old to ask about, and not a stroke already.
    private func isOpen(_ candidate: Candidate, since oldest: Date, taken: Set<UUID>) -> Bool {
        candidate.suggestion.timestamp >= oldest && !taken.contains(candidate.id)
    }

    /// Whether a look at the watch, at the spot, asks about it (rules 3, 11 and 12).
    private func asksAtALook(_ candidate: Candidate) -> Bool {
        switch answers[candidate.id] {
        case nil, .timedOut: true
        case .no(let at): !candidate.isPutt && candidate.latestAt > at
        case .yes: false
        }
    }

    /// Whether walking away from it asks about it (rules 4, 11, 16 and 17).
    private func asksOnLeaving(_ candidate: Candidate) -> Bool {
        switch answers[candidate.id] {
        case nil: true
        case .timedOut(let at, let isBack): isBack || (!candidate.isPutt && candidate.latestAt > at)
        case .no(let at): !candidate.isPutt && candidate.latestAt > at
        case .yes: false
        }
    }

    /// The suggestions the player at `here` has walked away from, oldest first. A shot: once
    /// `awayRadius` from it. A hole's putts: together, once the player is out of the green zone
    /// and `awayRadius` from each, so nothing is asked while they are still putting.
    private func leftBehind(at here: CLLocationCoordinate2D, round: Round) -> [Candidate] {
        let taken = round.takenSuggestionIDs
        let oldest = askSince(round)
        let open = candidates.filter { isOpen($0, since: oldest, taken: taken) && asksOnLeaving($0) }
        func isAway(_ candidate: Candidate) -> Bool {
            Self.meters(from: here, to: candidate.coordinate) >= Self.awayRadius
        }
        var left = open.filter { !$0.isPutt && isAway($0) }
        for (holeIndex, putts) in Dictionary(grouping: open.filter(\.isPutt), by: \.holeIndex) {
            let toGreen = HoleShape(hole: round.courseHole(at: holeIndex), course: round.course)
                .metersToGreen(Coordinate(lat: here.latitude, lon: here.longitude))
            guard toGreen.map({ $0 > zoneMargin }) ?? true, putts.allSatisfy(isAway) else { continue }
            left += putts
        }
        return left.sorted { $0.suggestion.timestamp < $1.suggestion.timestamp }
    }

    // MARK: - The pane

    private var paneQuestionID: UUID? {
        if case .question(let question) = pane { return question.id }
        return nil
    }

    /// Asks about `asked`, oldest first: the first now, the rest after it (rule 5). The triggers
    /// call it, and so do UI tests, which have no swings for `StrokeFinder` to find.
    mutating func ask(_ asked: [Candidate], now: Date, round: Round) {
        guard !asked.isEmpty else { return }
        var questions = asked.map { Self.question(for: $0, round: round) }
        let first = questions.removeFirst()
        waiting = questions
        show(.question(first), now: now)
    }

    private mutating func show(_ pane: Pane?, now: Date) {
        self.pane = pane
        seenFor = 0
        awakeSince = pane != nil && isAwake ? now : nil
        unseenSince = pane != nil && !isAwake ? now : nil
    }

    private mutating func showNext(now: Date) {
        show(waiting.isEmpty ? nil : .question(waiting.removeFirst()), now: now)
    }

    /// No tap: the pane closes, and so do the questions waiting behind it (rules 12 and 15).
    /// Each is asked again at a look at its spot. A club pane keeps its guess. When the screen
    /// was never lit while the pane was up, the next look anywhere asks about them (rule 28).
    private mutating func timeOut(now: Date) {
        let wasSeen = seenFor > 0 || awakeSince != nil
        var unanswered = waiting.map(\.candidate)
        if case .question(let question) = pane {
            unanswered.insert(question.candidate, at: 0)
        }
        for candidate in unanswered {
            let isBack = lastLocation.map {
                Self.meters(from: $0.coordinate, to: candidate.coordinate) < Self.awayRadius
            } ?? false
            answers[candidate.id] = .timedOut(at: now, isBack: isBack)
            if !wasSeen {
                missed.insert(candidate.id)
            }
        }
        waiting = []
        show(nil, now: now)
    }

    private static func meters(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> CLLocationDistance {
        LocalDistance.meters(fromLat: a.latitude, lon: a.longitude, toLat: b.latitude, lon: b.longitude)
    }
}
