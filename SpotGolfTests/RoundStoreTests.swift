import SwiftData
import XCTest
import CoreLocation
import CourseDataSwift
@testable import SpotGolf

@MainActor
final class RoundStoreTests: XCTestCase {

    private var container: ModelContainer!
    private var store: RoundStore!
    private var strokeChanges: [Round]!
    /// The round's strokes version when each stroke change was reported.
    private var strokeVersions: [Int]!

    override func setUp() async throws {
        try await super.setUp()
        container = Storage.inMemoryContainer()
        store = RoundStore(context: ModelContext(container))
        strokeChanges = []
        strokeVersions = []
        store.addListener { [weak self] event in
            switch event {
            case .strokesChanged(let round):
                self?.strokeChanges.append(round)
                self?.strokeVersions.append(round.strokesVersion)
            case .pinsChanged, .roundsChanged, .roundDeleted: break
            }
        }
    }

    override func tearDown() async throws {
        store = nil
        strokeChanges = nil
        strokeVersions = nil
        container = nil
        try await super.tearDown()
    }

    private func makeStroke(latitude: Double = 33.45, longitude: Double = -112.07, origin: StrokeOrigin = .manual,
                            hitAt: Date? = nil) -> Stroke {
        Stroke(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude), origin: origin, hitAt: hitAt)
    }

    /// Starts a round and returns its ID.
    private func startRound() -> UUID {
        store.startRound(courseSelection: .test).id
    }

    // MARK: - Loading

    func testRoundsSurviveNewStoreInstance() {
        let id = startRound()
        store.addStroke(to: id, holeIndex: 0, stroke: makeStroke())

        let reloaded = RoundStore(context: ModelContext(container))

        XCTAssertEqual(reloaded.rounds.map(\.id), store.rounds.map(\.id))
        XCTAssertEqual(reloaded.round(id)?.allStrokes, store.round(id)?.allStrokes)
    }

    // MARK: - Clubs

    func testSetStrokeClubChangesTheClubAndMoveStrokeKeepsIt() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)
        XCTAssertNil(store.round(id)?.holes[0].strokes[0].club)

        store.setStrokeClub(strokeID: stroke.id, club: Club.named("7i"), in: id)
        XCTAssertEqual(store.round(id)?.holes[0].strokes[0].club?.id, "7i")

        store.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 33.46, longitude: -112.08), in: id)
        let moved = store.round(id)?.holes[0].strokes[0]
        XCTAssertEqual(moved?.latitude, 33.46)
        XCTAssertEqual(moved?.club?.id, "7i", "Moving a stroke keeps its club")

        store.setStrokeClub(strokeID: stroke.id, club: nil, in: id)
        XCTAssertNil(store.round(id)?.holes[0].strokes[0].club)
    }

    // MARK: - startRound

    func testStartRoundCreatesActiveRound() {
        store.startRound(courseSelection: .test)

        XCTAssertEqual(store.rounds.count, 1)
        XCTAssertNotNil(store.activeRound)
        XCTAssertTrue(store.rounds[0].isActive)
    }

    func testStartRoundWithExplicitIDAndDate() {
        let id = UUID()
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        store.startRound(id: id, date: date, courseSelection: .test)

        XCTAssertEqual(store.rounds[0].id, id)
        XCTAssertEqual(store.rounds[0].date, date)
    }

    func testStartRoundWithStatus() {
        store.startRound(courseSelection: .test, status: .starting)

        XCTAssertNil(store.activeRound)
        XCTAssertEqual(store.currentRound?.status, .starting)
    }

    func testStartRoundWithExistingIDReturnsItUnchanged() {
        let id = startRound()
        store.addStroke(to: id, holeIndex: 0, stroke: makeStroke())

        let again = store.startRound(id: id, courseSelection: .test, status: .starting)

        XCTAssertEqual(store.rounds.count, 1)
        XCTAssertEqual(again.status, .active)
        XCTAssertEqual(again.allStrokes.count, 1)
    }

    func testNewRoundGoesFirst() {
        let first = startRound()
        let second = startRound()

        XCTAssertEqual(store.rounds.map(\.id), [second, first])
    }

    // MARK: - update

    func testUpdateChangesRound() {
        let id = startRound()

        store.update(id) { $0.status = .ending }

        XCTAssertEqual(store.round(id)?.status, .ending)
    }

    func testUpdateUnknownRoundIsNoOp() {
        startRound()
        let before = store.rounds

        store.update(UUID()) { $0.status = .ended }

        XCTAssertEqual(store.rounds, before)
    }

    // MARK: - Display hole

    func testSetDisplayHoleLeavesTheTimelineAlone() {
        let id = startRound()

        store.setDisplayHole(2)

        XCTAssertEqual(store.round(id)?.displayHoleIndex, 2)
        XCTAssertEqual(store.round(id)?.startedHoles, [0])
    }

    /// Nothing is sent to the other device for the hole a device shows.
    func testAHoleChangeIsOnlyRoundsChanged() {
        startRound()
        var events: [RoundEvent] = []
        store.addListener { events.append($0) }

        store.setDisplayHole(2, holds: true)
        store.setPlayingHole(1)

        XCTAssertEqual(events.count, 2)
        for event in events {
            guard case .roundsChanged = event else { return XCTFail("Expected roundsChanged, got \(event)") }
        }
    }

    func testSetDisplayHoleByRoundID() {
        let id = startRound()
        store.update(id) { $0.status = .ending }

        store.setDisplayHole(1, roundID: id)

        XCTAssertEqual(store.round(id)?.displayHoleIndex, 1)
    }

    func testSetDisplayHoleToTheSameHoleIsNoOp() {
        let id = startRound()

        store.setDisplayHole(0)

        XCTAssertEqual(store.round(id)?.displayHoleIndex, 0)
    }

    func testSetDisplayHoleWithoutActiveRoundIsNoOp() {
        store.setDisplayHole(1)

        XCTAssertTrue(store.rounds.isEmpty)
    }

    func testHoldDisplayHoleKeepsTheHoleAndHoldsIt() {
        let id = startRound()
        let now = Date()

        store.holdDisplayHole(roundID: id, at: now)

        XCTAssertEqual(store.round(id)?.displayHoleIndex, 0)
        XCTAssertEqual(store.round(id)?.isDisplayHoleHeld(at: now.addingTimeInterval(DisplayHole.holdTime - 1)), true)
    }

    // MARK: - Playing hole

    func testSetPlayingHoleLeavesTheDisplayHoleAndTheTimelineAlone() {
        let id = startRound()

        store.setPlayingHole(2)

        XCTAssertEqual(store.round(id)?.playingHoleIndex, 2)
        XCTAssertEqual(store.round(id)?.displayHoleIndex, 0)
        XCTAssertEqual(store.round(id)?.startedHoles, [0])
    }

    func testSetPlayingHoleWithoutActiveRoundIsNoOp() {
        store.setPlayingHole(1)

        XCTAssertTrue(store.rounds.isEmpty)
    }

    func testPlayingHoleSurvivesNewStoreInstance() {
        let id = startRound()
        let now = Date()
        store.setPlayingHole(6, at: now)

        let reloaded = RoundStore(context: ModelContext(container))

        XCTAssertEqual(reloaded.round(id)?.playingHoleIndex, 6)
        XCTAssertEqual(reloaded.round(id)?.playingHoleChanges, [PlayingHoleChange(holeIndex: 6, changedAt: now)])
    }

    func testSetPlayingHoleKeepsEachChangeWithItsTime() {
        let id = startRound()
        let start = Date()

        store.setPlayingHole(1, at: start.addingTimeInterval(600))
        store.setPlayingHole(1, at: start.addingTimeInterval(650))
        store.setPlayingHole(2, roundID: id, at: start.addingTimeInterval(1200))

        XCTAssertEqual(store.round(id)?.playingHoleChanges.map(\.holeIndex), [1, 2], "The same hole again is no change")
        XCTAssertEqual(store.round(id)?.playingHoleIndex(at: start.addingTimeInterval(900)), 1)
        XCTAssertEqual(store.round(id)?.playingHoleIndex(at: start.addingTimeInterval(1200)), 2)
    }

    // MARK: - Tee

    /// The test course with Blue and White tees and a Blue/White combo tee, Blue picked.
    private var teeSelection: CourseSelection {
        var course = CourseSelection.test.course
        course.tees = [TeeDefinition(name: "Blue", color: "#0000FF"), TeeDefinition(name: "White", color: "#FFFFFF")]
        course.comboTees = [ComboTeeDefinition(name: "Blue/White", tees: ["Blue", "White"])]
        course.subCourses[0].holes[0].yardages = ["Blue": 400, "White": 350]
        course.subCourses[0].holes[0].comboTees = ["Blue/White": "White"]
        return CourseSelection(course: course, selectedSubCourseIndices: [0, 1], teeName: "Blue")
    }

    func testSetTeeChangesTheTeeAndItsYards() {
        let id = store.startRound(courseSelection: teeSelection).id
        let before = store.round(id)!.changedAt

        store.setTee("White", roundID: id)

        let round = store.round(id)!
        XCTAssertEqual(round.courseSelection.teeName, "White")
        XCTAssertEqual(round.courseSelection.yards(holeIndex: 0), 350)
        XCTAssertGreaterThan(round.changedAt, before)
    }

    func testSetTeeTakesAComboTee() {
        let id = store.startRound(courseSelection: teeSelection).id

        store.setTee("Blue/White", roundID: id)

        XCTAssertEqual(store.round(id)?.courseSelection.teeName, "Blue/White")
        XCTAssertEqual(store.round(id)?.courseSelection.teeName(holeIndex: 0), "White")
    }

    func testSetTeeKeepsTheRestOfTheRound() {
        let id = store.startRound(courseSelection: teeSelection).id
        store.addStroke(to: id, holeIndex: 0, stroke: makeStroke())
        let holes = store.round(id)!.holes

        store.setTee("White", roundID: id)

        XCTAssertEqual(store.round(id)?.holes, holes)
        XCTAssertEqual(store.round(id)?.courseSelection.with(tee: "Blue"), teeSelection)
    }

    func testSetTeeTheCourseDoesNotHaveIsNoOp() {
        let id = store.startRound(courseSelection: teeSelection).id
        let before = store.round(id)!.changedAt

        store.setTee("Red", roundID: id)

        XCTAssertEqual(store.round(id)?.courseSelection.teeName, "Blue")
        XCTAssertEqual(store.round(id)?.changedAt, before)
    }

    func testSetTheSameTeeIsNoOp() {
        let id = store.startRound(courseSelection: teeSelection).id
        let before = store.round(id)!.changedAt

        store.setTee("Blue", roundID: id)

        XCTAssertEqual(store.round(id)?.changedAt, before)
    }

    func testSetTeeChangesAnEndedRound() {
        let id = store.startRound(courseSelection: teeSelection, status: .ended).id

        store.setTee("White", roundID: id)

        XCTAssertEqual(store.round(id)?.courseSelection.teeName, "White")
    }

    // MARK: - Pins

    private func pathGreen(_ hole: Int) -> CLLocationCoordinate2D {
        let green = PathCourse.greens[hole]
        return PathCourse.coordinate(north: green.north, east: green.east).clLocation.coordinate
    }

    func testSetPinReportsChange() {
        let id = store.startRound(courseSelection: PathCourse.selection).id
        var changes: [Round] = []
        store.addListener { if case .pinsChanged(let round) = $0 { changes.append(round) } }

        store.setPin(pathGreen(1), holeIndex: 1)

        XCTAssertNotNil(store.round(id)?.pin(onHole: 1))
        XCTAssertEqual(changes.count, 1)
    }

    func testSetPinOffTheGreenIsNoOp() {
        let id = store.startRound(courseSelection: PathCourse.selection).id
        var changes: [Round] = []
        store.addListener { if case .pinsChanged(let round) = $0 { changes.append(round) } }

        store.setPin(pathGreen(0), holeIndex: 1)

        XCTAssertEqual(store.round(id)?.pins, [nil, nil, nil])
        XCTAssertTrue(changes.isEmpty)
    }

    func testMergePinsDoesNotReportChange() {
        let id = store.startRound(courseSelection: PathCourse.selection).id
        var changes: [Round] = []
        store.addListener { if case .pinsChanged(let round) = $0 { changes.append(round) } }
        let pin = PinLocation(coordinate: pathGreen(0), setAt: Date())

        XCTAssertTrue(store.mergePins([pin], roundID: id))

        XCTAssertEqual(store.round(id)?.pins, [pin, nil, nil])
        XCTAssertTrue(changes.isEmpty)
        XCTAssertFalse(store.mergePins([pin], roundID: id))
    }

    // MARK: - addStroke

    func testAddStrokeToSpecificRound() {
        let id = startRound()
        let stroke = makeStroke()

        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        XCTAssertEqual(store.round(id)?.displayHoleStrokes.count, 1)
        XCTAssertEqual(store.round(id)?.displayHoleStrokes[0].id, stroke.id)
    }

    func testAddStrokeBumpsVersionAndReportsChange() {
        let id = startRound()

        store.addStroke(to: id, holeIndex: 0, stroke: makeStroke())

        XCTAssertEqual(store.round(id)?.strokesVersion, 1)
        XCTAssertEqual(strokeChanges.count, 1)
        XCTAssertEqual(strokeChanges[0].strokesVersion, 1)
    }

    func testAddDuplicateStrokeDoesNotBumpVersion() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        XCTAssertEqual(store.round(id)?.strokesVersion, 1)
        XCTAssertEqual(strokeChanges.count, 1)
    }

    func testAddStrokeToNonexistentRoundIsNoOp() {
        store.addStroke(to: UUID(), holeIndex: 0, stroke: makeStroke())

        XCTAssertTrue(store.rounds.isEmpty)
        XCTAssertTrue(strokeChanges.isEmpty)
    }

    func testAddStrokeToSpecificHoleIndex() {
        let id = startRound()
        let stroke = makeStroke()

        store.addStroke(to: id, holeIndex: 2, stroke: stroke)

        XCTAssertEqual(store.round(id)?.holes.count, 3)
        XCTAssertEqual(store.round(id)?.holes[2].strokes.first?.id, stroke.id)
    }

    func testAddStrokeWithItsTimeStartsTheHole() {
        let id = startRound()
        let hitAt = Date().addingTimeInterval(600)

        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke(hitAt: hitAt))

        XCTAssertEqual(store.round(id)?.startedHoles, [0, 1])
        XCTAssertEqual(store.round(id)?.startOfHole(1), hitAt)
        XCTAssertEqual(strokeChanges.count, 1)
    }

    func testAddStrokeWithoutItsTimeLeavesTheTimelineAlone() {
        let id = startRound()

        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke())

        XCTAssertEqual(store.round(id)?.startedHoles, [0])
    }

    func testLaterStrokeOnAHoleKeepsItsStart() {
        let id = startRound()
        let first = Date().addingTimeInterval(600)
        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke(hitAt: first))

        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke(hitAt: first.addingTimeInterval(60)))

        XCTAssertEqual(store.round(id)?.startOfHole(1), first)
    }

    func testEarlierStrokeOnAHoleMovesItsStartBack() {
        let id = startRound()
        let first = Date().addingTimeInterval(600)
        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke(hitAt: first))

        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke(hitAt: first.addingTimeInterval(-60)))

        XCTAssertEqual(store.round(id)?.startOfHole(1), first.addingTimeInterval(-60))
    }

    func testAddingAStrokeAgainDoesNotTouchTheTimeline() {
        let id = startRound()
        let first = Date().addingTimeInterval(600)
        var stroke = makeStroke(hitAt: first)
        store.addStroke(to: id, holeIndex: 1, stroke: stroke)

        stroke.hitAt = Date().addingTimeInterval(300)
        store.addStroke(to: id, holeIndex: 1, stroke: stroke)

        XCTAssertEqual(store.round(id)?.startOfHole(1), first)
    }

    // MARK: - moveStroke

    func testMoveStroke() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        store.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0), in: id)

        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].latitude, 34.0)
        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].longitude, -113.0)
        // ID should be preserved
        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].id, stroke.id)
    }

    func testMoveStrokeAcrossHoles() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)
        store.setDisplayHole(1)

        // Stroke is in hole 0, but we're on hole 1 — should still find it
        store.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0), in: id)

        XCTAssertEqual(store.rounds[0].holes[0].strokes[0].latitude, 34.0)
    }

    func testMoveStrokeBumpsVersion() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        store.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0), in: id)
        store.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 35.0, longitude: -114.0), in: id)

        XCTAssertEqual(store.round(id)?.strokesVersion, 3)
        XCTAssertEqual(strokeVersions, [1, 2, 3])
    }

    func testMovingAManualStrokeMovesItsHolesStartBothWays() {
        let id = startRound()
        let start = Date().addingTimeInterval(600)
        let stroke = makeStroke(hitAt: start)
        store.addStroke(to: id, holeIndex: 1, stroke: stroke)

        store.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0), in: id) { _ in
            start.addingTimeInterval(-120)
        }
        XCTAssertEqual(store.round(id)?.startOfHole(1), start.addingTimeInterval(-120))
        XCTAssertEqual(store.round(id)?.holes[1].strokes[0].hitAt, start.addingTimeInterval(-120))

        store.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 35.0, longitude: -114.0), in: id) { _ in
            start.addingTimeInterval(60)
        }
        XCTAssertEqual(store.round(id)?.startOfHole(1), start.addingTimeInterval(60))
    }

    func testMovingASuggestionStrokeKeepsItsTimeAndItsHolesStart() {
        let id = startRound()
        let start = Date().addingTimeInterval(600)
        let stroke = makeStroke(origin: .suggestion(id: UUID()), hitAt: start)
        store.addStroke(to: id, holeIndex: 1, stroke: stroke)

        store.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0), in: id) { _ in
            start.addingTimeInterval(-120)
        }

        let moved = store.round(id)?.holes[1].strokes[0]
        XCTAssertEqual(moved?.latitude, 34.0)
        XCTAssertEqual(moved?.hitAt, start)
        XCTAssertEqual(moved?.origin, stroke.origin)
        XCTAssertEqual(store.round(id)?.startOfHole(1), start)
    }

    func testMovingAStrokeKeepsItsOtherValues() {
        let id = startRound()
        var stroke = makeStroke(hitAt: Date())
        stroke.penaltyStrokes = 2
        stroke.quality = .bad
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        store.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0), in: id)

        let moved = store.round(id)?.holes[0].strokes[0]
        XCTAssertEqual(moved?.penaltyStrokes, 2)
        XCTAssertEqual(moved?.quality, .bad)
        XCTAssertEqual(moved?.origin, .manual)
        XCTAssertNil(moved?.hitAt, "No GPS to time it at its new spot")
    }

    // MARK: - reorderStroke

    func testReorderStroke() {
        let id = startRound()
        let stroke0 = makeStroke(latitude: 33.0, longitude: -112.0)
        let stroke1 = makeStroke(latitude: 34.0, longitude: -113.0)
        let stroke2 = makeStroke(latitude: 35.0, longitude: -114.0)
        store.addStroke(to: id, holeIndex: 0, stroke: stroke0)
        store.addStroke(to: id, holeIndex: 0, stroke: stroke1)
        store.addStroke(to: id, holeIndex: 0, stroke: stroke2)

        // Move stroke2 from index 2 to index 0
        store.reorderStroke(stroke2, to: 0, in: id)

        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].id, stroke2.id)
        XCTAssertEqual(store.rounds[0].displayHoleStrokes[1].id, stroke0.id)
        XCTAssertEqual(store.rounds[0].displayHoleStrokes[2].id, stroke1.id)
        XCTAssertEqual(store.round(id)?.strokesVersion, 4)
    }

    func testReorderStrokeClampsToValidRange() {
        let id = startRound()
        let stroke0 = makeStroke(latitude: 33.0, longitude: -112.0)
        let stroke1 = makeStroke(latitude: 34.0, longitude: -113.0)
        store.addStroke(to: id, holeIndex: 0, stroke: stroke0)
        store.addStroke(to: id, holeIndex: 0, stroke: stroke1)

        // Try to move to an out-of-bounds index
        store.reorderStroke(stroke0, to: 100, in: id)

        // Should be clamped to last index
        XCTAssertEqual(store.rounds[0].displayHoleStrokes[1].id, stroke0.id)
    }

    func testReorderStrokeClampsNegativeIndex() {
        let id = startRound()
        let stroke0 = makeStroke(latitude: 33.0, longitude: -112.0)
        let stroke1 = makeStroke(latitude: 34.0, longitude: -113.0)
        store.addStroke(to: id, holeIndex: 0, stroke: stroke0)
        store.addStroke(to: id, holeIndex: 0, stroke: stroke1)

        store.reorderStroke(stroke1, to: -5, in: id)

        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].id, stroke1.id)
    }

    func testReorderToSamePlaceDoesNotBumpVersion() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        store.reorderStroke(stroke, to: 0, in: id)

        XCTAssertEqual(store.round(id)?.strokesVersion, 1)
    }

    // MARK: - removeStroke

    func testRemoveStroke() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        store.removeStroke(stroke, from: id)

        XCTAssertTrue(store.rounds[0].displayHoleStrokes.isEmpty)
        XCTAssertEqual(store.round(id)?.strokesVersion, 2)
        XCTAssertEqual(strokeChanges.count, 2)
    }

    func testRemoveStrokeLeavesOtherStrokes() {
        let id = startRound()
        let stroke1 = makeStroke(latitude: 33.0, longitude: -112.0)
        let stroke2 = makeStroke(latitude: 34.0, longitude: -113.0)
        store.addStroke(to: id, holeIndex: 0, stroke: stroke1)
        store.addStroke(to: id, holeIndex: 0, stroke: stroke2)

        store.removeStroke(stroke1, from: id)

        XCTAssertEqual(store.rounds[0].displayHoleStrokes.count, 1)
        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].id, stroke2.id)
    }

    func testRemoveStrokeAcrossHoles() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)
        store.setDisplayHole(1)

        // Stroke is in hole 0, we're on hole 1
        store.removeStroke(stroke, from: id)

        XCTAssertTrue(store.rounds[0].holes[0].strokes.isEmpty)
    }

    func testRemovingAHolesLastStrokeClearsItsStart() {
        let id = startRound()
        let stroke = makeStroke(hitAt: Date().addingTimeInterval(600))
        store.addStroke(to: id, holeIndex: 1, stroke: stroke)

        store.removeStroke(stroke, from: id)

        XCTAssertNil(store.round(id)?.startOfHole(1))
        XCTAssertEqual(store.round(id)?.startedHoles, [0])
    }

    func testRemovingTheEarliestStrokeMovesItsHolesStartLater() {
        let id = startRound()
        let start = Date().addingTimeInterval(600)
        let first = makeStroke(hitAt: start)
        store.addStroke(to: id, holeIndex: 1, stroke: first)
        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke(hitAt: start.addingTimeInterval(180)))

        store.removeStroke(first, from: id)

        XCTAssertEqual(store.round(id)?.startOfHole(1), start.addingTimeInterval(180))
    }

    func testRemovingAStrokeTimesAManualStrokeWithNoTimeFromTheGPS() {
        let id = startRound()
        let start = Date().addingTimeInterval(600)
        let first = makeStroke(hitAt: start)
        store.addStroke(to: id, holeIndex: 1, stroke: first)
        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke())

        store.removeStroke(first, from: id) { _ in start.addingTimeInterval(240) }

        XCTAssertEqual(store.round(id)?.startOfHole(1), start.addingTimeInterval(240))
        XCTAssertNil(store.round(id)?.holes[1].strokes[0].hitAt, "The estimate is not saved")
    }

    func testRemovingAStrokeAddedToTheWrongHoleGivesTheHoleBack() throws {
        let id = startRound()
        let holeOneStart = Date().addingTimeInterval(600)
        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke(hitAt: holeOneStart))
        // Hole 1's tee shot added to hole 2 by mistake
        let mistake = makeStroke(hitAt: holeOneStart.addingTimeInterval(30))
        store.addStroke(to: id, holeIndex: 2, stroke: mistake)
        let round = try XCTUnwrap(store.round(id))
        XCTAssertFalse(round.possibleHoles(at: holeOneStart.addingTimeInterval(300)).contains(1))

        store.removeStroke(mistake, from: id)

        XCTAssertNil(round.startOfHole(2))
        XCTAssertTrue(round.possibleHoles(at: holeOneStart.addingTimeInterval(300)).contains(1))
    }

    func testRemoveMissingStrokeDoesNotBumpVersion() {
        let id = startRound()

        store.removeStroke(makeStroke(), from: id)

        XCTAssertEqual(store.round(id)?.strokesVersion, 0)
        XCTAssertTrue(strokeChanges.isEmpty)
    }

    // MARK: - setPenaltyStrokes

    func testSetPenaltyStrokes() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        store.setPenaltyStrokes(2, strokeID: stroke.id, in: id)

        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].penaltyStrokes, 2)
        XCTAssertEqual(strokeChanges.last?.displayHoleStrokes[0].penaltyStrokes, 2)
    }

    func testSetPenaltyStrokesStaysBetweenZeroAndTheMost() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        store.setPenaltyStrokes(7, strokeID: stroke.id, in: id)
        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].penaltyStrokes, Stroke.maxPenaltyStrokes)

        store.setPenaltyStrokes(-1, strokeID: stroke.id, in: id)
        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].penaltyStrokes, 0)
    }

    func testSetShotQuality() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)

        store.setShotQuality(.bad, strokeID: stroke.id, in: id)

        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].quality, .bad)
        XCTAssertEqual(strokeChanges.last?.displayHoleStrokes[0].quality, .bad)
    }

    func testMoveStrokePreservesPenaltyStrokesAndQuality() {
        let id = startRound()
        let stroke = makeStroke()
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)
        store.setPenaltyStrokes(1, strokeID: stroke.id, in: id)
        store.setShotQuality(.okay, strokeID: stroke.id, in: id)

        store.moveStroke(store.rounds[0].displayHoleStrokes[0], to: CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0), in: id)

        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].penaltyStrokes, 1)
        XCTAssertEqual(store.rounds[0].displayHoleStrokes[0].quality, .okay)
    }

    // MARK: - Editing a past round

    /// Starts a round with one stroke on each of the first two holes, then ends it.
    private func endedRound() -> (id: UUID, first: Stroke, second: Stroke) {
        let id = startRound()
        let first = makeStroke()
        let second = makeStroke(latitude: 33.46)
        store.addStroke(to: id, holeIndex: 0, stroke: first)
        store.addStroke(to: id, holeIndex: 1, stroke: second)
        store.update(id) { $0.status = .ended }
        strokeChanges.removeAll()
        return (id, first, second)
    }

    func testAddStrokeToEndedRound() {
        let (id, _, _) = endedRound()
        let stroke = makeStroke(latitude: 33.47)

        store.addStroke(to: id, holeIndex: 2, stroke: stroke)

        XCTAssertEqual(store.round(id)?.holes[2].strokes, [stroke])
        XCTAssertEqual(store.round(id)?.status, .ended)
        XCTAssertEqual(strokeChanges.count, 1)
    }

    func testMoveStrokeInEndedRound() {
        let (id, first, _) = endedRound()
        let coordinate = CLLocationCoordinate2D(latitude: 34.0, longitude: -113.0)

        store.moveStroke(first, to: coordinate, in: id)

        XCTAssertEqual(store.round(id)?.holes[0].strokes[0].coordinate.latitude, 34.0)
        XCTAssertEqual(strokeChanges.count, 1)
    }

    func testReorderStrokeInEndedRound() {
        let (id, first, _) = endedRound()
        let added = makeStroke(latitude: 33.48)
        store.addStroke(to: id, holeIndex: 0, stroke: added)

        store.reorderStroke(first, to: 1, in: id)

        XCTAssertEqual(store.round(id)?.holes[0].strokes.map(\.id), [added.id, first.id])
    }

    func testSetPenaltyStrokesInEndedRound() {
        let (id, _, second) = endedRound()

        store.setPenaltyStrokes(1, strokeID: second.id, in: id)

        XCTAssertEqual(store.round(id)?.holes[1].strokes[0].penaltyStrokes, 1)
        XCTAssertEqual(strokeChanges.count, 1)
    }

    func testRemoveStrokeFromEndedRound() {
        let (id, first, second) = endedRound()

        store.removeStroke(first, from: id)

        XCTAssertEqual(store.round(id)?.holes[0].strokes, [])
        XCTAssertEqual(store.round(id)?.holes[1].strokes, [second])
        XCTAssertEqual(strokeChanges.count, 1)
    }

    func testEndedRoundEditsSurviveNewStoreInstance() {
        let (id, first, _) = endedRound()
        store.setPenaltyStrokes(1, strokeID: first.id, in: id)

        let reloaded = RoundStore(context: ModelContext(container))

        XCTAssertEqual(reloaded.round(id)?.holes[0].strokes[0].penaltyStrokes, 1)
        XCTAssertEqual(reloaded.round(id)?.status, .ended)
    }

    // MARK: - applyStrokes

    func testApplyStrokesReplacesStrokesWhenNewer() {
        let id = startRound()
        store.addStroke(to: id, holeIndex: 0, stroke: makeStroke())
        let replacement = makeStroke(latitude: 34.0, longitude: -113.0)
        strokeChanges.removeAll()

        XCTAssertTrue(store.applyStrokes(StrokesSnapshot(roundID: id, version: 5, holes: [[], [replacement]])))

        XCTAssertEqual(store.round(id)?.strokesVersion, 5)
        XCTAssertEqual(store.round(id)?.holes.map(\.strokes), [[], [replacement]])
        XCTAssertTrue(strokeChanges.isEmpty)
    }

    func testApplyStrokesIgnoresOlderOrSameVersion() {
        let id = startRound()
        let newer = makeStroke(latitude: 34.0, longitude: -113.0)
        store.applyStrokes(StrokesSnapshot(roundID: id, version: 6, holes: [[newer]]))

        XCTAssertFalse(store.applyStrokes(StrokesSnapshot(roundID: id, version: 5, holes: [[makeStroke()]])))
        XCTAssertFalse(store.applyStrokes(StrokesSnapshot(roundID: id, version: 6, holes: [])))

        XCTAssertEqual(store.round(id)?.displayHoleStrokes, [newer])
    }

    func testApplyEmptyStrokesKeepsOneHole() {
        let id = startRound()

        store.applyStrokes(StrokesSnapshot(roundID: id, version: 1, holes: []))

        XCTAssertEqual(store.round(id)?.holes.count, 1)
    }

    func testApplyStrokesForUnknownRoundIsIgnored() {
        XCTAssertFalse(store.applyStrokes(StrokesSnapshot(roundID: UUID(), version: 1, holes: [])))
    }

    // MARK: - Strokes changed on the watch

    func testAWatchChangeIsMadeAtOnceAndKeptUntilThePhoneAppliesIt() {
        let id = startRound()
        let stroke = makeStroke(origin: .suggestion(id: UUID()), hitAt: Date())

        XCTAssertTrue(store.addWatchChange(.add(stroke: stroke, holeIndex: 1), roundID: id))

        XCTAssertEqual(store.round(id)?.hole(at: 1).strokes, [stroke])
        XCTAssertEqual(store.round(id)?.watchChangeNumber, 1)
        XCTAssertEqual(store.round(id)?.pendingWatchChanges,
                       [StrokeChange(number: 1, change: .add(stroke: stroke, holeIndex: 1))])
        XCTAssertEqual(store.round(id)?.strokesVersion, 0, "The version is the phone's")
        XCTAssertTrue(strokeChanges.isEmpty)

        let reloaded = RoundStore(context: ModelContext(container))
        XCTAssertEqual(reloaded.round(id)?.pendingWatchChanges, store.round(id)?.pendingWatchChanges)
        XCTAssertEqual(reloaded.round(id)?.watchChangeNumber, 1)
        XCTAssertFalse(store.addWatchChange(.add(stroke: makeStroke(), holeIndex: 0), roundID: UUID()))
    }

    func testASnapshotFromBeforeThePhoneAppliedAWatchChangeKeepsTheChange() throws {
        let id = startRound()
        let added = makeStroke(origin: .suggestion(id: UUID()))
        let sevenIron = try XCTUnwrap(Club.named("7i"))
        store.addWatchChange(.add(stroke: added, holeIndex: 1), roundID: id)
        store.addWatchChange(.setClub(strokeID: added.id, clubID: sevenIron.id), roundID: id)
        let onPhone = makeStroke(latitude: 34.0, longitude: -113.0)

        XCTAssertTrue(store.applyStrokes(StrokesSnapshot(roundID: id, version: 3, holes: [[onPhone]])))

        var withClub = added
        withClub.clubID = "7i"
        XCTAssertEqual(store.round(id)?.holes.map(\.strokes), [[onPhone], [withClub]])
        XCTAssertEqual(store.round(id)?.pendingWatchChanges.map(\.number), [1, 2])
        XCTAssertEqual(store.round(id)?.strokesVersion, 3)
    }

    func testASnapshotDropsTheWatchChangesThePhoneApplied() throws {
        let id = startRound()
        let added = makeStroke(origin: .suggestion(id: UUID()))
        store.addWatchChange(.add(stroke: added, holeIndex: 0), roundID: id)
        store.addWatchChange(.setClub(strokeID: added.id, clubID: "7i"), roundID: id)

        // The phone has added the stroke, but not yet set its club
        XCTAssertTrue(store.applyStrokes(StrokesSnapshot(roundID: id, version: 1, holes: [[added]], appliedWatchChange: 1)))

        XCTAssertEqual(store.round(id)?.pendingWatchChanges.map(\.number), [2])
        XCTAssertEqual(store.round(id)?.hole(at: 0).strokes.map(\.clubID), ["7i"], "The club is set again on top")

        var withClub = added
        withClub.clubID = "7i"
        XCTAssertTrue(store.applyStrokes(StrokesSnapshot(roundID: id, version: 2, holes: [[withClub]], appliedWatchChange: 2)))
        XCTAssertEqual(store.round(id)?.pendingWatchChanges, [])
        XCTAssertEqual(store.round(id)?.hole(at: 0).strokes, [withClub])
    }

    func testASnapshotWithTheSameVersionStillSaysAWatchChangeWasApplied() {
        let id = startRound()
        store.addWatchChange(.add(stroke: makeStroke(origin: .suggestion(id: UUID())), holeIndex: 0), roundID: id)

        // The phone applied the change without adding the stroke: its suggestion was taken already
        XCTAssertTrue(store.applyStrokes(StrokesSnapshot(roundID: id, version: 0, holes: [], appliedWatchChange: 1)))

        XCTAssertEqual(store.round(id)?.allStrokes, [])
        XCTAssertEqual(store.round(id)?.pendingWatchChanges, [])
        XCTAssertFalse(store.applyStrokes(StrokesSnapshot(roundID: id, version: 0, holes: [], appliedWatchChange: 1)),
                       "Nothing new the second time")
    }

    func testAStrokeDeletedOnThePhoneAfterItWasAppliedStaysDeleted() {
        let id = startRound()
        let added = makeStroke(origin: .suggestion(id: UUID()))
        store.addWatchChange(.add(stroke: added, holeIndex: 0), roundID: id)
        store.applyStrokes(StrokesSnapshot(roundID: id, version: 1, holes: [[added]], appliedWatchChange: 1))

        store.applyStrokes(StrokesSnapshot(roundID: id, version: 2, holes: [[]], appliedWatchChange: 1))

        XCTAssertEqual(store.round(id)?.allStrokes, [])
    }

    func testAWatchThatGotTheRoundAgainCountsOnFromThePhonesNumber() {
        let id = startRound()

        store.applyStrokes(StrokesSnapshot(roundID: id, version: 4, holes: [[makeStroke()]], appliedWatchChange: 5))
        store.addWatchChange(.add(stroke: makeStroke(), holeIndex: 0), roundID: id)

        XCTAssertEqual(store.round(id)?.pendingWatchChanges.map(\.number), [6])
    }

    func testThePhoneAppliesWatchChangesInOrderAndOnlyOnce() {
        let id = startRound()
        let hitAt = Date().addingTimeInterval(600)
        let added = makeStroke(origin: .suggestion(id: UUID()), hitAt: hitAt)
        let changes = [StrokeChange(number: 2, change: .setClub(strokeID: added.id, clubID: "7i")),
                       StrokeChange(number: 1, change: .add(stroke: added, holeIndex: 1))]

        XCTAssertTrue(store.applyWatchChanges(changes, roundID: id))

        var withClub = added
        withClub.clubID = "7i"
        XCTAssertEqual(store.round(id)?.hole(at: 1).strokes, [withClub])
        XCTAssertEqual(store.round(id)?.watchChangeNumber, 2)
        XCTAssertEqual(store.round(id)?.strokesVersion, 2)
        XCTAssertEqual(store.round(id)?.strokesSnapshot.appliedWatchChange, 2)
        XCTAssertEqual(strokeVersions, [1, 2], "Each change sends the strokes")
        XCTAssertEqual(store.round(id)?.startOfHole(1), hitAt, "The stroke starts its hole, like one added on the phone")
        XCTAssertEqual(store.round(id)?.displayHoleIndex, 0, "The hole the phone shows stays")

        XCTAssertFalse(store.applyWatchChanges(changes, roundID: id))
        XCTAssertFalse(store.applyWatchChanges([changes[1]], roundID: id))
        XCTAssertEqual(store.round(id)?.allStrokes, [withClub])
        XCTAssertEqual(store.round(id)?.strokesVersion, 2)
        XCTAssertFalse(store.applyWatchChanges(changes, roundID: UUID()))
    }

    func testThePhoneDoesNotAddAStrokeWhoseSuggestionIsAStrokeAlready() {
        let id = startRound()
        let suggestion = UUID()
        let onPhone = makeStroke(origin: .suggestion(id: suggestion))
        store.addStroke(to: id, holeIndex: 0, stroke: onPhone)

        let isNew = store.applyWatchChanges(
            [StrokeChange(number: 1, change: .add(stroke: makeStroke(origin: .suggestion(id: suggestion)), holeIndex: 0))],
            roundID: id)

        XCTAssertTrue(isNew, "Applied, though it added nothing")
        XCTAssertEqual(store.round(id)?.allStrokes, [onPhone])
        XCTAssertEqual(store.round(id)?.watchChangeNumber, 1)
        XCTAssertEqual(store.round(id)?.strokesVersion, 1)
    }

    // MARK: - deleteRound

    func testDeleteRound() {
        let id = startRound()

        store.deleteRound(id)

        XCTAssertTrue(store.rounds.isEmpty)
    }

    func testDeleteRoundReportsIt() {
        let id = startRound()
        var deleted: [UUID] = []
        store.addListener { event in
            if case .roundDeleted(let roundID) = event { deleted.append(roundID) }
        }

        store.deleteRound(id)
        store.deleteRound(id)

        XCTAssertEqual(deleted, [id], "Only a round that was there")
    }

    func testDeleteRoundLeavesOtherRounds() {
        startRound()
        startRound()
        XCTAssertEqual(store.rounds.count, 2)

        let roundToDelete = store.rounds[1]
        store.deleteRound(roundToDelete.id)

        XCTAssertEqual(store.rounds.count, 1)
        XCTAssertNotEqual(store.rounds[0].id, roundToDelete.id)
    }

    // MARK: - activeRound / currentRound

    func testActiveRoundReturnsNilWhenNoRounds() {
        XCTAssertNil(store.activeRound)
        XCTAssertNil(store.currentRound)
    }

    func testActiveRoundReturnsNilWhenAllEnded() {
        let id = startRound()
        store.update(id) { $0.end(at: Date()) }

        XCTAssertNil(store.activeRound)
        XCTAssertNil(store.currentRound)
    }

    func testActiveRoundReturnsTheActiveOne() {
        let id = startRound()

        XCTAssertEqual(store.activeRound?.id, id)
        XCTAssertEqual(store.currentRound?.id, id)
    }

    func testEndingRoundIsCurrentButNotActive() {
        let id = startRound()
        store.update(id) { $0.status = .ending }

        XCTAssertNil(store.activeRound)
        XCTAssertEqual(store.currentRound?.id, id)
    }

    // MARK: - No listeners

    func testMutationsWorkWithoutListeners() {
        store = RoundStore(context: ModelContext(container))

        let id = startRound()
        store.addStroke(to: id, holeIndex: 0, stroke: makeStroke())
        store.addStroke(to: id, holeIndex: 1, stroke: makeStroke(hitAt: Date().addingTimeInterval(600)))
        store.setDisplayHole(1)

        // Should not crash
        XCTAssertEqual(store.rounds.count, 1)
        XCTAssertEqual(store.rounds[0].allStrokes.count, 2)
        XCTAssertEqual(store.rounds[0].startedHoles, [0, 1])
        XCTAssertEqual(store.rounds[0].displayHoleIndex, 1)
    }

    // MARK: - Listeners

    func testListenersRunDuringTheChangeInOrder() {
        var calls: [String] = []
        store.addListener { if case .strokesChanged = $0 { calls.append("first") } }
        store.addListener { if case .strokesChanged = $0 { calls.append("second") } }
        let id = startRound()

        store.addStroke(to: id, holeIndex: 0, stroke: makeStroke())

        XCTAssertEqual(calls, ["first", "second"])
    }

    func testChangeFromOtherDeviceIsOnlyRoundsChanged() {
        let id = store.startRound(courseSelection: PathCourse.selection).id
        var events: [RoundEvent] = []
        store.addListener { events.append($0) }
        let pin = PinLocation(coordinate: pathGreen(0), setAt: Date())

        XCTAssertTrue(store.mergePins([pin], roundID: id))

        XCTAssertEqual(events.count, 1)
        guard case .roundsChanged = events.first else {
            return XCTFail("Expected roundsChanged, got \(String(describing: events.first))")
        }
    }

    // MARK: - Taken suggestions

    func testASuggestionIsHiddenWhileItsStrokeExists() {
        let id = startRound()
        let suggestionID = UUID()
        let stroke = makeStroke(origin: .suggestion(id: suggestionID), hitAt: Date())
        store.addStroke(to: id, holeIndex: 0, stroke: stroke)
        store.addStroke(to: id, holeIndex: 0, stroke: makeStroke())

        XCTAssertEqual(RoundStore(context: ModelContext(container)).round(id)?.takenSuggestionIDs, [suggestionID])

        store.removeStroke(stroke, from: id)

        XCTAssertEqual(store.round(id)?.takenSuggestionIDs, [])
    }
}
