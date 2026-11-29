import Foundation
import CoreLocation
import CourseDataSwift

/// The one place that works out where the player probably hit the ball, with any club.
///
/// Golf is linear: the player walks from one ball to the next. On the wrist a full swing is
/// unmistakable: every recorded shot measured 13 g or more, while waiting, walking and handling
/// clubs stay under 10 g. So a full swing made while standing still is a stroke, and when several
/// are made at one spot the strongest is the shot, because practice swings come before it. Putts
/// never reach the swing threshold, so on and around the green the watch listens for the putter
/// hitting the ball instead: each contact it heard is a putt, and a stop with no contact may be
/// one it missed. Measured on the Coal Creek round of 2026-10-02 and the putting captures of
/// 2026-10-06; see plans/2026-10-04-full-swing-strokes.md and plans/2026-10-06-putt-detection.md.
/// A watch with the stroke gate sends only contacts at the end of a putting stroke, so rounds
/// with gated contacts trust each one; see plans/2026-10-16-bear-dance-putt-analysis.md.
enum StrokeFinder {
    // MARK: - Stops

    /// Fixes this close to the stop's center are part of it. Watch GPS drifts about 5 m.
    static let stopRadius: Double = 5 // meters
    /// A stay shorter than this is a pause in a walk, not a stop.
    static let minStopDuration: TimeInterval = 8
    /// This many fixes in a row may land outside `stopRadius` as GPS spikes before the stop ends.
    static let maxSpikes = 2
    /// Each new fix is checked against the median of the stop's latest this-many fixes.
    static let centerWindow = 15

    // MARK: - Strokes

    /// A swing's location is the watch GPS fix nearest in time, if one is this close.
    static let swingFixWindow: TimeInterval = 5
    /// A swing this close in time to a stop's ends still belongs to it; fixes come once a second.
    static let stopSlack: TimeInterval = 2
    /// A swing of this force or more is a full swing, and a stroke wherever it is made. Shots
    /// measured 13 to 38 g; the small movements of waiting and handling clubs stay under 10 g.
    static let fullSwingPeak: Float = 10
    /// Full swings this close in time, and within `sameShotRadius`, are practice swings and the
    /// shot, which is the strongest of them. A duff hit again from the same spot within this time
    /// is lost, and the player adds it by hand.
    static let sameShotWindow: TimeInterval = 60
    static let sameShotRadius: CLLocationDistance = 15
    /// A swing this close to one of the hole's tee boxes is on the hole, even where the centerline
    /// starts past the tee.
    static let teeShotRadius: CLLocationDistance = 10
    /// A stop farther than this from the hole's centerline is off the hole (the turn, the parking
    /// lot), unless the player was playing the hole then; see `playedStops`.
    static let maxCenterlineDistance: Double = 60
    /// Contacts, and stops with no contact, count only on the green or this close to its edge:
    /// putts, and chips the watch barely felt. The watch listens in the same zone. The default
    /// for `zoneMargin`, which the phone's Green Zone setting sets.
    static let chipZoneMargin = HoleShape.chipZoneMargin
    /// A contact of this score or more is a putt. Every indoor practice stroke scored under it.
    static let puttScore: Float = 2.7
    /// After a putt at a spot, a later contact of this score or more is the tap-in. Soft putts
    /// scored this much; practice strokes that do come before a putt, not after.
    static let tapInScore: Float = 1.2
    /// Contacts this close together are one stroke: practice strokes come 2 to 5 s before the
    /// putt. A tap-in comes at least this long after the putt.
    static let sameStrokeGap: TimeInterval = 5
    /// With gated contacts, a full swing drops only the contacts this close to it: the knock or
    /// shake itself. Every gated contact further from it is a putt.
    static let fullSwingContactGap: TimeInterval = 2
    /// With gated contacts, a stop the watch listened through is offered only when it has a
    /// swing this strong, under `fullSwingPeak`: a chip the gate turned away.
    static let chipSwingPeak: Float = 8
    /// At most this many suggestions are offered per hole. Full swings are always kept; putts and
    /// chips fill the rest.
    static let maxPerHole = 10

    // MARK: - Suggestions

    /// The stroke suggestions for one hole of a round. Stops are found over the whole round, so
    /// moving a hole start never changes a stop or its ID. A stop is on the hole the player was
    /// playing when they walked away from it: a stop picks up a few fixes as the player slows
    /// down, so its start can fall just before the hole does. A hole with no start yet (no stroke
    /// on it) is also offered the stops after the last hole that has one; see `HoleTimeline.possibleHoles`.
    /// The holes before and after it in playing order say when the player was playing the hole;
    /// see `playedStops`.
    /// `minStop` is the shortest stop with no swing that is offered; `zoneMargin` is how far from
    /// the green's edge still counts as on it; `hidden` holds the IDs of the suggestions turned
    /// into strokes.
    static func suggestions(in round: Round, holeIndex: Int, points: [TrackPoint], swings: [StrokeSuggestion],
                            contacts: [ContactEvent] = [], events: [StreamEvent] = [], minStop: TimeInterval,
                            zoneMargin: CLLocationDistance = chipZoneMargin, hidden: Set<UUID> = []) -> [StrokeSuggestion] {
        let shape = HoleShape(hole: round.courseHole(at: holeIndex), course: round.course)
        let previous = round.courseHole(at: holeIndex - 1).map { HoleShape(hole: $0, course: round.course) }
        let next = round.courseHole(at: holeIndex + 1).map { HoleShape(hole: $0, course: round.course) }
        return suggestions(on: shape, previous: previous, next: next, points: points, swings: swings, contacts: contacts, events: events, minStop: minStop,
                           zoneMargin: zoneMargin, hidden: hidden) {
            round.possibleHoles(at: $0.end).contains(holeIndex)
        }
    }

    /// The stroke suggestions among the stops that `isOnHole` accepts by their start and end, in
    /// time order.
    ///
    /// A full swing made while stopped is a stroke. One made while the player was playing the hole
    /// counts however far it is from the centerline: a shot from another fairway. `previous` and
    /// `next` are the holes before and after this one in playing order, which say when that was;
    /// see `playedStops`. Full swings at one spot within `sameShotWindow`
    /// are one stroke, the strongest of them: practice swings come before the shot. On or near
    /// the green, each contact of `puttScore` or more is a putt, the first later contact of
    /// `tapInScore` or more after it is the tap-in, and a stop with no contact may be a putt or
    /// chip the watch missed. Softer swings are not strokes: putts never reach the swing threshold.
    ///
    /// When the round has gated contacts, the watch's stroke gate has already told putts from
    /// everything else: on or near the green every gated contact is a putt, a full swing drops
    /// only the contacts within `fullSwingContactGap` of it, a full swing after a putt in the
    /// same stop is a knock or a shake and not offered, and a stop with no putt is offered only
    /// where the watch was not listening (`events`), or where it has a swing of `chipSwingPeak`.
    ///
    /// A full swing on the green is never offered: it is a knock or a shake, so the green has
    /// only putts and stops.
    ///
    /// At most `limit` are offered. The watch, which finds the suggestions that are strokes
    /// already too, asks for them all.
    static func suggestions(on hole: HoleShape, previous: HoleShape? = nil, next: HoleShape? = nil,
                            points: [TrackPoint], swings: [StrokeSuggestion],
                            contacts: [ContactEvent] = [], events: [StreamEvent] = [], minStop: TimeInterval,
                            zoneMargin: CLLocationDistance = chipZoneMargin, hidden: Set<UUID> = [],
                            limit: Int = maxPerHole,
                            isOnHole: (_ stop: (start: Date, end: Date)) -> Bool = { _ in true }) -> [StrokeSuggestion] {
        /// A swing in the stop it was made in.
        struct Placed {
            let swing: StrokeSuggestion
            let peakG: Float
            let stopIndex: Int
            /// The fix nearest the swing, or the stop's center.
            let spot: Coordinate
        }

        let stops = stops(in: points).filter { isOnHole(($0.start, $0.end)) }
        // A swing while walking, or as the player arrived, is not a stroke
        let inStops: [(swing: StrokeSuggestion, peakG: Float, stopIndex: Int)] = swings
            .sorted { $0.timestamp < $1.timestamp }
            .compactMap { swing in
                guard let peakG = swing.peakG,
                      let stopIndex = stops.firstIndex(where: { $0.contains(swing.timestamp, slack: stopSlack) }),
                      swing.timestamp >= stops[stopIndex].start else { return nil }
                return (swing, peakG, stopIndex)
            }
        let played = playedStops(stops, on: hole, previous: previous, next: next, zoneMargin: zoneMargin,
                                 fullSwingStops: Set(inStops.filter { $0.peakG >= fullSwingPeak }.map(\.stopIndex)))
        var placed: [Placed] = []
        for (swing, peakG, stopIndex) in inStops {
            let stop = stops[stopIndex]
            let spot = nearestFix(to: swing.timestamp, in: points)
                .map { Coordinate(lat: $0.latitude, lon: $0.longitude) } ?? stop.center
            // Off the hole: the turn, the parking lot. A tee box is on the hole, and so is
            // anywhere the player hit from while playing it.
            let atTee = hole.metersToTee(spot).map { $0 <= teeShotRadius } ?? false
            if !atTee, !played.contains(stopIndex), let off = hole.metersToCenterline(stop.center), off > maxCenterlineDistance { continue }
            placed.append(Placed(swing: swing, peakG: peakG, stopIndex: stopIndex, spot: spot))
        }

        // A watch with the stroke gate sends only gated contacts; an older one, none
        let gated = contacts.contains(where: \.gated)
        let usedContacts = gated ? contacts.filter(\.gated) : contacts
        func inZone(_ stop: Stop) -> Bool {
            hole.metersToGreen(stop.center).map { $0 <= zoneMargin } ?? false
        }
        // Nobody makes a full swing on the green: one there is a knock or a shake, never a shot
        func isShot(_ swing: Placed) -> Bool {
            swing.peakG >= fullSwingPeak && hole.metersToGreen(swing.spot).map { $0 > 0 } ?? true
        }

        // Contacts in the stops they were made in, at the fix nearest each
        struct PlacedContact {
            let contact: ContactEvent
            let stopIndex: Int
            let coordinate: CLLocationCoordinate2D
        }
        var placedContacts: [PlacedContact] = []
        for contact in usedContacts.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard let stopIndex = stops.firstIndex(where: { $0.contains(contact.timestamp, slack: stopSlack) }) else { continue }
            let coordinate = nearestFix(to: contact.timestamp, in: points)
                .map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } ?? stops[stopIndex].coordinate
            placedContacts.append(PlacedContact(contact: contact, stopIndex: stopIndex, coordinate: coordinate))
        }

        // Gated: the putts in each stop near the green, all but those around a full swing
        var gatedPutts: [Int: [PlacedContact]] = [:]
        if gated {
            for (index, stop) in stops.enumerated() where inZone(stop) {
                let fullSwings = placed.filter { $0.stopIndex == index && $0.peakG >= fullSwingPeak }.map(\.swing.timestamp)
                gatedPutts[index] = placedContacts.filter { contact in
                    contact.stopIndex == index && !fullSwings.contains {
                        abs(contact.contact.timestamp.timeIntervalSince($0)) <= fullSwingContactGap
                    }
                }
            }
        }

        // Full swings: the strongest of those made at one spot is the shot. Its ID comes from the
        // first swing there, which does not change as more arrive.
        var fullSwings: [StrokeSuggestion] = []
        var atOneSpot: [Placed] = []
        func finishShot() {
            guard let first = atOneSpot.first, let last = atOneSpot.last,
                  let shot = atOneSpot.max(by: { $0.peakG < $1.peakG }) else { return }
            fullSwings.append(StrokeSuggestion(
                timestamp: shot.swing.timestamp, kind: shot.swing.kind,
                coordinate: CLLocationCoordinate2D(latitude: shot.spot.lat, longitude: shot.spot.lon),
                id: StrokeSuggestion.id(at: first.swing.timestamp),
                latestSwingAt: last.swing.timestamp))
            atOneSpot = []
        }
        // Gated: a full swing after a putt in the same stop is a knock or a shake
        func afterPutt(_ swing: Placed) -> Bool {
            gatedPutts[swing.stopIndex]?.contains { $0.contact.timestamp < swing.swing.timestamp } ?? false
        }
        for full in placed where isShot(full) && !afterPutt(full) {
            if let last = atOneSpot.last,
               full.swing.timestamp.timeIntervalSince(last.swing.timestamp) <= sameShotWindow,
               LocalDistance.meters(fromLat: last.spot.lat, lon: last.spot.lon,
                                    toLat: full.spot.lat, lon: full.spot.lon) <= sameShotRadius {
                atOneSpot.append(full)
            } else {
                finishShot()
                atOneSpot = [full]
            }
        }
        finishShot()

        // Putts and tap-ins the watch heard, and stops with no contact near the green. In a
        // stop with a full swing, a chip, the contacts after the shot are the putts that followed
        // it from the same spot; those around the shot are its own.
        var shortGame: [StrokeSuggestion] = []
        let listening = listeningWindows(in: events, until: points.last?.timestamp ?? .distantFuture)
        for (index, stop) in stops.enumerated() where inZone(stop) {
            if gated {
                let putts = gatedPutts[index] ?? []
                for putt in putts {
                    shortGame.append(StrokeSuggestion(timestamp: putt.contact.timestamp, kind: .contact(score: putt.contact.score),
                                                      coordinate: putt.coordinate, id: StrokeSuggestion.id(at: putt.contact.timestamp)))
                }
                let stopSwings = placed.filter { $0.stopIndex == index }
                // A stop the watch listened through and heard nothing in is not a putt, unless a swing says it may be a chip
                let listened = wasListening(through: stop, in: listening)
                let chipSwing = stopSwings.contains { $0.peakG >= chipSwingPeak && $0.peakG < fullSwingPeak }
                if putts.isEmpty, !stopSwings.contains(where: isShot), stop.duration >= minStop,
                   !listened || chipSwing {
                    shortGame.append(StrokeSuggestion(timestamp: stop.start, kind: .stop(duration: stop.duration),
                                                      coordinate: stop.coordinate, id: StrokeSuggestion.id(at: stop.start)))
                }
                continue
            }
            let lastFullSwing = placed.filter { $0.stopIndex == index && isShot($0) }
                .map(\.swing.timestamp).max()
            let stopContacts = placedContacts.filter { contact in
                contact.stopIndex == index
                    && (lastFullSwing.map { contact.contact.timestamp.timeIntervalSince($0) > sameStrokeGap } ?? true)
            }
            let strokes = putts(among: stopContacts.map(\.contact))
            if strokes.isEmpty {
                // Weak contacts alone say nothing either way: a stop may still be a putt the watch missed
                if lastFullSwing == nil, stop.duration >= minStop {
                    shortGame.append(StrokeSuggestion(timestamp: stop.start, kind: .stop(duration: stop.duration),
                                                      coordinate: stop.coordinate, id: StrokeSuggestion.id(at: stop.start)))
                }
                continue
            }
            for stroke in strokes {
                let placedStroke = stopContacts.first { $0.contact == stroke }!
                shortGame.append(StrokeSuggestion(timestamp: stroke.timestamp, kind: .contact(score: stroke.score),
                                                  coordinate: placedStroke.coordinate, id: StrokeSuggestion.id(at: stroke.timestamp)))
            }
        }

        let shownFullSwings = fullSwings.filter { !hidden.contains($0.id) }
        let shownShortGame = shortGame.filter { !hidden.contains($0.id) }
            .sorted { $0.timestamp < $1.timestamp }
            .prefix(max(0, limit - shownFullSwings.count))
        return (shownFullSwings + shownShortGame).sorted { $0.timestamp < $1.timestamp }
    }

    /// The putts among one stop's contacts, in time order: each contact of `puttScore` or more
    /// with no stronger contact within `sameStrokeGap`, and after each of those, the first
    /// contact of `tapInScore` or more at least `sameStrokeGap` later and at least
    /// `sameStrokeGap` before the next putt, so the next putt's practice stroke is not taken.
    static func putts(among contacts: [ContactEvent]) -> [ContactEvent] {
        let sorted = contacts.sorted { $0.timestamp < $1.timestamp }
        let strong = sorted.filter { $0.score >= puttScore }
        let putts = strong.filter { candidate in
            !strong.contains { other in
                other.score > candidate.score && abs(other.timestamp.timeIntervalSince(candidate.timestamp)) <= sameStrokeGap
            }
        }
        var strokes: [ContactEvent] = []
        for (index, putt) in putts.enumerated() {
            strokes.append(putt)
            let next = index + 1 < putts.count ? putts[index + 1].timestamp : Date.distantFuture
            if let tapIn = sorted.first(where: {
                $0.score >= tapInScore && $0.timestamp.timeIntervalSince(putt.timestamp) >= sameStrokeGap
                    && next.timeIntervalSince($0.timestamp) > sameStrokeGap
            }) {
                strokes.append(tapIn)
            }
        }
        return strokes
    }

    /// When the watch listened for contacts: from each `contactsOn` to the `contactsOff` after
    /// it, or to the next `contactsOn` or `end` when the watch stopped without saying so.
    static func listeningWindows(in events: [StreamEvent], until end: Date) -> [DateInterval] {
        var windows: [DateInterval] = []
        var on: Date?
        for event in events.sorted(by: { $0.timestamp < $1.timestamp }) {
            switch event.code {
            case .contactsOn:
                if let on { windows.append(DateInterval(start: on, end: max(on, event.timestamp))) }
                on = event.timestamp
            case .contactsOff:
                if let on { windows.append(DateInterval(start: on, end: max(on, event.timestamp))) }
                on = nil
            default:
                continue
            }
        }
        if let on { windows.append(DateInterval(start: on, end: max(on, end))) }
        return windows
    }

    /// Whether the watch listened for at least half of the stop.
    private static func wasListening(through stop: Stop, in windows: [DateInterval]) -> Bool {
        let stopInterval = DateInterval(start: stop.start, end: stop.end)
        let heard = windows.compactMap { $0.intersection(with: stopInterval)?.duration }.reduce(0, +)
        return heard >= stop.duration / 2
    }

    /// When a stroke was probably hit: the time of the fix nearest to it in `points`, which
    /// should be its hole's GPS. Nil when there are no fixes.
    static func estimatedTime(of stroke: Stroke, in points: [TrackPoint]) -> Date? {
        points.min {
            LocalDistance.meters(fromLat: $0.latitude, lon: $0.longitude, toLat: stroke.latitude, lon: stroke.longitude) <
                LocalDistance.meters(fromLat: $1.latitude, lon: $1.longitude, toLat: stroke.latitude, lon: stroke.longitude)
        }?.timestamp
    }

    /// The fix nearest in time to `date`, within `swingFixWindow`. `points` must be in time order.
    static func nearestFix(to date: Date, in points: [TrackPoint]) -> TrackPoint? {
        // The first fix at or after `date`; the nearest is it or the one before it
        var low = 0
        var high = points.count
        while low < high {
            let middle = (low + high) / 2
            if points[middle].timestamp < date {
                low = middle + 1
            } else {
                high = middle
            }
        }
        let nearest = [low - 1, low].filter(points.indices.contains).map { points[$0] }
            .min { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) }
        guard let nearest, abs(nearest.timestamp.timeIntervalSince(date)) <= swingFixWindow else { return nil }
        return nearest
    }

    // MARK: - Stops

    /// A place the player stood still.
    private struct Stop {
        let start: Date
        let end: Date
        /// The median of the stop's fixes, which a stray fix barely moves.
        let center: Coordinate

        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: center.lat, longitude: center.lon)
        }

        var duration: TimeInterval { end.timeIntervalSince(start) }

        /// True when `date` falls in the stop, or within `slack` of either end.
        func contains(_ date: Date, slack: TimeInterval = 0) -> Bool {
            date >= start.addingTimeInterval(-slack) && date <= end.addingTimeInterval(slack)
        }
    }

    /// The stops during which the player was playing the hole, as a range of indexes into
    /// `stops`: from entering it at its tee until leaving it. Empty when they never entered.
    ///
    /// Golf is linear: the player enters a hole at its tee and leaves it going forward to the
    /// next one, so every full swing in between is on the hole, however wide. See
    /// plans/2026-11-19-wide-shot-suggestions.md.
    ///
    /// The player enters at the first stop at one of the hole's tee boxes. Until a full swing
    /// is made at the tee (`fullSwingStops`), a stop at the previous hole's green undoes that:
    /// they left a cart at this tee and went back to putt. They leave at the first stop after
    /// the tee that is at the green, past it (beyond the centerline's end and outside the green
    /// zone, for a ball holed from off the green), or at the next hole's tee.
    private static func playedStops(_ stops: [Stop], on hole: HoleShape, previous: HoleShape?, next: HoleShape?,
                                    zoneMargin: CLLocationDistance, fullSwingStops: Set<Int>) -> Range<Int> {
        func atTee(_ shape: HoleShape?, _ stop: Stop) -> Bool {
            shape?.metersToTee(stop.center).map { $0 <= teeShotRadius } ?? false
        }
        func atGreen(_ shape: HoleShape?, _ stop: Stop) -> Bool {
            shape?.metersToGreen(stop.center).map { $0 <= zoneMargin } ?? false
        }

        var entered: Int?
        var teedOff = false
        for (index, stop) in stops.enumerated() {
            if atTee(hole, stop) {
                entered = entered ?? index
                teedOff = teedOff || fullSwingStops.contains(index)
                continue
            }
            guard let start = entered else { continue }
            if !teedOff, atGreen(previous, stop) {
                entered = nil
                continue
            }
            if atGreen(hole, stop) || hole.isPastGreen(stop.center) || atTee(next, stop) {
                return start..<index
            }
        }
        return entered.map { $0..<stops.count } ?? 0..<0
    }

    /// The stops in `points`, in time order. `points` must be in time order.
    private static func stops(in points: [TrackPoint]) -> [Stop] {
        var stops: [Stop] = []
        var first = 0
        while first < points.count {
            var members = [first]
            var center = Coordinate(lat: points[first].latitude, lon: points[first].longitude)
            var misses = 0
            var next = first + 1
            while next < points.count {
                let point = points[next]
                if LocalDistance.meters(fromLat: center.lat, lon: center.lon,
                                        toLat: point.latitude, lon: point.longitude) <= stopRadius {
                    members.append(next)
                    // The center changes only when a fix joins
                    center = median(members.suffix(centerWindow).map { points[$0] })
                    misses = 0
                } else {
                    misses += 1
                    if misses > maxSpikes { break }
                }
                next += 1
            }

            let last = members[members.count - 1]
            guard points[last].timestamp.timeIntervalSince(points[first].timestamp) >= minStopDuration else {
                first += 1
                continue
            }
            stops.append(Stop(start: points[first].timestamp, end: points[last].timestamp,
                              center: median(members.map { points[$0] })))
            first = last + 1
        }
        return stops
    }

    private static func median(_ points: [TrackPoint]) -> Coordinate {
        Coordinate(lat: median(points.map(\.latitude)), lon: median(points.map(\.longitude)))
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
