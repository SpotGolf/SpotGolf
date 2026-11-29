import Foundation
import CoreLocation
import CourseDataSwift
import os
import SwiftData

enum RoundStatus: String, Codable {
    /// Phone only: waiting for the watch to confirm it started the round.
    case starting
    case active
    /// Phone only: waiting for the watch's GPS up to its last record.
    case ending
    case ended
}

/// A round of golf, saved with SwiftData. `RoundStore` makes and changes every round, so
/// changes made on one device can be sent to the other.
///
/// Per-hole values (`holeStarts`, `pins`) are arrays by play index with one entry per hole, nil
/// for a hole without one. `holes` grows as play reaches each hole.
@Model
final class Round {
    @Attribute(.unique) var id: UUID
    var date: Date
    var status: RoundStatus
    var endedAt: Date?
    /// Phone: the end time a resumed round had, until the watch confirms the resume.
    /// Cancelling the resume puts it back.
    var resumedFromEnd: Date?
    /// Adds 1 on every stroke change on the phone. On the watch, the version last applied.
    var strokesVersion: Int
    /// Watch only: the stream index of the first record in this round's stream.
    var streamBase: Int
    /// The index of the watch's last stream record, once the watch has ended the round.
    /// Nil when the watch recorded nothing.
    var lastSeq: Int?
    /// Phone: the watch has confirmed `lastSeq`. Watch: the phone has acknowledged the end.
    var endConfirmed: Bool
    var holes: [RoundHole]
    /// When play moved to each hole, or nil for a hole with no start yet. Hole 0 starts with the
    /// round. Only the phone changes it. See `HoleTimeline`.
    var holeStarts: [Date?]
    /// Phone only: the hole the phone shows. The watch shows `playingHoleIndex`, and neither is
    /// sent to the other device. Separate from the timeline: see plans/2026-10-04-display-hole.md.
    var displayHole: DisplayHole
    /// Phone only: until when the display hole does not move on by itself, after the user picked
    /// a hole or edited a spot. The distant past when not held. Its own attribute with a default,
    /// so rounds saved before it existed still open.
    var displayHoleHeldUntil: Date = Date.distantPast
    /// Watch only: the hole the watch thinks the player is on, which is the hole it shows. The
    /// watch's GPS moves it on (`HoleAdvancer`) and the watch's arrows set it. Its own attribute
    /// with a default, so rounds saved before it existed still open.
    var playingHoleIndex: Int = 0
    /// Watch only: every change of the playing hole, oldest first. The round starts on hole 0.
    /// It says which hole the watch was playing when a shot or a putt was hit; see
    /// `playingHoleIndex(at:)`. Never sent to the phone. Its own attribute with a default, so
    /// rounds saved before it existed still open.
    var playingHoleChanges: [PlayingHoleChange] = []
    /// Counts the stroke changes made on the watch. Watch: the number of its last change. Phone:
    /// the number of the watch's last change it has applied. Its own attribute with a default,
    /// so rounds saved before it existed still open.
    var watchChangeNumber: Int = 0
    /// Watch only: its stroke changes the phone has not yet said it applied, oldest first. They
    /// are put back on top of a strokes snapshot from before the phone applied them. One encoded
    /// column, like `courseSelection`.
    @Attribute(.codable) var pendingWatchChanges: [StrokeChange] = []
    /// Stored as one encoded column: `Course` comes from CourseDataSwift and has optional values,
    /// and SwiftData crashes reading change history (which `@Query` does) for an optional value
    /// inside a struct it splits into columns. See plans/2026-10-19-swiftdata-models.md.
    @Attribute(.codable) var courseSelection: CourseSelection
    /// Where each hole's pin is, or nil for a hole without one. See plans/2026-10-06-pin-location.md.
    var pins: [PinLocation?]
    /// When the round last changed on this phone, or the change it was downloaded with from iCloud.
    /// The newer of two copies of a round wins. See plans/2026-10-22-cloudkit-sync.md.
    var changedAt: Date = Date.distantPast

    static let maxHoles = 18

    init(id: UUID = UUID(), date: Date = Date(), holes: [RoundHole] = [RoundHole()],
         status: RoundStatus = .active, courseSelection: CourseSelection) {
        let holeCount = Self.lastHoleIndex(of: courseSelection) + 1
        self.id = id
        self.date = date
        self.status = status
        self.strokesVersion = 0
        self.streamBase = 0
        self.endConfirmed = false
        self.holes = holes
        self.holeStarts = [date] + Array(repeating: nil, count: holeCount - 1)
        self.displayHole = DisplayHole(holeIndex: 0, changedAt: date)
        self.courseSelection = courseSelection
        self.pins = Array(repeating: nil, count: holeCount)
        self.changedAt = date
    }

    /// Recording and syncing.
    var isActive: Bool { status == .active }

    /// Not yet ended: starting, active, or ending.
    var isInProgress: Bool { status != .ended }

    var displayTitle: String {
        let dateStr = date.formatted(date: .long, time: .omitted)
        let course = Self.shortenCourseName(courseSelection.course.name)
        return String(localized: "\(course) on \(dateStr)", comment: "A round's title: the course and the day it was played")
    }

    static func shortenCourseName(_ name: String) -> String {
        var s = name

        // Strip leading "The Club at " or "The "
        if s.lowercased().hasPrefix("the club at ") {
            s = String(s.dropFirst("the club at ".count))
        } else if s.lowercased().hasPrefix("the ") {
            s = String(s.dropFirst("the ".count))
        }

        // Replace trailing suffixes (case-insensitive, longest match first)
        let replacements: [(suffix: String, replacement: String)] = [
            ("country club", "CC"),
            ("golf course", "GC"),
            ("golf resort", "GC"),
            ("golf club", "GC"),
            ("resort", "Resort"),
        ]
        let lower = s.lowercased()
        for (suffix, replacement) in replacements {
            if lower.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count)) + replacement
                break
            }
        }

        return s.trimmingCharacters(in: .whitespaces)
    }

    /// The hole being played at `date`, by the timeline.
    func holeIndex(at date: Date) -> Int {
        HoleTimeline.holeIndex(at: date, in: holeStarts)
    }

    /// The holes a moment can be on. See `HoleTimeline.possibleHoles`.
    func possibleHoles(at date: Date) -> ClosedRange<Int> {
        HoleTimeline.possibleHoles(at: date, in: holeStarts, lastStrokes: lastStrokeTimes, lastHoleIndex: lastHoleIndex)
    }

    /// When the last stroke on each hole was hit, by play index, or nil for a hole with no stroke
    /// of known time.
    var lastStrokeTimes: [Date?] {
        holes.map { $0.strokes.compactMap(\.hitAt).max() }
    }

    var course: Course {
        courseSelection.course
    }

    /// The hole the phone shows.
    var displayHoleIndex: Int {
        displayHole.holeIndex
    }

    /// The display hole's number: its place in nine order, which a shotgun start does not change.
    var displayHoleNumber: Int {
        holeNumber(at: displayHoleIndex)
    }

    /// The number the player sees for the hole at playing-order `index`.
    func holeNumber(at index: Int) -> Int {
        courseSelection.holeNumber(at: index)
    }

    var displayCourseHole: Hole? {
        courseHole(at: displayHoleIndex)
    }

    /// Strokes on the display hole.
    var displayHoleStrokes: [Stroke] {
        hole(at: displayHoleIndex).strokes
    }

    /// Shows hole `index` on the phone from `date` on. Returns false when it is shown already or
    /// is not on the course. `holds` is for a hole the user picked: it then stays for
    /// `DisplayHole.holdTime` before the watch's GPS can move it on.
    @discardableResult
    func setDisplayHole(_ index: Int, at date: Date, holds: Bool = false) -> Bool {
        guard index != displayHoleIndex, index >= 0, index <= lastHoleIndex else { return false }
        displayHole = DisplayHole(holeIndex: index, changedAt: date)
        if holds {
            holdDisplayHole(at: date)
        }
        return true
    }

    /// Keeps the display hole from moving on by itself for `DisplayHole.holdTime` from `date`.
    /// Returns false when it is held that long already.
    @discardableResult
    func holdDisplayHole(at date: Date) -> Bool {
        let until = date.addingTimeInterval(DisplayHole.holdTime)
        guard until > displayHoleHeldUntil else { return false }
        displayHoleHeldUntil = until
        return true
    }

    /// True while the display hole must not move on by itself.
    func isDisplayHoleHeld(at date: Date) -> Bool {
        date < displayHoleHeldUntil
    }

    /// The playing hole's number, as `displayHoleNumber` is the display hole's.
    var playingHoleNumber: Int {
        holeNumber(at: playingHoleIndex)
    }

    var playingCourseHole: Hole? {
        courseHole(at: playingHoleIndex)
    }

    /// Strokes on the playing hole.
    var playingHoleStrokes: [Stroke] {
        hole(at: playingHoleIndex).strokes
    }

    /// Puts the player on hole `index` from `date` on, on the watch. Returns false when they are
    /// on it already or it is not on the course.
    @discardableResult
    func setPlayingHole(_ index: Int, at date: Date) -> Bool {
        guard index != playingHoleIndex, index >= 0, index <= lastHoleIndex else { return false }
        playingHoleIndex = index
        playingHoleChanges.append(PlayingHoleChange(holeIndex: index, changedAt: date))
        return true
    }

    /// The hole the watch was playing at `date`: the hole of the latest change made by then, or
    /// hole 0 before the first. A hole changed after a shot was hit leaves the shot on its hole.
    func playingHoleIndex(at date: Date) -> Int {
        playingHoleChanges.last { $0.changedAt <= date }?.holeIndex ?? 0
    }

    /// True when the watch was playing hole `index` at any time from `start` to `end`.
    func wasPlayingHole(_ index: Int, from start: Date, to end: Date) -> Bool {
        playingHoleIndex(at: start) == index
            || playingHoleChanges.contains { $0.holeIndex == index && $0.changedAt > start && $0.changedAt <= end }
    }

    /// The pin on hole `index`, if it has been set.
    func pin(onHole index: Int) -> PinLocation? {
        pins.indices.contains(index) ? pins[index] : nil
    }

    /// The green of hole `index`, or nil when the course has no green outline for it.
    func green(holeIndex index: Int) -> Feature? {
        guard let green = courseHole(at: index)?.green(from: course.features), !green.polygon.isEmpty else { return nil }
        return green
    }

    /// The center of hole `index`'s green, or nil without a green.
    func greenCenter(holeIndex index: Int) -> CLLocationCoordinate2D? {
        green(holeIndex: index).map { CLLocationCoordinate2D(latitude: $0.center.lat, longitude: $0.center.lon) }
    }

    /// True when `coordinate` is inside the green of hole `index`. False when the course has no green for it.
    func isOnGreen(_ coordinate: CLLocationCoordinate2D, holeIndex index: Int) -> Bool {
        guard let green = green(holeIndex: index) else { return false }
        return PolygonGeometry.contains(Coordinate(lat: coordinate.latitude, lon: coordinate.longitude),
                                        in: green.polygon)
    }

    /// Sets the player's pin on hole `index`, replacing any earlier one. Returns false when the
    /// point is not on that hole's green.
    @discardableResult
    func setPin(_ coordinate: CLLocationCoordinate2D, onHole index: Int, at date: Date) -> Bool {
        guard pins.indices.contains(index), isOnGreen(coordinate, holeIndex: index) else { return false }
        pins[index] = PinLocation(coordinate: coordinate, setAt: date, source: .set)
        return true
    }

    /// Takes each pin that replaces the one on its hole, by `PinLocation.isReplaced(by:)`: from
    /// the other device, from other golfers, or the green centers. `others` is by play index, like
    /// `pins`. Returns true if any changed.
    @discardableResult
    func mergePins(_ others: [PinLocation?]) -> Bool {
        var changed = false
        for index in others.indices where pins.indices.contains(index) {
            guard let other = others[index] else { continue }
            if let pin = pins[index], !pin.isReplaced(by: other) { continue }
            pins[index] = other
            changed = true
        }
        return changed
    }

    /// Where distances to the middle of hole `index`'s green go: its pin, or the green's center
    /// without one. Nil when the course has no green for the hole.
    func targetCoordinate(holeIndex index: Int) -> CLLocationCoordinate2D? {
        pin(onHole: index)?.coordinate ?? greenCenter(holeIndex: index)
    }

    /// True when hole `index` has a real pin: shared by other golfers or set by the player.
    func hasKnownPin(holeIndex index: Int) -> Bool {
        guard let source = pin(onHole: index)?.source else { return false }
        return source != .center
    }

    /// True when the player set hole `index`'s pin, on the watch or the phone.
    func hasSetPin(holeIndex index: Int) -> Bool {
        pin(onHole: index)?.source == .set
    }

    /// A center pin for every hole that has a green and no pin yet. Returns true if any were added.
    @discardableResult
    func addCenterPins() -> Bool {
        mergePins(pins.indices.map { index in
            greenCenter(holeIndex: index).map { PinLocation(coordinate: $0, setAt: date, source: .center) }
        })
    }

    /// The course data for the hole at `index`, or nil past the course's last hole.
    func courseHole(at index: Int) -> Hole? {
        let orderedHoles = courseSelection.orderedHoles
        guard index >= 0, index < orderedHoles.count else { return nil }
        return orderedHoles[index]
    }

    /// The last hole that can be played: the course's last hole, or `maxHoles` without course holes.
    var lastHoleIndex: Int {
        Self.lastHoleIndex(of: courseSelection)
    }

    private static func lastHoleIndex(of selection: CourseSelection) -> Int {
        let count = selection.orderedHoles.count
        return (count > 0 ? min(count, maxHoles) : maxHoles) - 1
    }

    /// The hole at `index`, or an empty hole when play has not reached it yet.
    func hole(at index: Int) -> RoundHole {
        index >= 0 && index < holes.count ? holes[index] : RoundHole()
    }

    /// All strokes across all holes.
    var allStrokes: [Stroke] {
        holes.flatMap { $0.strokes }
    }

    /// The suggestions turned into strokes, hidden while their strokes exist. Suggestions are not
    /// saved: `StrokeFinder` works them out again and gives the same stop the same ID.
    var takenSuggestionIDs: Set<UUID> {
        Set(allStrokes.compactMap { stroke in
            guard case .suggestion(let id) = stroke.origin else { return nil }
            return id
        })
    }

    /// The round's score: every hole's `strokeCount`, penalty strokes included.
    var strokeCount: Int {
        holes.reduce(0) { $0 + $1.strokeCount }
    }

    /// Strokes for every hole, as a snapshot for the watch.
    var strokesSnapshot: StrokesSnapshot {
        StrokesSnapshot(roundID: id, version: strokesVersion, holes: holes.map(\.strokes),
                        appliedWatchChange: watchChangeNumber)
    }

    /// Makes a watch's stroke change on this round's holes. Returns false when it changes
    /// nothing: the stroke is there already, or the stroke to change is gone.
    @discardableResult
    func apply(_ change: StrokeChange.Change) -> Bool {
        switch change {
        case .add(let stroke, let holeIndex):
            guard holeIndex >= 0, !hasStroke(id: stroke.id) else { return false }
            addStroke(stroke, toHoleIndex: holeIndex)
            return true
        case .setClub(let strokeID, let clubID):
            guard let holeIndex = holeIndex(containing: strokeID),
                  let strokeIndex = holes[holeIndex].strokes.firstIndex(where: { $0.id == strokeID }),
                  holes[holeIndex].strokes[strokeIndex].clubID != clubID else { return false }
            holes[holeIndex].strokes[strokeIndex].clubID = clubID
            return true
        }
    }

    /// Adds a stroke to a hole. One taken from a suggestion goes in the order it was hit (see
    /// `suggestedStrokeIndex`); any other goes after the hole's other strokes.
    func addStroke(_ stroke: Stroke, toHoleIndex holeIndex: Int) {
        guard holeIndex >= 0, !hasStroke(id: stroke.id) else { return }
        ensureHole(holeIndex)
        let index = min(holeIndex, holes.count - 1)
        if case .suggestion = stroke.origin, let hitAt = stroke.hitAt {
            holes[index].strokes.insert(stroke, at: suggestedStrokeIndex(hitAt: hitAt, holeIndex: index))
        } else {
            holes[index].strokes.append(stroke)
        }
    }

    /// Where in its hole a stroke taken from a suggestion hit at `hitAt` goes: before the first
    /// stroke taken from a later suggestion, or after the hole's other strokes. So a chip the
    /// watch did not ask about, taken on the phone later, lands before the putts the watch added.
    /// Strokes placed by hand have no say: their times are only the nearest GPS fix.
    func suggestedStrokeIndex(hitAt: Date, holeIndex: Int) -> Int {
        let strokes = hole(at: holeIndex).strokes
        return strokes.firstIndex { stroke in
            guard case .suggestion = stroke.origin, let other = stroke.hitAt else { return false }
            return other > hitAt
        } ?? strokes.count
    }

    func hasStroke(id: UUID) -> Bool {
        holes.contains { $0.strokes.contains { $0.id == id } }
    }

    /// Makes sure `holes` reaches `index`, up to `maxHoles`.
    func ensureHole(_ index: Int) {
        while holes.count <= index && holes.count < Self.maxHoles {
            holes.append(RoundHole())
        }
    }

    /// When hole `index` started, or nil when it has no start.
    func startOfHole(_ index: Int) -> Date? {
        holeStarts.indices.contains(index) ? holeStarts[index] : nil
    }

    /// Adds a start for hole `index` when it has none. Holes are played in order, so the start
    /// must fall between the starts of the holes before and after it; otherwise nothing changes.
    @discardableResult
    func startHole(_ index: Int, at date: Date) -> Bool {
        guard index <= lastHoleIndex, startOfHole(index) == nil else { return false }
        return setStart(ofHole: index, to: date)
    }

    /// A stroke on hole `index` hit at `date` starts the hole when it has no start yet, and moves
    /// the start back when it was hit before it. Returns true if the timeline changed.
    @discardableResult
    func strokeHit(onHole index: Int, at date: Date) -> Bool {
        guard let start = startOfHole(index) else { return startHole(index, at: date) }
        guard date < start else { return false }
        return setStart(ofHole: index, to: date)
    }

    /// Sets hole `index`'s start from its strokes, after one of them was moved or removed, so the
    /// start follows them both ways: the earliest stroke's time, or no start once the hole has
    /// no strokes. `hitTime` is when each stroke was hit. Nothing changes when a stroke's time is
    /// unknown. Returns true if the timeline changed.
    @discardableResult
    func restartHole(_ index: Int, hitTime: (Stroke) -> Date?) -> Bool {
        let strokes = hole(at: index).strokes
        let times = strokes.compactMap(hitTime)
        guard times.count == strokes.count else { return false }
        return setStart(ofHole: index, to: times.min())
    }

    /// Sets or clears hole `index`'s start. Hole 0's start is the round's and never changes, and a
    /// start that would put the holes out of order is not set.
    private func setStart(ofHole index: Int, to date: Date?) -> Bool {
        guard index > 0, holeStarts.indices.contains(index), holeStarts[index] != date else { return false }
        if let date {
            guard HoleTimeline.fits(holeIndex: index, at: date, in: holeStarts) else { return false }
            ensureHole(index)
        }
        holeStarts[index] = date
        return true
    }

    func end(at date: Date) {
        // Trim trailing empty holes
        while holes.count > 1 && holes.last!.strokes.isEmpty {
            holes.removeLast()
        }
        status = .ended
        if endedAt == nil {
            endedAt = date
        }
    }

    /// Find which hole contains a given stroke by ID.
    func holeIndex(containing strokeID: UUID) -> Int? {
        holes.firstIndex(where: { hole in
            hole.strokes.contains(where: { $0.id == strokeID })
        })
    }
}
