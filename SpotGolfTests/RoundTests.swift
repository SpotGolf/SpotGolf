import SwiftData
import XCTest
import CoreLocation
import CourseDataSwift
@testable import SpotGolf

final class RoundTests: XCTestCase {

    func testInitDefaults() {
        let round = Round(courseSelection: .test)

        XCTAssertTrue(round.isActive)
        XCTAssertTrue(round.displayHoleStrokes.isEmpty)
        XCTAssertNotNil(round.id)
        XCTAssertEqual(round.holes.count, 1)
        XCTAssertEqual(round.displayHoleIndex, 0)
    }

    func testInitWithExplicitValues() {
        let id = UUID()
        let date = Date(timeIntervalSince1970: 1_000_000)
        let stroke = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        let hole = RoundHole(strokes: [stroke])
        let round = Round(id: id, date: date, holes: [hole], status: .ended, courseSelection: .test)

        XCTAssertEqual(round.id, id)
        XCTAssertEqual(round.date, date)
        XCTAssertEqual(round.displayHoleStrokes.count, 1)
        XCTAssertFalse(round.isActive)
        XCTAssertFalse(round.isInProgress)
    }

    func testTimelineStartsOnFirstHoleAtRoundDate() {
        let date = Date(timeIntervalSince1970: 1_000_000)
        let round = Round(date: date, courseSelection: .test)

        XCTAssertEqual(round.holeStarts.count, round.lastHoleIndex + 1)
        XCTAssertEqual(round.startedHoles, [0])
        XCTAssertEqual(round.holeStarts[0], date)
    }

    func testStartingAndEndingRoundsAreInProgressButNotActive() {
        for status in [RoundStatus.starting, .ending] {
            let round = Round(status: status, courseSelection: .test)
            XCTAssertFalse(round.isActive)
            XCTAssertTrue(round.isInProgress)
        }
    }

    func testAddStroke() {
        var round = Round(courseSelection: .test)
        let stroke = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))

        round.addStroke(stroke, toHoleIndex: 0)

        XCTAssertEqual(round.displayHoleStrokes.count, 1)
        XCTAssertEqual(round.displayHoleStrokes[0].id, stroke.id)
    }

    func testAddMultipleStrokes() {
        var round = Round(courseSelection: .test)
        let stroke1 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        let stroke2 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0))

        round.addStroke(stroke1, toHoleIndex: 0)
        round.addStroke(stroke2, toHoleIndex: 0)

        XCTAssertEqual(round.displayHoleStrokes.count, 2)
        XCTAssertEqual(round.displayHoleStrokes[0].id, stroke1.id)
        XCTAssertEqual(round.displayHoleStrokes[1].id, stroke2.id)
    }

    func testEnd() {
        var round = Round(courseSelection: .test)
        XCTAssertTrue(round.isActive)

        let endedAt = Date(timeIntervalSince1970: 1_000_000)
        round.end(at: endedAt)
        XCTAssertFalse(round.isActive)
        XCTAssertEqual(round.status, .ended)
        XCTAssertEqual(round.endedAt, endedAt)
    }

    func testEndKeepsEarlierEndTime() {
        var round = Round(courseSelection: .test)
        let first = Date(timeIntervalSince1970: 1_000_000)
        round.endedAt = first

        round.end(at: first.addingTimeInterval(60))

        XCTAssertEqual(round.endedAt, first)
    }

    func testRoundSurvivesSaving() throws {
        var round = Round(courseSelection: .test)
        let stroke = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.45, longitude: -112.07))
        round.addStroke(stroke, toHoleIndex: 0)
        round.setPlayingHole(3, at: round.date.addingTimeInterval(600))

        let decoded = try saved(round)

        XCTAssertEqual(decoded.id, round.id)
        XCTAssertEqual(decoded.date, round.date)
        XCTAssertEqual(decoded.displayHoleStrokes.count, 1)
        XCTAssertEqual(decoded.displayHoleStrokes[0].id, stroke.id)
        assertSameContent(decoded, round)
    }

    func testEndedRoundSurvivesSaving() throws {
        var round = Round(courseSelection: .test)
        round.lastSeq = 41
        round.endConfirmed = true
        round.end(at: Date(timeIntervalSince1970: 1_000_000))

        let decoded = try saved(round)

        XCTAssertFalse(decoded.isActive)
        assertSameContent(decoded, round)
    }

    // MARK: - Display hole

    func testDisplayHoleStartsOnTheFirstHoleAtRoundDate() {
        let date = Date(timeIntervalSince1970: 1_000_000)
        let round = Round(date: date, courseSelection: .test)

        XCTAssertEqual(round.displayHoleNumber, 1)
        XCTAssertEqual(round.displayHole, DisplayHole(holeIndex: 0, changedAt: date))
    }

    func testSetDisplayHoleShowsTheHoleAndLeavesTheTimelineAlone() {
        var round = Round(courseSelection: .test)
        let when = round.date.addingTimeInterval(600)

        XCTAssertTrue(round.setDisplayHole(5, at: when))

        XCTAssertEqual(round.displayHole, DisplayHole(holeIndex: 5, changedAt: when))
        XCTAssertEqual(round.startedHoles, [0])
        XCTAssertEqual(round.holes.count, 1)
    }

    func testSetDisplayHoleIgnoresTheSameHoleAndHolesOffTheCourse() {
        var round = Round(courseSelection: .test)
        round.setDisplayHole(2, at: round.date.addingTimeInterval(600))

        XCTAssertFalse(round.setDisplayHole(2, at: round.date.addingTimeInterval(700)))
        XCTAssertFalse(round.setDisplayHole(-1, at: round.date.addingTimeInterval(700)))
        XCTAssertFalse(round.setDisplayHole(round.lastHoleIndex + 1, at: round.date.addingTimeInterval(700)))
        XCTAssertTrue(round.setDisplayHole(round.lastHoleIndex, at: round.date.addingTimeInterval(700)))
    }

    func testPickedDisplayHoleIsHeldForTheHoldTime() {
        var round = Round(courseSelection: .test)
        let when = round.date.addingTimeInterval(600)

        round.setDisplayHole(1, at: when)
        XCTAssertFalse(round.isDisplayHoleHeld(at: when))

        round.setDisplayHole(2, at: when, holds: true)
        XCTAssertTrue(round.isDisplayHoleHeld(at: when.addingTimeInterval(DisplayHole.holdTime - 1)))
        XCTAssertFalse(round.isDisplayHoleHeld(at: when.addingTimeInterval(DisplayHole.holdTime)))
    }

    func testHoldDisplayHoleRestartsTheHoldAndKeepsTheHole() {
        var round = Round(courseSelection: .test)
        let when = round.date.addingTimeInterval(600)
        round.setDisplayHole(2, at: when, holds: true)
        let changedAt = round.displayHole.changedAt

        XCTAssertTrue(round.holdDisplayHole(at: when.addingTimeInterval(20)))

        XCTAssertEqual(round.displayHoleIndex, 2)
        XCTAssertEqual(round.displayHole.changedAt, changedAt)
        XCTAssertTrue(round.isDisplayHoleHeld(at: when.addingTimeInterval(DisplayHole.holdTime + 19)))
        // An earlier time does not shorten it
        XCTAssertFalse(round.holdDisplayHole(at: when))
    }

    func testDisplayHoleStrokes() {
        let stroke1 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        let stroke2 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0))
        var round = Round(holes: [RoundHole(strokes: [stroke1]), RoundHole(strokes: [stroke2])], courseSelection: .test)
        round.setDisplayHole(1, at: round.date.addingTimeInterval(600))

        XCTAssertEqual(round.displayHoleStrokes.map(\.id), [stroke2.id])
        // A hole play has not reached has no strokes
        round.setDisplayHole(7, at: round.date.addingTimeInterval(700))
        XCTAssertTrue(round.displayHoleStrokes.isEmpty)
    }

    // MARK: - Playing hole

    func testPlayingHoleStartsOnTheFirstHole() {
        let round = Round(courseSelection: .test)

        XCTAssertEqual(round.playingHoleIndex, 0)
        XCTAssertEqual(round.playingHoleNumber, 1)
    }

    func testSetPlayingHoleLeavesTheDisplayHoleAndTheTimelineAlone() {
        let round = Round(courseSelection: .test)

        XCTAssertTrue(round.setPlayingHole(5, at: round.date.addingTimeInterval(600)))

        XCTAssertEqual(round.playingHoleIndex, 5)
        XCTAssertEqual(round.playingHoleNumber, 6)
        XCTAssertEqual(round.displayHoleIndex, 0)
        XCTAssertEqual(round.startedHoles, [0])
        XCTAssertEqual(round.holes.count, 1)
    }

    func testSetDisplayHoleLeavesThePlayingHoleAlone() {
        let round = Round(courseSelection: .test)

        round.setDisplayHole(3, at: round.date.addingTimeInterval(600), holds: true)

        XCTAssertEqual(round.playingHoleIndex, 0)
    }

    func testSetPlayingHoleIgnoresTheSameHoleAndHolesOffTheCourse() {
        let round = Round(courseSelection: .test)
        let later = round.date.addingTimeInterval(600)
        round.setPlayingHole(2, at: later)

        XCTAssertFalse(round.setPlayingHole(2, at: later))
        XCTAssertFalse(round.setPlayingHole(-1, at: later))
        XCTAssertFalse(round.setPlayingHole(round.lastHoleIndex + 1, at: later))
        XCTAssertEqual(round.playingHoleChanges, [PlayingHoleChange(holeIndex: 2, changedAt: later)],
                       "A change that is refused is not kept")
        XCTAssertTrue(round.setPlayingHole(round.lastHoleIndex, at: later))
    }

    func testThePlayingHoleAtATimeFollowsItsChanges() {
        let round = Round(courseSelection: .test)
        func after(_ seconds: TimeInterval) -> Date { round.date.addingTimeInterval(seconds) }
        XCTAssertEqual(round.playingHoleIndex(at: after(300)), 0, "The round starts on the first hole")

        round.setPlayingHole(1, at: after(600))
        round.setPlayingHole(2, at: after(1200))

        XCTAssertEqual(round.playingHoleChanges, [PlayingHoleChange(holeIndex: 1, changedAt: after(600)),
                                                  PlayingHoleChange(holeIndex: 2, changedAt: after(1200))])
        XCTAssertEqual(round.playingHoleIndex(at: after(0)), 0)
        XCTAssertEqual(round.playingHoleIndex(at: after(599)), 0)
        XCTAssertEqual(round.playingHoleIndex(at: after(600)), 1)
        XCTAssertEqual(round.playingHoleIndex(at: after(1199)), 1, "The last putt of hole 2, asked about on hole 3")
        XCTAssertEqual(round.playingHoleIndex(at: after(1200)), 2)
        XCTAssertEqual(round.playingHoleIndex(at: after(5000)), 2)
    }

    func testAHolePickedLaterLeavesEarlierTimesOnTheirHole() {
        let round = Round(courseSelection: .test)
        func after(_ seconds: TimeInterval) -> Date { round.date.addingTimeInterval(seconds) }
        // The watch moved on too early, and the player tapped back
        round.setPlayingHole(1, at: after(600))
        round.setPlayingHole(0, at: after(700))

        XCTAssertEqual(round.playingHoleIndex(at: after(650)), 1, "A shot hit before the tap keeps its hole")
        XCTAssertEqual(round.playingHoleIndex(at: after(700)), 0)
        XCTAssertEqual(round.playingHoleIndex, 0)
    }

    func testWasPlayingAHoleDuringAStretchOfTime() {
        let round = Round(courseSelection: .test)
        func after(_ seconds: TimeInterval) -> Date { round.date.addingTimeInterval(seconds) }
        round.setPlayingHole(1, at: after(600))
        round.setPlayingHole(2, at: after(1200))

        XCTAssertTrue(round.wasPlayingHole(0, from: after(100), to: after(200)))
        XCTAssertFalse(round.wasPlayingHole(1, from: after(100), to: after(200)))
        // A stop that began just before the hole changed is on both holes
        XCTAssertTrue(round.wasPlayingHole(0, from: after(590), to: after(700)))
        XCTAssertTrue(round.wasPlayingHole(1, from: after(590), to: after(700)))
        XCTAssertFalse(round.wasPlayingHole(2, from: after(590), to: after(700)))
        XCTAssertTrue(round.wasPlayingHole(1, from: after(700), to: after(800)))
        XCTAssertFalse(round.wasPlayingHole(0, from: after(700), to: after(800)))
        XCTAssertTrue(round.wasPlayingHole(2, from: after(1300), to: after(1400)))
    }

    func testAChangeTimedJustBeforeTheLastOneStillWins() {
        let round = Round(courseSelection: .test)
        func after(_ seconds: TimeInterval) -> Date { round.date.addingTimeInterval(seconds) }
        // An arrow tap, then a GPS change from a fix that is a moment older than the tap
        round.setPlayingHole(4, at: after(600))
        round.setPlayingHole(5, at: after(599))

        XCTAssertEqual(round.playingHoleIndex(at: after(599.5)), 5)
        XCTAssertEqual(round.playingHoleIndex(at: after(700)), 5)
        XCTAssertEqual(round.playingHoleIndex, 5)
    }

    func testPlayingHoleStrokesAndCourseHole() {
        let stroke1 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        let stroke2 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0))
        let round = Round(holes: [RoundHole(strokes: [stroke1]), RoundHole(strokes: [stroke2])], courseSelection: .test)
        round.setPlayingHole(1, at: round.date.addingTimeInterval(600))

        XCTAssertEqual(round.playingHoleStrokes.map(\.id), [stroke2.id])
        XCTAssertEqual(round.playingCourseHole?.number, 2)
        // A hole play has not reached has no strokes
        round.setPlayingHole(7, at: round.date.addingTimeInterval(700))
        XCTAssertTrue(round.playingHoleStrokes.isEmpty)
    }

    // MARK: - Hole timeline

    func testStartHoleAddsAStartAndAppendsHoles() {
        var round = Round(courseSelection: .test)
        round.addStroke(Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0)), toHoleIndex: 0)

        let changed = round.startHole(1, at: round.date.addingTimeInterval(600))

        XCTAssertTrue(changed)
        XCTAssertEqual(round.holes.count, 2)
        XCTAssertEqual(round.startedHoles, [0, 1])
        XCTAssertEqual(round.displayHoleIndex, 0) // the timeline does not move the display
    }

    func testStartHoleCanSkipAhead() {
        var round = Round(courseSelection: .test)

        round.startHole(6, at: round.date.addingTimeInterval(600))

        XCTAssertEqual(round.startedHoles, [0, 6])
        XCTAssertEqual(round.holes.count, 7)
    }

    func testStartHoleIgnoresAHoleThatHasAStart() {
        var round = Round(courseSelection: .test)
        round.startHole(3, at: round.date.addingTimeInterval(600))

        XCTAssertFalse(round.startHole(0, at: round.date.addingTimeInterval(1200)))
        XCTAssertFalse(round.startHole(3, at: round.date.addingTimeInterval(1200)))
        XCTAssertEqual(round.startedHoles, [0, 3])
    }

    func testStartHoleMustFitBetweenTheHolesAroundIt() {
        var round = Round(courseSelection: .test)
        round.startHole(3, at: round.date.addingTimeInterval(600))

        // An earlier hole before hole 4's start fits in
        XCTAssertTrue(round.startHole(1, at: round.date.addingTimeInterval(300)))
        // An earlier hole after hole 4's start, or a later hole before it, does not
        XCTAssertFalse(round.startHole(2, at: round.date.addingTimeInterval(900)))
        XCTAssertFalse(round.startHole(5, at: round.date.addingTimeInterval(400)))
        XCTAssertEqual(round.startedHoles, [0, 1, 3])
        XCTAssertEqual(round.holeStarts.compactMap { $0 }, [0, 300, 600].map { round.date.addingTimeInterval($0) })
    }

    func testStartHoleDoesNotPassLastHole() {
        var round = Round(courseSelection: .test)

        XCTAssertFalse(round.startHole(Round.maxHoles, at: round.date.addingTimeInterval(600)))
        XCTAssertTrue(round.startHole(Round.maxHoles - 1, at: round.date.addingTimeInterval(600)))
        XCTAssertEqual(round.holes.count, Round.maxHoles)
    }

    func testStrokeHitStartsAHoleWithNoStart() {
        var round = Round(courseSelection: .test)

        XCTAssertTrue(round.strokeHit(onHole: 2, at: round.date.addingTimeInterval(600)))

        XCTAssertEqual(round.startedHoles, [0, 2])
        XCTAssertEqual(round.startOfHole(2), round.date.addingTimeInterval(600))
    }

    func testLaterStrokeHitLeavesTheStartAlone() {
        var round = Round(courseSelection: .test)
        round.strokeHit(onHole: 2, at: round.date.addingTimeInterval(600))

        XCTAssertFalse(round.strokeHit(onHole: 2, at: round.date.addingTimeInterval(700)))
        XCTAssertEqual(round.startOfHole(2), round.date.addingTimeInterval(600))
    }

    func testEarlierStrokeHitMovesTheStartBack() {
        var round = Round(courseSelection: .test)
        round.holeStarts[2] = round.date.addingTimeInterval(600)

        XCTAssertTrue(round.strokeHit(onHole: 2, at: round.date.addingTimeInterval(500)))

        XCTAssertEqual(round.startOfHole(2), round.date.addingTimeInterval(500))
    }

    func testStrokeHitDoesNotMoveAStartBeforeTheHoleBeforeIt() {
        var round = Round(courseSelection: .test)
        round.strokeHit(onHole: 1, at: round.date.addingTimeInterval(300))
        round.strokeHit(onHole: 2, at: round.date.addingTimeInterval(600))

        XCTAssertFalse(round.strokeHit(onHole: 2, at: round.date.addingTimeInterval(300)))
        XCTAssertFalse(round.strokeHit(onHole: 2, at: round.date.addingTimeInterval(200)))
        XCTAssertEqual(round.holeStarts.compactMap { $0 }, [0, 300, 600].map { round.date.addingTimeInterval($0) })
    }

    func testStrokeHitOnTheFirstHoleChangesNothing() {
        var round = Round(courseSelection: .test)

        XCTAssertFalse(round.strokeHit(onHole: 0, at: round.date.addingTimeInterval(-10)))
        XCTAssertFalse(round.strokeHit(onHole: 0, at: round.date.addingTimeInterval(10)))
        XCTAssertEqual(round.startOfHole(0), round.date)
    }

    func testHoleIndexAtUsesTimeline() {
        var round = Round(courseSelection: .test)
        round.startHole(1, at: round.date.addingTimeInterval(600))
        round.startHole(2, at: round.date.addingTimeInterval(1200))

        XCTAssertEqual(round.holeIndex(at: round.date.addingTimeInterval(-10)), 0)
        XCTAssertEqual(round.holeIndex(at: round.date.addingTimeInterval(599)), 0)
        XCTAssertEqual(round.holeIndex(at: round.date.addingTimeInterval(600)), 1)
        XCTAssertEqual(round.holeIndex(at: round.date.addingTimeInterval(5000)), 2)
    }

    func testPossibleHolesReachTheNextStart() {
        var round = Round(courseSelection: .test)
        round.addStroke(Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0),
                               hitAt: round.date.addingTimeInterval(300)), toHoleIndex: 0)
        round.startHole(3, at: round.date.addingTimeInterval(600))

        // Holes 2 and 3 have no start yet, so a moment before hole 4 can be on holes 1 to 3
        XCTAssertEqual(round.possibleHoles(at: round.date.addingTimeInterval(-10)), 0...2)
        // After hole 1's last stroke it can also be on hole 4, whose earlier strokes may not be in yet
        XCTAssertEqual(round.possibleHoles(at: round.date.addingTimeInterval(599)), 0...3)
        XCTAssertEqual(round.possibleHoles(at: round.date.addingTimeInterval(600)), 3...round.lastHoleIndex)
    }

    func testTheTeeShotStaysOnTheHoleWhenTheSecondShotIsAddedFirst() {
        let round = Round(courseSelection: .test)
        let spot = CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0)
        let putt = round.date.addingTimeInterval(10 * 60)
        let teeShot = round.date.addingTimeInterval(15 * 60)
        let secondShot = round.date.addingTimeInterval(20 * 60)
        round.addStroke(Stroke(coordinate: spot, hitAt: putt), toHoleIndex: 0)
        round.addStroke(Stroke(coordinate: spot, hitAt: secondShot), toHoleIndex: 1)
        round.strokeHit(onHole: 1, at: secondShot)

        XCTAssertEqual(round.startOfHole(1), secondShot)
        XCTAssertEqual(round.possibleHoles(at: putt.addingTimeInterval(-60)), 0...0)
        XCTAssertEqual(round.possibleHoles(at: teeShot), 0...1)

        // The tee shot added later moves the start back to it
        round.addStroke(Stroke(coordinate: spot, hitAt: teeShot), toHoleIndex: 1)
        round.strokeHit(onHole: 1, at: teeShot)

        XCTAssertEqual(round.startOfHole(1), teeShot)
        XCTAssertEqual(round.possibleHoles(at: teeShot), 1...round.lastHoleIndex)
    }

    // MARK: - Starts that follow strokes

    /// A round with hole 2's strokes hit at `minutes` after the round's start, and hole 2 started
    /// at the first of them.
    private func roundWithHole2Strokes(_ minutes: [Double]) -> Round {
        let round = Round(courseSelection: .test)
        for minute in minutes {
            let hitAt = round.date.addingTimeInterval(minute * 60)
            round.addStroke(Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0), hitAt: hitAt),
                            toHoleIndex: 2)
            round.strokeHit(onHole: 2, at: hitAt)
        }
        return round
    }

    func testRestartHoleClearsTheStartOfAHoleWithNoStrokes() {
        let round = roundWithHole2Strokes([10])
        round.holes[2].strokes.removeAll()

        XCTAssertTrue(round.restartHole(2, hitTime: \.hitAt))

        XCTAssertNil(round.startOfHole(2))
        XCTAssertEqual(round.possibleHoles(at: round.date.addingTimeInterval(600)), 0...round.lastHoleIndex)
    }

    func testRestartHoleMovesTheStartToTheEarliestStrokeLeft() {
        let round = roundWithHole2Strokes([10, 15, 20])
        round.holes[2].strokes.removeFirst()

        XCTAssertTrue(round.restartHole(2, hitTime: \.hitAt))

        XCTAssertEqual(round.startOfHole(2), round.date.addingTimeInterval(15 * 60))
    }

    func testRestartHoleWithAStrokeOfUnknownTimeChangesNothing() {
        let round = roundWithHole2Strokes([10, 15])
        round.holes[2].strokes.removeFirst()
        round.holes[2].strokes.append(Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0)))

        XCTAssertFalse(round.restartHole(2, hitTime: \.hitAt))

        XCTAssertEqual(round.startOfHole(2), round.date.addingTimeInterval(10 * 60))
    }

    func testRestartHoleNeverChangesTheRoundStart() {
        let round = Round(courseSelection: .test)

        XCTAssertFalse(round.restartHole(0, hitTime: \.hitAt))

        XCTAssertEqual(round.startOfHole(0), round.date)
    }

    func testRestartHoleKeepsTheHolesInOrder() {
        let round = roundWithHole2Strokes([10, 30])
        round.startHole(3, at: round.date.addingTimeInterval(20 * 60))
        round.holes[2].strokes.removeFirst()

        // Hole 2's next stroke is after hole 3's start, so hole 2 keeps its start
        XCTAssertFalse(round.restartHole(2, hitTime: \.hitAt))
        XCTAssertEqual(round.startOfHole(2), round.date.addingTimeInterval(10 * 60))
    }

    func testAClearedHoleStartsAgain() {
        let round = roundWithHole2Strokes([10])
        round.holes[2].strokes.removeAll()
        round.restartHole(2, hitTime: \.hitAt)

        XCTAssertTrue(round.strokeHit(onHole: 2, at: round.date.addingTimeInterval(12 * 60)))

        XCTAssertEqual(round.startedHoles, [0, 2])
        XCTAssertEqual(round.startOfHole(2), round.date.addingTimeInterval(12 * 60))
    }

    func testAllStrokes() {
        let stroke1 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        let stroke2 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0))
        let hole1 = RoundHole(strokes: [stroke1])
        let hole2 = RoundHole(strokes: [stroke2])
        let round = Round(holes: [hole1, hole2], courseSelection: .test)

        XCTAssertEqual(round.allStrokes.count, 2)
    }

    func testStrokeCountAddsTheHolesWithTheirPenaltyStrokes() {
        let coordinate = CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0)
        let hole1 = RoundHole(strokes: [Stroke(coordinate: coordinate), Stroke(coordinate: coordinate, penaltyStrokes: 1)])
        let hole2 = RoundHole(strokes: [Stroke(coordinate: coordinate, penaltyStrokes: 1)])
        let round = Round(holes: [hole1, hole2], courseSelection: .test)

        XCTAssertEqual(round.strokeCount, 5)
    }

    func testHoleIndexContaining() {
        let stroke1 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        let stroke2 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0))
        let hole1 = RoundHole(strokes: [stroke1])
        let hole2 = RoundHole(strokes: [stroke2])
        let round = Round(holes: [hole1, hole2], courseSelection: .test)

        XCTAssertEqual(round.holeIndex(containing: stroke1.id), 0)
        XCTAssertEqual(round.holeIndex(containing: stroke2.id), 1)
        XCTAssertNil(round.holeIndex(containing: UUID()))
    }

    func testEndTrimsTrailingEmptyHoles() {
        let stroke = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        var round = Round(holes: [RoundHole(strokes: [stroke]), RoundHole(), RoundHole()], courseSelection: .test)

        round.end(at: Date())

        XCTAssertEqual(round.holes.count, 1)
        XCTAssertFalse(round.isActive)
    }

    func testEndPreservesNonEmptyHoles() {
        let stroke1 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        let stroke2 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0))
        var round = Round(holes: [RoundHole(strokes: [stroke1]), RoundHole(strokes: [stroke2])], courseSelection: .test)

        round.end(at: Date())

        XCTAssertEqual(round.holes.count, 2)
    }

    func testStrokesSnapshotHoldsEveryHole() {
        let stroke1 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        let stroke2 = Stroke(coordinate: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0))
        var round = Round(holes: [RoundHole(strokes: [stroke1]), RoundHole(strokes: [stroke2])], courseSelection: .test)
        round.strokesVersion = 7

        let snapshot = round.strokesSnapshot

        XCTAssertEqual(snapshot.roundID, round.id)
        XCTAssertEqual(snapshot.version, 7)
        XCTAssertEqual(snapshot.holes, [[stroke1], [stroke2]])
    }

    // MARK: - Course data

    private func makeCourseSelection() -> CourseSelection {
        let greenFeature = Feature(id: 1, type: .green, polygon: [
            Coordinate(lat: 33.0, lon: -112.0),
            Coordinate(lat: 33.0, lon: -112.002),
            Coordinate(lat: 33.002, lon: -112.002),
            Coordinate(lat: 33.002, lon: -112.0),
            Coordinate(lat: 33.0, lon: -112.0),
        ])
        let hole1 = Hole(number: 1, par: 4, features: [1])
        let hole2 = Hole(number: 2, par: 3, features: [1])
        let subCourse = SubCourse(name: "Front", holes: [hole1, hole2])
        let location = CourseLocation(address: "", city: "Phoenix", state: "AZ", country: "US",
                                      coordinate: Coordinate(lat: 33.0, lon: -112.0))
        let course = Course(name: "Test Course", clubName: "Test Club",
                            location: location, features: [greenFeature], subCourses: [subCourse])
        return CourseSelection(course: course, selectedSubCourseIndices: [0])
    }

    func testRoundWithCourseData() {
        let selection = makeCourseSelection()
        let round = Round(courseSelection: selection)

        XCTAssertEqual(round.course.name, "Test Course")
        XCTAssertEqual(round.courseSelection.selectedSubCourseIndices, [0])
    }

    func testCourseSelectionSurvivesSaving() throws {
        let selection = makeCourseSelection()
        let round = Round(courseSelection: selection)

        let decoded = try saved(round)

        XCTAssertEqual(decoded.courseSelection, selection)
        XCTAssertEqual(decoded.course.name, "Test Course")
        XCTAssertEqual(decoded.courseSelection.orderedHoles.count, 2)
    }

    func testDisplayCourseHole() {
        let selection = makeCourseSelection()
        var round = Round(courseSelection: selection)

        XCTAssertEqual(round.displayCourseHole?.id, 1)
        XCTAssertEqual(round.displayCourseHole?.par, 4)

        round.setDisplayHole(1, at: round.date.addingTimeInterval(600))

        XCTAssertEqual(round.displayCourseHole?.id, 2)
        XCTAssertEqual(round.displayCourseHole?.par, 3)

        // The course's last hole is the last one that can be shown or started
        XCTAssertEqual(round.lastHoleIndex, 1)
        XCTAssertFalse(round.setDisplayHole(2, at: round.date.addingTimeInterval(1200)))
        XCTAssertFalse(round.startHole(2, at: round.date.addingTimeInterval(1200)))
        XCTAssertNil(round.courseHole(at: 2))
    }

    /// `@Query` reads the change history after each save. SwiftData crashes reading it for an
    /// optional value inside a struct it splits into columns, so every stored value is changed here.
    func testChangeHistoryReadsAfterEveryValueChanges() throws {
        let context = ModelContext(Storage.inMemoryContainer())
        let round = Round(courseSelection: PathCourse.selection.with(tee: "Blue"))
        context.insert(round)
        try context.save()

        round.status = .ended
        round.endedAt = round.date.addingTimeInterval(3600)
        round.courseSelection = PathCourse.selection
        round.setDisplayHole(1, at: round.date.addingTimeInterval(600))
        round.addCenterPins()
        round.addStroke(Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0),
                               hitAt: round.date.addingTimeInterval(700)), toHoleIndex: 1)
        round.strokeHit(onHole: 1, at: round.date.addingTimeInterval(700))
        try context.save()

        XCTAssertEqual(try context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).count, 2)
    }

    func testRoundWithMultipleHolesSurvivesSaving() throws {
        var round = Round(courseSelection: .test)
        round.addStroke(Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0)), toHoleIndex: 0)
        round.startHole(1, at: round.date.addingTimeInterval(600))
        round.addStroke(Stroke(coordinate: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0)), toHoleIndex: 1)
        round.setDisplayHole(1, at: round.date.addingTimeInterval(700))

        let decoded = try saved(round)

        XCTAssertEqual(decoded.holes.count, 2)
        XCTAssertEqual(decoded.holeStarts, round.holeStarts)
        XCTAssertEqual(decoded.displayHole, round.displayHole)
        XCTAssertEqual(decoded.holes[0].strokes.count, 1)
        XCTAssertEqual(decoded.holes[1].strokes.count, 1)
    }

    // MARK: - Course name shortening

    func testShortenGolfCourse() {
        XCTAssertEqual(Round.shortenCourseName("Broadlands Golf Course"), "Broadlands GC")
    }

    func testShortenGolfClub() {
        XCTAssertEqual(Round.shortenCourseName("Pine Valley Golf Club"), "Pine Valley GC")
    }

    func testShortenGolfResort() {
        XCTAssertEqual(Round.shortenCourseName("Omni Interlocken Golf Resort"), "Omni Interlocken GC")
    }

    func testShortenResort() {
        XCTAssertEqual(Round.shortenCourseName("Pebble Beach Resort"), "Pebble Beach Resort")
    }

    func testShortenCountryClub() {
        XCTAssertEqual(Round.shortenCourseName("Augusta National Country Club"), "Augusta National CC")
    }

    func testShortenStripThe() {
        XCTAssertEqual(Round.shortenCourseName("The Olympic Club"), "Olympic Club")
    }

    func testShortenStripTheClubAt() {
        XCTAssertEqual(Round.shortenCourseName("The Club at Pradera"), "Pradera")
    }

    func testShortenCombinedPrefixAndSuffix() {
        XCTAssertEqual(Round.shortenCourseName("The Broadlands Golf Course"), "Broadlands GC")
    }

    func testShortenNoChange() {
        XCTAssertEqual(Round.shortenCourseName("Pebble Beach"), "Pebble Beach")
    }

    func testShortenEmptyString() {
        XCTAssertEqual(Round.shortenCourseName(""), "")
    }

    func testShortenTheCountryClub() {
        XCTAssertEqual(Round.shortenCourseName("The Country Club"), "CC")
    }

    func testShortenCaseInsensitive() {
        XCTAssertEqual(Round.shortenCourseName("the broadlands golf course"), "broadlands GC")
    }

    // MARK: - Duplicate stroke detection

    func testAddStrokeToHoleIgnoresDuplicate() {
        var round = Round(courseSelection: .test)
        let stroke = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        round.addStroke(stroke, toHoleIndex: 0)
        round.addStroke(stroke, toHoleIndex: 0) // same UUID

        XCTAssertEqual(round.holes[0].strokes.count, 1)
    }

    func testAddStrokeToHoleIgnoresDuplicateAcrossHoles() {
        var round = Round(holes: [RoundHole(), RoundHole()], courseSelection: .test)
        let stroke = Stroke(coordinate: CLLocationCoordinate2D(latitude: 33.0, longitude: -112.0))
        round.addStroke(stroke, toHoleIndex: 0)
        round.addStroke(stroke, toHoleIndex: 1) // same UUID, different hole

        XCTAssertEqual(round.holes[0].strokes.count, 1)
        XCTAssertEqual(round.holes[1].strokes.count, 0)
    }

    // MARK: - Pins

    private func onGreen(_ hole: Int, north: Double = 0, east: Double = 0) -> CLLocationCoordinate2D {
        let green = PathCourse.greens[hole]
        return PathCourse.coordinate(north: green.north + north, east: green.east + east).clLocation.coordinate
    }

    func testSetPinOnTheGreen() {
        var round = Round(courseSelection: PathCourse.selection)
        let when = round.date.addingTimeInterval(600)

        XCTAssertTrue(round.setPin(onGreen(1, north: 5), onHole: 1, at: when))

        XCTAssertEqual(round.pin(onHole: 1), PinLocation(coordinate: onGreen(1, north: 5), setAt: when))
        XCTAssertNil(round.pin(onHole: 0))
    }

    func testSetPinOffTheGreenIsRefused() {
        var round = Round(courseSelection: PathCourse.selection)

        // 20 m past the edge of a 30 m green
        XCTAssertFalse(round.setPin(onGreen(1, north: 35), onHole: 1, at: round.date))
        // On another hole's green
        XCTAssertFalse(round.setPin(onGreen(0), onHole: 1, at: round.date))
        XCTAssertEqual(round.pins, [nil, nil, nil])
    }

    func testSetPinWithoutAGreenIsRefused() {
        var round = Round(courseSelection: .test)

        XCTAssertFalse(round.setPin(CLLocationCoordinate2D(latitude: 39, longitude: -105), onHole: 0, at: round.date))
    }

    func testSetPinAgainReplacesIt() {
        var round = Round(courseSelection: PathCourse.selection)
        round.setPin(onGreen(0), onHole: 0, at: round.date)

        round.setPin(onGreen(0, east: 10), onHole: 0, at: round.date.addingTimeInterval(60))

        XCTAssertEqual(round.pins.compactMap { $0 }.count, 1)
        XCTAssertEqual(round.pin(onHole: 0)?.coordinate.longitude, onGreen(0, east: 10).longitude)
    }

    func testMergePinsTakesTheLaterPinPerHole() {
        var round = Round(courseSelection: PathCourse.selection)
        let now = round.date
        round.setPin(onGreen(0), onHole: 0, at: now.addingTimeInterval(100))
        let older = PinLocation(coordinate: onGreen(0, east: 5), setAt: now.addingTimeInterval(50))
        let newHole = PinLocation(coordinate: onGreen(2), setAt: now)

        XCTAssertTrue(round.mergePins(round.pinsByHole([0: older, 2: newHole])))

        XCTAssertEqual(round.pin(onHole: 0)?.setAt, now.addingTimeInterval(100))
        XCTAssertEqual(round.pin(onHole: 2), newHole)
        XCTAssertFalse(round.mergePins(round.pins))

        let later = PinLocation(coordinate: onGreen(0, east: 5), setAt: now.addingTimeInterval(200))
        XCTAssertTrue(round.mergePins(round.pinsByHole([0: later])))
        XCTAssertEqual(round.pin(onHole: 0), later)
    }

    func testPinsSurviveSaving() throws {
        var round = Round(courseSelection: PathCourse.selection)
        round.setPin(onGreen(1), onHole: 1, at: Date(timeIntervalSince1970: 1_700_000_000))

        let decoded = try saved(round)

        assertSameContent(decoded, round)
    }

    func testPinMergeTable() {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let spot = CLLocationCoordinate2D(latitude: 40, longitude: -105)
        func pin(_ source: PinSource, _ offset: TimeInterval = 0) -> PinLocation {
            PinLocation(coordinate: spot, setAt: at.addingTimeInterval(offset), source: source)
        }

        // A center pin never replaces anything
        XCTAssertFalse(pin(.center).isReplaced(by: pin(.center, 10)))
        XCTAssertFalse(pin(.shared).isReplaced(by: pin(.center, 10)))
        XCTAssertFalse(pin(.set).isReplaced(by: pin(.center, 10)))
        // A center pin is replaced by any real pin, even an older one
        XCTAssertTrue(pin(.center).isReplaced(by: pin(.shared, -10)))
        XCTAssertTrue(pin(.center).isReplaced(by: pin(.set, -10)))
        // A shared pin is replaced by a set pin or another shared pin: a fetch returns the current one
        XCTAssertTrue(pin(.shared).isReplaced(by: pin(.set, -10)))
        XCTAssertTrue(pin(.shared).isReplaced(by: pin(.shared, -10)))
        // A set pin is never replaced by a shared pin; only a later set pin from the other device
        XCTAssertFalse(pin(.set).isReplaced(by: pin(.shared, 10)))
        XCTAssertTrue(pin(.set).isReplaced(by: pin(.set, 10)))
        XCTAssertFalse(pin(.set).isReplaced(by: pin(.set, -10)))
        XCTAssertFalse(pin(.set).isReplaced(by: pin(.set)))
    }

    func testCenterPinsForHolesWithAGreenAndNoPin() {
        var round = Round(courseSelection: PathCourse.selection)
        round.setPin(onGreen(1, north: 5), onHole: 1, at: round.date)

        XCTAssertTrue(round.addCenterPins())

        XCTAssertEqual(round.pins.compactMap { $0 }.count, 3)
        XCTAssertEqual(round.pin(onHole: 0)?.source, .center)
        XCTAssertEqual(round.pin(onHole: 0)?.latitude ?? 0, onGreen(0).latitude, accuracy: 1e-6)
        XCTAssertEqual(round.pin(onHole: 1)?.source, .set)
        XCTAssertFalse(round.addCenterPins())
    }

    func testTargetIsThePinOrTheGreenCenter() {
        var round = Round(courseSelection: PathCourse.selection)
        XCTAssertEqual(round.targetCoordinate(holeIndex: 0)?.latitude ?? 0, onGreen(0).latitude, accuracy: 1e-6)
        XCTAssertFalse(round.hasKnownPin(holeIndex: 0))

        round.addCenterPins()
        XCTAssertFalse(round.hasKnownPin(holeIndex: 0))

        round.setPin(onGreen(0, north: 8), onHole: 0, at: round.date.addingTimeInterval(60))
        XCTAssertEqual(round.targetCoordinate(holeIndex: 0)?.latitude, onGreen(0, north: 8).latitude)
        XCTAssertTrue(round.hasKnownPin(holeIndex: 0))

        round.mergePins(round.pinsByHole([1: PinLocation(coordinate: onGreen(1), setAt: round.date, source: .shared)]))
        XCTAssertTrue(round.hasKnownPin(holeIndex: 1))
        XCTAssertNil(Round(courseSelection: .test).targetCoordinate(holeIndex: 0))
    }

    func testHasSetPinOnlyForThePlayersOwnPin() {
        var round = Round(courseSelection: PathCourse.selection)
        XCTAssertFalse(round.hasSetPin(holeIndex: 0))

        round.addCenterPins()
        XCTAssertFalse(round.hasSetPin(holeIndex: 0))

        round.mergePins(round.pinsByHole([0: PinLocation(coordinate: onGreen(0), setAt: round.date, source: .shared)]))
        XCTAssertFalse(round.hasSetPin(holeIndex: 0))

        round.setPin(onGreen(0, north: 8), onHole: 0, at: round.date.addingTimeInterval(60))
        XCTAssertTrue(round.hasSetPin(holeIndex: 0))
        XCTAssertFalse(round.hasSetPin(holeIndex: 1))
    }

    func testNoCenterPinsWithoutGreens() {
        var round = Round(courseSelection: .test)

        XCTAssertFalse(round.addCenterPins())
        XCTAssertTrue(round.pins.allSatisfy { $0 == nil })
    }

    func testHoleKeyAndIndexFollowThePlayingOrder() {
        let fromTen = CourseSelection(course: CourseSelection.test.course, selectedSubCourseIndices: [0, 1], startHoleIndex: 9)

        XCTAssertEqual(fromTen.holeKey(at: 0)?.subCourse, "Back")
        XCTAssertEqual(fromTen.holeKey(at: 0)?.number, 1)
        XCTAssertNil(fromTen.holeKey(at: 18))
        XCTAssertEqual(fromTen.holeIndexes(subCourse: "Front", number: 1), [9])
        XCTAssertEqual(fromTen.holeIndexes(subCourse: "Front", number: 10), [])
        // The keys line up with the holes in playing order
        XCTAssertEqual(fromTen.orderedHoles.indices.compactMap { fromTen.holeKey(at: $0)?.number },
                       fromTen.orderedHoles.map(\.number))
    }

    // MARK: - Helpers for saving

    /// The round as read back after saving it, from a new context on a new store.
    private func saved(_ round: Round) throws -> Round {
        let container = Storage.inMemoryContainer()
        let context = ModelContext(container)
        context.insert(round)
        try context.save()
        let id = round.id
        let fetched = try ModelContext(container).fetch(FetchDescriptor<Round>(predicate: #Predicate { $0.id == id }))
        return try XCTUnwrap(fetched.first)
    }

    private func assertSameContent(_ a: Round, _ b: Round, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(a === b, "Compare a saved copy, not the same object", file: file, line: line)
        XCTAssertEqual(a.id, b.id, file: file, line: line)
        XCTAssertEqual(a.date, b.date, file: file, line: line)
        XCTAssertEqual(a.status, b.status, file: file, line: line)
        XCTAssertEqual(a.endedAt, b.endedAt, file: file, line: line)
        XCTAssertEqual(a.resumedFromEnd, b.resumedFromEnd, file: file, line: line)
        XCTAssertEqual(a.strokesVersion, b.strokesVersion, file: file, line: line)
        XCTAssertEqual(a.streamBase, b.streamBase, file: file, line: line)
        XCTAssertEqual(a.lastSeq, b.lastSeq, file: file, line: line)
        XCTAssertEqual(a.endConfirmed, b.endConfirmed, file: file, line: line)
        XCTAssertEqual(a.holes, b.holes, file: file, line: line)
        XCTAssertEqual(a.holeStarts, b.holeStarts, file: file, line: line)
        XCTAssertEqual(a.displayHole, b.displayHole, file: file, line: line)
        XCTAssertEqual(a.playingHoleIndex, b.playingHoleIndex, file: file, line: line)
        XCTAssertEqual(a.playingHoleChanges, b.playingHoleChanges, file: file, line: line)
        XCTAssertEqual(a.watchChangeNumber, b.watchChangeNumber, file: file, line: line)
        XCTAssertEqual(a.pendingWatchChanges, b.pendingWatchChanges, file: file, line: line)
        XCTAssertEqual(a.courseSelection, b.courseSelection, file: file, line: line)
        XCTAssertEqual(a.pins, b.pins, file: file, line: line)
    }
}
