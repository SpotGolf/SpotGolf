import XCTest
import CoreLocation
import CourseDataSwift
@testable import SpotGolfWatch

/// `StrokePrompter` on a three-hole course laid out in meters from hole 1's tee. Each hole has a
/// 10 m tee box, a 30 m green 300 m from it, and a centerline between them. Hole 1 runs north;
/// hole 2's tee is 50 m east of hole 1's green. The rule numbers are those of
/// plans/2026-11-19-watch-stroke-prompts.md.
final class StrokePrompterTests: XCTestCase {

    // MARK: - The course

    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private static let baseLatitude = 40.0
    private static let baseLongitude = -105.0
    private static let tees: [(north: Double, east: Double)] = [(0, 0), (300, 50), (300, 410)]
    private static let greens: [(north: Double, east: Double)] = [(300, 0), (300, 360), (300, 720)]

    private static func coordinate(north: Double, east: Double) -> Coordinate {
        Coordinate(lat: baseLatitude + north / LocalDistance.metersPerDegree,
                   lon: baseLongitude + east / (LocalDistance.metersPerDegree * cos(baseLatitude * .pi / 180)))
    }

    private static func square(north: Double, east: Double, half: Double) -> [Coordinate] {
        [coordinate(north: north - half, east: east - half), coordinate(north: north - half, east: east + half),
         coordinate(north: north + half, east: east + half), coordinate(north: north + half, east: east - half)]
    }

    /// `nines` nines of the same three holes. `withGreens` false leaves every green off the map.
    private static func selection(nines: Int = 1, withGreens: Bool = true) -> CourseSelection {
        var features: [Feature] = []
        var holes: [Hole] = []
        for index in 0..<3 {
            let tee = Feature(id: 100 + index, type: .tee,
                              polygon: CoordinatePath(square(north: tees[index].north, east: tees[index].east, half: 5)))
            let green = Feature(id: 200 + index, type: .green,
                                polygon: CoordinatePath(square(north: greens[index].north, east: greens[index].east, half: 15)))
            let centerline = Feature(id: 300 + index, type: .centerline,
                                     polygon: [coordinate(north: tees[index].north, east: tees[index].east),
                                               coordinate(north: greens[index].north, east: greens[index].east)])
            features += withGreens ? [tee, green, centerline] : [tee, centerline]
            holes.append(Hole(number: index + 1, par: 4, features: withGreens ? [tee.id, green.id] : [tee.id],
                              centerline: centerline.id))
        }
        return CourseSelection(
            course: Course(name: "Prompt Course",
                           location: CourseLocation(address: "", city: "", state: "", country: "US",
                                                    coordinate: coordinate(north: 0, east: 0)),
                           features: features,
                           subCourses: (0..<nines).map { SubCourse(name: "Nine \($0)", holes: holes) }),
            selectedSubCourseIndices: Array(0..<nines)
        )
    }

    // MARK: - The player

    /// A player with a watch: one fix a second, and the pane's time checked every second, as
    /// `WatchServices` does.
    private final class Play {
        let round: Round
        var prompter: StrokePrompter
        var recording = StrokePrompter.Recording()
        var bag = GolfBag.standard
        var seconds: TimeInterval = 0
        var north: Double
        var east: Double
        /// How many times the wrist was tapped.
        var wristTaps = 0
        /// How many times `StrokeFinder` ran.
        var finderRuns = 0

        init(north: Double = 0, east: Double = 0, selection: CourseSelection = StrokePrompterTests.selection()) {
            round = Round(date: StrokePrompterTests.start, courseSelection: selection)
            prompter = StrokePrompter(since: StrokePrompterTests.start)
            self.north = north
            self.east = east
        }

        var now: Date { StrokePrompterTests.start.addingTimeInterval(seconds) }

        var question: StrokePrompter.Question? {
            if case .question(let question) = prompter.pane { return question }
            return nil
        }

        var clubChoice: StrokePrompter.ClubChoice? {
            if case .club(let choice) = prompter.pane { return choice }
            return nil
        }

        private func read() -> StrokePrompter.Recording {
            finderRuns += 1
            return recording
        }

        private func addFix() {
            let point = StrokePrompterTests.coordinate(north: north, east: east)
            recording.points.append(TrackPoint(timestamp: now, latitude: point.lat, longitude: point.lon, altitude: nil))
            let location = CLLocation(coordinate: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon),
                                      altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: now)
            if prompter.fix(location, now: now, round: round, recording: read) {
                wristTaps += 1
            }
            seconds += 1
            _ = prompter.check(now: now)
        }

        func stand(_ duration: Int) {
            for _ in 0..<duration { addFix() }
        }

        /// Walks in a straight line at 1.5 m/s.
        func walk(north toNorth: Double, east toEast: Double? = nil) {
            let toEast = toEast ?? east
            let distance = ((toNorth - north) * (toNorth - north) + (toEast - east) * (toEast - east)).squareRoot()
            let steps = max(Int((distance / 1.5).rounded(.up)), 1)
            let (fromNorth, fromEast) = (north, east)
            for step in 1...steps {
                let fraction = Double(step) / Double(steps)
                north = fromNorth + (toNorth - fromNorth) * fraction
                east = fromEast + (toEast - fromEast) * fraction
                addFix()
            }
        }

        /// Walks north a fix at a time until a pane comes up, for at most 60 m.
        func walkNorthUntilAsked() {
            for _ in 0..<40 where prompter.pane == nil {
                north += 1.5
                addFix()
            }
        }

        /// A swing now. The default is a full swing. Returns it.
        @discardableResult
        func swing(peakG: Float = 20) -> StrokeSuggestion {
            let swing = StrokeSuggestion.swing(at: now, peakG: peakG)
            recording.swings.append(swing)
            prompter.swing(swing)
            return swing
        }

        /// A putt the watch heard now. Returns it.
        @discardableResult
        func putt() -> ContactEvent {
            let contact = ContactEvent(timestamp: now, score: 5, burst: 0.3, click: 20, turning: 1, gated: true)
            recording.contacts.append(contact)
            prompter.contact(contact)
            return contact
        }

        /// Stands still, makes a full swing, and stands a little longer: a shot. The default is
        /// long enough for a look to ask about it (rule 27).
        @discardableResult
        func hitShot(peakG: Float = 20, thenStand: Int = 10) -> StrokeSuggestion {
            stand(10)
            let swing = swing(peakG: peakG)
            stand(thenStand)
            return swing
        }

        /// Stands still, putts, and stands a little longer.
        @discardableResult
        func hitPutt() -> ContactEvent {
            stand(10)
            let contact = putt()
            stand(3)
            return contact
        }

        func look() {
            prompter.screenWoke(now: now, round: round, recording: read)
        }

        func lookAway() {
            prompter.screenSlept(now: now)
        }

        /// The watch's arrows, or its GPS: the player is on hole `index` from now on.
        func playHole(_ index: Int) {
            round.setPlayingHole(index, at: now)
        }

        /// Yes on the question pane. The stroke goes into the round, as the watch does at once.
        @discardableResult
        func yes() -> (stroke: Stroke, holeIndex: Int)? {
            guard let added = prompter.yes(now: now, round: round, bag: bag) else { return nil }
            round.addStroke(added.stroke, toHoleIndex: added.holeIndex)
            return added
        }

        func no() {
            prompter.no(now: now)
        }
    }

    // MARK: - Shots

    /// Rule 4.
    func testWalkingAwayFromAShotTapsTheWristAndAsks() {
        let play = Play()
        play.walk(north: 150)
        let swing = play.hitShot()

        play.walk(north: 162)
        XCTAssertNil(play.prompter.pane, "12 m from the shot")
        XCTAssertEqual(play.wristTaps, 0)

        play.walk(north: 168)
        let question = play.question
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(question?.candidate.suggestion.timestamp, swing.timestamp)
        XCTAssertEqual(question?.candidate.isPutt, false)
        XCTAssertEqual(question?.candidate.holeIndex, 0)
        XCTAssertEqual(question?.holeNumber, 1)
        XCTAssertEqual(question?.distance, 163, "150 m from the center of the green")
        XCTAssertTrue(play.prompter.waiting.isEmpty)

        play.walk(north: 200)
        XCTAssertEqual(play.wristTaps, 1, "One wrist tap for the question")
    }

    /// Rule 3.
    func testALookAtTheSpotAsksWithNoWristTap() {
        let play = Play()
        play.walk(north: 150)
        let swing = play.hitShot()

        play.look()

        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, swing.timestamp)
        XCTAssertEqual(play.wristTaps, 0)
    }

    /// Rule 3: a player who steps aside after the shot, to wait for the others, is still asked.
    func testALookSomeMetersFromTheSpotStillAsks() {
        let play = Play()
        play.walk(north: 150)
        let swing = play.hitShot()
        play.walk(north: 162)

        play.look()

        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, swing.timestamp, "12 m from the shot")
        XCTAssertEqual(play.wristTaps, 0)
    }

    /// Rules 12 and 16: a look aside from the spot that is not answered leaves the wrist tap to come.
    func testAfterATimeoutAsideFromTheSpotWalkingAwayStillAsks() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.walk(north: 160)
        play.look()
        play.stand(10)
        XCTAssertNil(play.prompter.pane)
        play.lookAway()

        play.walk(north: 175)

        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertNotNil(play.question)
    }

    func testASwingWhileWalkingAndASoftSwingAreNotAskedAbout() {
        let play = Play()
        play.walk(north: 100)
        play.swing()
        play.walk(north: 150)
        play.stand(10)
        play.swing(peakG: 6)
        play.stand(3)
        play.look()
        play.walk(north: 200)

        XCTAssertNil(play.prompter.pane)
        XCTAssertEqual(play.wristTaps, 0)
    }

    /// Rules 7 and 8.
    func testYesAddsTheStrokeWithTheGuessedClubThenShowsTheClubPane() throws {
        let play = Play()
        play.walk(north: 150)
        let swing = play.hitShot()
        play.walk(north: 170)

        let added = try XCTUnwrap(play.yes())

        XCTAssertEqual(added.holeIndex, 0)
        XCTAssertEqual(added.stroke.origin, .suggestion(id: StrokeSuggestion.id(at: swing.timestamp)))
        XCTAssertEqual(added.stroke.hitAt, swing.timestamp)
        XCTAssertEqual(added.stroke.latitude, Self.coordinate(north: 150, east: 0).lat, accuracy: 1e-6)
        XCTAssertEqual(added.stroke.clubID, "5i", "163 yards")
        let choice = try XCTUnwrap(play.clubChoice)
        XCTAssertEqual(choice.strokeID, added.stroke.id)
        XCTAssertEqual(choice.guess?.id, "5i")
        XCTAssertEqual(choice.clubs, play.bag.clubs)
        XCTAssertTrue(choice.clubs.contains { $0.kind == .putter }, "A long chip can be hit with the putter")
    }

    func testPickingAnotherClubChangesTheStrokesClubAndPickingTheGuessDoesNot() throws {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.walk(north: 170)
        let added = try XCTUnwrap(play.yes())
        let sevenIron = try XCTUnwrap(Club.named("7i"))

        let change = play.prompter.pickClub(sevenIron, now: play.now)

        XCTAssertEqual(change?.strokeID, added.stroke.id)
        XCTAssertEqual(change?.club, sevenIron)
        XCTAssertNil(play.prompter.pane)

        let other = Play()
        other.walk(north: 150)
        other.hitShot()
        other.walk(north: 170)
        other.yes()
        XCTAssertNil(other.prompter.pickClub(try XCTUnwrap(Club.named("5i")), now: other.now))
        XCTAssertNil(other.prompter.pane)
    }

    func testTheClubPaneKeepsTheGuessWhenNotTapped() throws {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.walk(north: 170)
        play.look()
        play.yes()
        XCTAssertNotNil(play.clubChoice)

        play.stand(9)
        XCTAssertNotNil(play.clubChoice)
        play.stand(1)

        XCTAssertNil(play.prompter.pane)
        XCTAssertEqual(play.round.hole(at: 0).strokes.map(\.clubID), ["5i"])
    }

    func testAnEmptyBagHasNoClubPane() throws {
        let play = Play()
        play.bag = GolfBag(ids: [])
        play.walk(north: 150)
        play.hitShot()
        play.walk(north: 170)

        let added = try XCTUnwrap(play.yes())

        XCTAssertNil(added.stroke.clubID)
        XCTAssertNil(play.prompter.pane)
    }

    /// Rule 10.
    func testNoClosesThePaneAndTheShotIsNotAskedAboutAgain() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.look()
        XCTAssertNotNil(play.question)

        play.no()
        XCTAssertNil(play.prompter.pane)
        play.lookAway()
        play.look()
        XCTAssertNil(play.prompter.pane, "Another look at the spot")
        play.walk(north: 180)
        XCTAssertNil(play.prompter.pane, "Walking away")
        play.walk(north: 150)
        play.look()
        XCTAssertNil(play.prompter.pane, "Back at the spot")
        XCTAssertEqual(play.wristTaps, 0)
        XCTAssertTrue(play.round.allStrokes.isEmpty, "No adds nothing")
    }

    /// Rules 11 and 18.
    func testANewerFullSwingAtTheSpotAsksAgainAfterNo() {
        let play = Play()
        play.walk(north: 150)
        play.stand(10)
        let practice = play.swing(peakG: 12)
        play.stand(10)
        play.look()
        XCTAssertNotNil(play.question)
        play.no()
        play.lookAway()

        play.stand(5)
        let shot = play.swing(peakG: 25)
        play.stand(3)
        play.walk(north: 170)

        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.id, StrokeSuggestion.id(at: practice.timestamp), "Practice swings and the shot are one suggestion")
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, shot.timestamp)
    }

    /// Rule 11: the newer swing counts even when it is not the strongest at the spot.
    func testANewerFullSwingThatIsWeakerStillAsksAgainAfterNo() {
        let play = Play()
        play.walk(north: 150)
        play.stand(10)
        play.swing(peakG: 25)
        play.stand(10)
        play.look()
        XCTAssertNotNil(play.question)
        play.no()
        play.lookAway()

        play.stand(5)
        play.swing(peakG: 15)
        play.stand(3)
        play.walk(north: 170)

        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertNotNil(play.question)
    }

    /// Rules 12 and 13.
    func testNoTapOnALitScreenClosesThePaneAfterTheTimeoutAndALookAsksAgain() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.look()

        play.stand(9)
        XCTAssertNotNil(play.question)
        play.stand(1)
        XCTAssertNil(play.prompter.pane, "10 seconds")

        play.lookAway()
        play.look()
        XCTAssertNotNil(play.question, "Still to ask: asked at every look at the spot")
        XCTAssertEqual(play.wristTaps, 0)
    }

    /// Rule 13.
    func testTheTimeoutIsTheSetting() {
        let play = Play()
        play.prompter.timeout = 5
        play.walk(north: 150)
        play.hitShot()
        play.look()

        play.stand(4)
        XCTAssertNotNil(play.question)
        play.stand(1)
        XCTAssertNil(play.prompter.pane)
    }

    /// Rule 19.
    func testThePanesTimeCountsOnlyWhileTheScreenIsLit() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.walk(north: 168)
        XCTAssertEqual(play.wristTaps, 1)

        play.walk(north: 198)
        XCTAssertNotNil(play.question, "20 seconds on a dark screen")
        play.look()
        play.stand(6)
        play.lookAway()
        play.stand(10)
        XCTAssertNotNil(play.question, "6 seconds seen, then dark again")
        play.look()
        play.stand(3)
        XCTAssertNotNil(play.question, "9 seconds seen")
        play.stand(1)
        XCTAssertNil(play.prompter.pane, "10 seconds seen")
    }

    /// Rule 19.
    func testAQuestionNotLookedAtFor30SecondsIsDropped() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.walkNorthUntilAsked()
        XCTAssertEqual(play.wristTaps, 1)

        // The pane's time is checked a second after the fix that asked
        play.stand(28)
        XCTAssertNotNil(play.question, "29 seconds")
        play.stand(1)
        XCTAssertNil(play.prompter.pane, "30 seconds")
    }

    /// Rule 16.
    func testAfterATimeoutWalkingAwayAsksAgainOnlyOnceThePlayerHasBeenBack() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.walk(north: 168)
        XCTAssertEqual(play.wristTaps, 1)
        play.walk(north: 230)
        XCTAssertNil(play.prompter.pane, "Never looked at")

        // GPS around the 15 m line must not tap the wrist again and again
        play.walk(north: 166)
        play.walk(north: 164)
        play.walk(north: 190)
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertNil(play.prompter.pane)

        play.walk(north: 152)
        play.walk(north: 175)
        XCTAssertEqual(play.wristTaps, 2, "Back within 5 m of the spot, then away again")
        XCTAssertNotNil(play.question)
    }

    /// Rules 12 and 16: a timeout at the spot leaves the wrist tap to come.
    func testAfterATimeoutAtTheSpotWalkingAwayStillAsks() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.look()
        play.stand(10)
        XCTAssertNil(play.prompter.pane)
        play.lookAway()

        play.walk(north: 170)

        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertNotNil(play.question)
    }

    /// Rules 17 and 18.
    func testAfterATimeoutANewerFullSwingAtTheSpotAsksAgain() {
        let play = Play()
        play.walk(north: 150)
        play.stand(10)
        let first = play.swing(peakG: 20)
        play.stand(2)
        play.walk(north: 166)
        XCTAssertEqual(play.wristTaps, 1)
        play.look()
        play.stand(10)
        XCTAssertNil(play.prompter.pane, "No tap")
        play.lookAway()

        // 8 m from the first swing: not back at the spot, but the same spot to `StrokeFinder`
        play.walk(north: 158)
        play.stand(4)
        play.swing(peakG: 15)
        play.stand(6)
        XCTAssertEqual(play.wristTaps, 1)
        play.walk(north: 180)

        XCTAssertEqual(play.wristTaps, 2)
        XCTAssertEqual(play.question?.id, StrokeSuggestion.id(at: first.timestamp))
    }

    /// Rules 5 and 22.
    func testAShotLeftBehindWhileAnotherIsAskedAboutWaitsWithNoSecondWristTap() {
        let play = Play()
        play.walk(north: 100)
        let first = play.hitShot()
        // A duff: the next shot is 20 m on, and the first question is still up when it is hit
        play.walk(north: 120)
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, first.timestamp)
        play.stand(6)
        let second = play.swing()
        play.stand(3)
        XCTAssertTrue(play.prompter.waiting.isEmpty, "Still at the second shot")

        play.walk(north: 138)
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, first.timestamp)
        XCTAssertEqual(play.prompter.waiting.map(\.candidate.suggestion.timestamp), [second.timestamp])

        play.no()
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, second.timestamp)
        play.no()
        XCTAssertNil(play.prompter.pane)
    }

    /// Rule 26.
    func testOfSeveralShotsAtOneSpotOnlyTheStrongestIsAskedAbout() {
        let play = Play()
        play.walk(north: 100)
        // Practice swings on the tee, a wait for the group ahead, then the shot from 6 m away
        play.hitShot(peakG: 12)
        play.stand(70)
        play.walk(north: 106)
        let shot = play.hitShot(peakG: 25)

        play.walk(north: 130)
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, shot.timestamp)
        XCTAssertTrue(play.prompter.waiting.isEmpty, "The practice swings are not asked about")

        play.yes()
        _ = play.prompter.pickClub(Club.named("dr")!, now: play.now)
        play.walk(north: 200)
        play.walk(north: 100)
        play.look()
        XCTAssertNil(play.prompter.pane, "Nor once the shot is a stroke")
        XCTAssertEqual(play.wristTaps, 1)
    }

    /// Rule 26: a swing made while waiting, after the shot, is not the shot.
    func testASofterSwingLongAfterTheShotAtItsSpotIsNotAskedAbout() {
        let play = Play()
        play.walk(north: 100)
        let shot = play.hitShot(peakG: 25)
        // Waiting for the others to hit
        play.stand(70)
        play.hitShot(peakG: 14)

        play.walk(north: 130)
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, shot.timestamp)
        XCTAssertTrue(play.prompter.waiting.isEmpty)

        play.no()
        play.walk(north: 200)
        XCTAssertNil(play.prompter.pane, "No to the shot does not bring the softer swing up")
        XCTAssertEqual(play.wristTaps, 1)
    }

    /// Rule 26: the softer swing is not asked about either once the shot is a stroke.
    func testASofterSwingAtTheSpotOfAShotAnsweredYesIsNotAskedAbout() {
        let play = Play()
        play.bag = GolfBag(ids: [])
        play.walk(north: 100)
        play.hitShot(peakG: 25)
        play.look()
        XCTAssertNotNil(play.yes())
        play.lookAway()
        play.stand(70)
        play.hitShot(peakG: 14)

        play.walk(north: 130)

        XCTAssertNil(play.prompter.pane)
        XCTAssertEqual(play.wristTaps, 0)
        XCTAssertEqual(play.round.allStrokes.count, 1)
    }

    /// Rule 26: a look between the practice swings and the shot still asks.
    func testPracticeSwingsAreAskedAboutAtALookBeforeTheShotIsHit() {
        let play = Play()
        play.walk(north: 100)
        let practice = play.hitShot()

        play.look()
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, practice.timestamp)
    }

    /// Rule 27: a look right after a practice swing is for the yardage.
    func testALookRightAfterAFullSwingDoesNotAsk() {
        let play = Play()
        play.walk(north: 150)
        let swing = play.hitShot(thenStand: 9)

        play.look()
        XCTAssertNil(play.prompter.pane, "9 seconds after the swing")
        play.lookAway()

        play.stand(1)
        play.look()
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, swing.timestamp, "10 seconds after the swing")
    }

    /// Rule 27: the wait is from the last full swing at the spot.
    func testALookRightAfterANewerFullSwingAtTheSpotDoesNotAsk() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.swing()
        play.stand(3)

        play.look()
        XCTAssertNil(play.prompter.pane)
        play.lookAway()

        play.walk(north: 168)
        XCTAssertEqual(play.wristTaps, 1, "Walking away still asks")
        XCTAssertNotNil(play.question)
    }

    /// Rule 28.
    func testAfterAMissedWristTapTheNextLookAnywhereAsksOnce() {
        let play = Play()
        play.walk(north: 150)
        let swing = play.hitShot()
        play.walk(north: 230)
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertNil(play.prompter.pane, "Never looked at")

        play.look()
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, swing.timestamp, "80 m from the shot")
        XCTAssertEqual(play.wristTaps, 1, "No second wrist tap")

        play.stand(10)
        XCTAssertNil(play.prompter.pane, "Looked at and not answered")
        play.lookAway()
        play.look()
        XCTAssertNil(play.prompter.pane, "Asked once")
    }

    /// Rule 28.
    func testAMissedWristTapAnsweredYesAtTheNextLookAddsTheStroke() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.walk(north: 230)
        play.look()

        XCTAssertNotNil(play.yes())
        XCTAssertEqual(play.round.allStrokes.count, 1)
    }

    /// Rule 28: a question the player saw and did not answer is not a missed wrist tap.
    func testAQuestionSeenAndNotAnsweredIsNotAskedAboutAtALookElsewhere() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.walk(north: 168)
        XCTAssertEqual(play.wristTaps, 1)
        play.look()
        play.walk(north: 190)
        XCTAssertNil(play.prompter.pane, "10 seconds seen")
        play.lookAway()

        play.walk(north: 230)
        play.look()
        XCTAssertNil(play.prompter.pane)
    }

    /// Rule 28: two missed wrist taps are asked about one after the other, oldest first.
    func testTwoMissedWristTapsAreAskedAboutOldestFirst() {
        let play = Play()
        play.walk(north: 100)
        let first = play.hitShot()
        play.walk(north: 180)
        let second = play.hitShot()
        play.walk(north: 260)
        XCTAssertEqual(play.wristTaps, 2)
        XCTAssertNil(play.prompter.pane)

        play.look()
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, first.timestamp)
        XCTAssertEqual(play.prompter.waiting.map(\.candidate.suggestion.timestamp), [second.timestamp])
    }

    /// A stroke goes in its hole in the order it was hit, also when Yes comes late.
    func testAMissedShotAnsweredYesAfterALaterOneGoesBeforeIt() throws {
        let play = Play()
        play.walk(north: 100)
        let first = play.hitShot()
        play.walk(north: 180)
        XCTAssertNil(play.prompter.pane, "Never looked at")
        let second = play.hitShot()
        play.look()
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, first.timestamp, "The missed one first")
        play.no()
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, second.timestamp)
        play.yes()
        _ = play.prompter.pickClub(try XCTUnwrap(play.clubChoice?.guess), now: play.now)
        XCTAssertEqual(play.round.hole(at: 0).strokes.map(\.hitAt), [second.timestamp])
    }

    // MARK: - Putts

    /// Rules 4, 5, 7 and 9.
    func testAHolesPuttsAreAskedAboutTogetherOnceThePlayerHasLeftTheGreen() throws {
        let play = Play()
        play.walk(north: 290)
        let first = play.hitPutt()
        play.walk(north: 299)
        let second = play.hitPutt()

        // The green's edge is 15 m east of its center, and the green zone ends 10 m past it
        play.walk(north: 299, east: 24)
        XCTAssertNil(play.prompter.pane, "Still in the green zone, 24 m from the second putt")
        XCTAssertEqual(play.wristTaps, 0)

        play.walk(north: 299, east: 28)
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, first.timestamp, "Oldest first")
        XCTAssertEqual(play.question?.candidate.isPutt, true)
        XCTAssertEqual(play.question?.distance, 35, "10 m is 33 feet")
        XCTAssertEqual(play.prompter.waiting.map(\.candidate.suggestion.timestamp), [second.timestamp])

        let firstStroke = try XCTUnwrap(play.yes())
        XCTAssertEqual(firstStroke.stroke.clubID, "pu")
        XCTAssertEqual(firstStroke.stroke.hitAt, first.timestamp)
        XCTAssertEqual(firstStroke.stroke.origin, .suggestion(id: StrokeSuggestion.id(at: first.timestamp)))
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, second.timestamp, "No club pane for a putt")
        XCTAssertEqual(play.question?.distance, 5, "Never under 5 feet")

        let secondStroke = try XCTUnwrap(play.yes())
        XCTAssertEqual(secondStroke.stroke.clubID, "pu")
        XCTAssertNil(play.prompter.pane)
        XCTAssertEqual(play.round.hole(at: 0).strokes.map(\.id), [firstStroke.stroke.id, secondStroke.stroke.id])
        XCTAssertEqual(play.wristTaps, 1, "One wrist tap for both")
    }

    /// Rule 4, for putts: nothing is asked while the player is still putting.
    func testALongPuttIsNotAskedAboutOnTheWalkToTheBall() {
        let play = Play()
        play.walk(north: 287)
        play.hitPutt()

        play.walk(north: 312)
        play.stand(20)

        XCTAssertNil(play.prompter.pane, "25 m from the putt, and still on the green")
        XCTAssertEqual(play.wristTaps, 0)
    }

    /// Rule 3.
    func testALookAtAPuttsSpotAsksWithNoWristTap() {
        let play = Play()
        play.walk(north: 290)
        let putt = play.hitPutt()

        play.look()

        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, putt.timestamp)
        XCTAssertEqual(play.question?.candidate.isPutt, true)
        XCTAssertEqual(play.wristTaps, 0)
    }

    /// Rule 10. Rule 11 is for shots only: each putt is its own suggestion.
    func testNoToAPuttIsFinalAndALaterPuttAtTheSpotIsItsOwnQuestion() {
        let play = Play()
        play.walk(north: 290)
        play.hitPutt()
        play.look()
        play.no()
        play.lookAway()

        let again = play.hitPutt()
        play.walk(north: 290, east: 40)

        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, again.timestamp)
        XCTAssertTrue(play.prompter.waiting.isEmpty, "The putt answered No is not asked about again")
    }

    /// Rules 15 and 16.
    func testNoTapAlsoClosesTheQuestionsWaitingBehindIt() {
        let play = Play()
        play.walk(north: 290)
        let first = play.hitPutt()
        play.walk(north: 299)
        let second = play.hitPutt()
        play.walk(north: 299, east: 28)
        XCTAssertEqual(play.prompter.waiting.count, 1)

        play.walk(north: 299, east: 80)
        XCTAssertNil(play.prompter.pane, "Never looked at")
        play.walk(north: 299, east: 120)
        XCTAssertEqual(play.wristTaps, 1, "Neither is asked about again by walking on")

        // Back at the second putt's spot, 9 m from the first's: a look asks about both again
        play.walk(north: 299, east: 0)
        play.look()
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, first.timestamp)
        XCTAssertEqual(play.prompter.waiting.map(\.candidate.suggestion.timestamp), [second.timestamp])
        XCTAssertEqual(play.wristTaps, 1)
    }

    /// Rule 9.
    func testAPuttWithNoPutterInTheBagHasNoClub() throws {
        let play = Play()
        play.bag = GolfBag(ids: ["dr", "7i"])
        play.walk(north: 290)
        play.hitPutt()
        play.look()

        let added = try XCTUnwrap(play.yes())

        XCTAssertNil(added.stroke.clubID)
        XCTAssertNil(play.prompter.pane)
    }

    func testAStopOnTheGreenWithNoPuttIsNotAskedAbout() {
        let play = Play()
        play.walk(north: 295)
        play.stand(60)
        play.look()
        play.walk(north: 295, east: 60)

        XCTAssertNil(play.prompter.pane)
        XCTAssertEqual(play.wristTaps, 0)
    }

    // MARK: - The hole of a stroke

    func testTheLastPuttAnsweredAfterTheWatchMovedOnGoesOnItsOwnHole() throws {
        let play = Play()
        play.walk(north: 299)
        play.hitPutt()
        play.walk(north: 299, east: 28)
        XCTAssertNotNil(play.question)

        // Hole 2's tee
        play.walk(north: 300, east: 50)
        play.playHole(1)
        play.look()
        XCTAssertEqual(play.question?.holeNumber, 1, "The question names the stroke's hole, not the one the watch shows")

        let added = try XCTUnwrap(play.yes())

        XCTAssertEqual(added.holeIndex, 0)
        XCTAssertEqual(play.round.playingHoleIndex, 1)
        XCTAssertEqual(play.round.hole(at: 0).strokes.count, 1)
        XCTAssertTrue(play.round.hole(at: 1).strokes.isEmpty)
    }

    func testTheLastPuttIsStillAskedAboutOnceTheWatchHasMovedOn() {
        let play = Play()
        play.walk(north: 299)
        let putt = play.hitPutt()
        // The watch moves on before the player is out of the green zone
        play.walk(north: 299, east: 20)
        play.playHole(1)

        play.walk(north: 300, east: 50)

        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, putt.timestamp)
        XCTAssertEqual(play.question?.candidate.holeIndex, 0)
        XCTAssertEqual(play.question?.holeNumber, 1)
    }

    func testAnArrowTappedBeforeAShotPutsTheShotOnTheNewHole() {
        // On hole 2's tee, with the watch still on hole 1
        let play = Play(north: 300, east: 50)
        play.stand(5)
        play.playHole(1)
        play.hitShot()

        play.walk(north: 300, east: 72)

        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.holeIndex, 1)
        XCTAssertEqual(play.question?.holeNumber, 2)
        XCTAssertEqual(play.question?.distance, 339, "310 m from the center of hole 2's green")
    }

    func testAnArrowTappedAfterAShotLeavesTheShotOnTheHoleItWasHitOn() {
        let play = Play(north: 300, east: 50)
        play.hitShot()
        play.playHole(1)
        play.stand(2)

        play.walk(north: 300, east: 72)

        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.holeIndex, 0)
        XCTAssertEqual(play.question?.holeNumber, 1, "The player sees the wrong hole, and answers No")
        XCTAssertTrue(play.prompter.waiting.isEmpty, "One question for the one shot")
    }

    func testAnArrowTappedAfterAPuttLeavesThePuttOnTheHoleItWasHitOn() {
        let play = Play()
        play.walk(north: 299)
        play.hitPutt()
        play.playHole(1)
        play.stand(2)

        play.walk(north: 299, east: 28)

        XCTAssertEqual(play.question?.candidate.holeIndex, 0)
        XCTAssertEqual(play.question?.holeNumber, 1)
    }

    // MARK: - What is asked about

    func testOnlyTheHoleBeingPlayedAndTheOneBeforeItAreAskedAbout() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.walk(north: 168)
        play.walk(north: 230)
        XCTAssertNil(play.prompter.pane, "Never looked at")
        XCTAssertEqual(play.prompter.askSince(play.round), Self.start)

        play.playHole(1)
        XCTAssertEqual(play.prompter.askSince(play.round), Self.start, "The hole before is still asked about")
        play.walk(north: 150)
        play.look()
        XCTAssertNotNil(play.question, "Back at the spot, one hole on")
        play.stand(10)
        play.lookAway()

        let reachedHoleTwo = play.round.playingHoleChanges[0].changedAt
        play.playHole(2)
        XCTAssertEqual(play.prompter.askSince(play.round), reachedHoleTwo)
        play.look()
        XCTAssertNil(play.prompter.pane, "Two holes on, it is left for the phone")
        play.walk(north: 180)
        XCTAssertEqual(play.wristTaps, 1)
    }

    /// Rule 23: a wrong tap on an arrow, and the tap back, lose nothing.
    func testAWrongTapOnAnArrowAndBackKeepsWhatWasHitOnTheHole() {
        let play = Play()
        play.walk(north: 150)
        let swing = play.hitShot()
        play.playHole(1)
        play.stand(2)
        play.playHole(0)
        XCTAssertEqual(play.prompter.askSince(play.round), Self.start)

        play.walk(north: 170)
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, swing.timestamp)
        XCTAssertEqual(play.question?.candidate.holeIndex, 0)
    }

    /// Rule 23.
    func testTheOldestTimeAskedAboutIsWhenTheWatchReachedTheHoleBefore() {
        let play = Play(selection: Self.selection(nines: 2))
        func after(_ seconds: TimeInterval) -> Date { Self.start.addingTimeInterval(seconds) }
        play.round.setPlayingHole(1, at: after(600))
        XCTAssertEqual(play.prompter.askSince(play.round), Self.start)
        play.round.setPlayingHole(2, at: after(1200))
        XCTAssertEqual(play.prompter.askSince(play.round), after(600))
        // Back and forth between the two holes changes nothing
        play.round.setPlayingHole(1, at: after(1210))
        play.round.setPlayingHole(2, at: after(1220))
        XCTAssertEqual(play.prompter.askSince(play.round), after(600))
        play.round.setPlayingHole(3, at: after(1800))
        XCTAssertEqual(play.prompter.askSince(play.round), after(1220), "The last time the watch reached the hole before")
    }

    /// Rule 26: a hard practice swing answered No does not hide a softer shot hit later.
    func testASofterShotLongAfterAPracticeSwingAnsweredNoIsAskedAbout() {
        let play = Play()
        play.walk(north: 100)
        play.hitShot(peakG: 25)
        play.look()
        play.no()
        play.lookAway()
        play.stand(70)
        let shot = play.hitShot(peakG: 14)

        play.walk(north: 130)

        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, shot.timestamp)
    }

    func testNothingHitBeforeTheAppLaunchedIsAskedAbout() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        // The watch app starts again: its answers are gone
        play.prompter = StrokePrompter(since: play.now)

        play.look()
        play.walk(north: 180)
        XCTAssertNil(play.prompter.pane)
        XCTAssertEqual(play.wristTaps, 0)

        // What is hit from then on is asked about
        play.stand(70)
        let swing = play.swing()
        play.stand(3)
        play.walk(north: 200)
        XCTAssertEqual(play.wristTaps, 1)
        XCTAssertEqual(play.question?.candidate.suggestion.timestamp, swing.timestamp)
    }

    /// Rule 14: a suggestion is hidden while its stroke exists.
    func testASuggestionThePhoneTurnedIntoAStrokeIsNotAskedAbout() {
        let play = Play()
        play.walk(north: 150)
        let swing = play.hitShot()
        let spot = Self.coordinate(north: 150, east: 0)
        play.round.addStroke(Stroke(coordinate: CLLocationCoordinate2D(latitude: spot.lat, longitude: spot.lon),
                                    origin: .suggestion(id: StrokeSuggestion.id(at: swing.timestamp))), toHoleIndex: 0)

        play.look()
        play.walk(north: 180)

        XCTAssertNil(play.prompter.pane)
        XCTAssertEqual(play.wristTaps, 0)
    }

    func testYesAddsNothingWhenThePhoneTookTheSuggestionWhileThePaneWasUp() {
        let play = Play()
        play.walk(north: 150)
        let swing = play.hitShot()
        play.walk(north: 170)
        XCTAssertNotNil(play.question)
        let spot = Self.coordinate(north: 150, east: 0)
        play.round.addStroke(Stroke(coordinate: CLLocationCoordinate2D(latitude: spot.lat, longitude: spot.lon),
                                    origin: .suggestion(id: StrokeSuggestion.id(at: swing.timestamp))), toHoleIndex: 0)

        XCTAssertNil(play.yes())

        XCTAssertNil(play.prompter.pane)
        XCTAssertEqual(play.round.allStrokes.count, 1)
    }

    /// Rule 14: deleting the stroke brings the suggestion back on the phone's map. The watch
    /// has its answer, and does not ask again.
    func testAStrokeDeletedAfterYesIsNotAskedAboutAgain() throws {
        let play = Play()
        play.bag = GolfBag(ids: [])
        play.walk(north: 150)
        play.hitShot()
        play.look()
        try XCTUnwrap(play.yes())
        play.lookAway()
        play.round.holes[0].strokes = []

        play.look()
        play.walk(north: 180)

        XCTAssertNil(play.prompter.pane)
        XCTAssertEqual(play.wristTaps, 0)
    }

    /// Rule 20.
    func testStrokeFinderRunsOnlyAtALookAfterASwingAndOnceThePlayerHasWalkedAway() {
        let play = Play()
        play.walk(north: 150)
        play.look()
        play.lookAway()
        XCTAssertEqual(play.finderRuns, 0, "Nothing to look for")

        play.hitShot()
        XCTAssertEqual(play.finderRuns, 0, "Standing at the ball")
        play.look()
        XCTAssertEqual(play.finderRuns, 1)
        play.no()
        play.lookAway()

        play.walk(north: 163)
        XCTAssertEqual(play.finderRuns, 1, "13 m away")
        play.walk(north: 168)
        XCTAssertEqual(play.finderRuns, 2, "15 m away: the stop has ended")
        play.walk(north: 250)
        play.look()
        XCTAssertEqual(play.finderRuns, 2)
    }

    // MARK: - The question

    func testTheQuestionsText() {
        let play = Play()
        play.walk(north: 150)
        play.hitShot()
        play.look()
        XCTAssertEqual(play.question?.text, "Did you hit a shot on hole 1 from about 163 yards away?")
        play.no()
        play.lookAway()

        play.walk(north: 290)
        play.hitPutt()
        play.look()
        XCTAssertEqual(play.question?.text, "Did you putt on hole 1 from about 35 feet away?")
        XCTAssertFalse(play.question?.text.contains("swing") ?? true)
    }

    func testTheQuestionsDistanceGoesToThePinWhenItIsKnown() {
        let play = Play()
        let pin = Self.coordinate(north: 310, east: 0)
        XCTAssertTrue(play.round.setPin(CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lon), onHole: 0,
                                        at: Self.start))
        play.walk(north: 150)
        play.hitShot()
        play.look()
        XCTAssertEqual(play.question?.distance, 174, "160 m to the pin")
        play.no()
        play.lookAway()

        play.walk(north: 290)
        play.hitPutt()
        play.look()
        XCTAssertEqual(play.question?.distance, 65, "20 m is 66 feet")
    }

    func testTheQuestionHasNoDistanceWithoutAGreenOnTheMap() {
        let play = Play(selection: Self.selection(withGreens: false))
        play.walk(north: 150)
        play.hitShot()
        play.look()

        XCTAssertNil(play.question?.distance)
        XCTAssertEqual(play.question?.text, "Did you hit a shot on hole 1?")
    }

    func testTheQuestionsHoleIsNumberedThroughTheRound() {
        let round = Round(date: Self.start, courseSelection: Self.selection(nines: 2))
        let spot = Self.coordinate(north: 150, east: 0)
        let shot = StrokeSuggestion(timestamp: Self.start, kind: .swing(peakG: 20),
                                    coordinate: CLLocationCoordinate2D(latitude: spot.lat, longitude: spot.lon))

        let question = StrokePrompter.question(for: StrokePrompter.Candidate(suggestion: shot, holeIndex: 3), round: round)

        XCTAssertEqual(question.holeNumber, 4, "The first hole of the second nine")
        XCTAssertEqual(question.text, "Did you hit a shot on hole 4 from about 163 yards away?")
    }
}
