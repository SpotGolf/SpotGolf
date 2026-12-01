import XCTest
import CourseDataSwift
@testable import SpotGolf

/// The new round answers between the course and the tee: holes, nines and starting hole.
final class RoundSetupTests: XCTestCase {

    /// A course of `nines` nines of nine holes each, named Front, Back, then Third, Fourth.
    private func course(nines: Int) -> Course {
        let names = ["Front", "Back", "Third", "Fourth"]
        return Course(name: "Setup Course",
                      location: CourseLocation(address: "", city: "", state: "", country: "US",
                                               coordinate: Coordinate(lat: 39.0, lon: -105.0)),
                      subCourses: (0..<nines).map { nine in
                          SubCourse(name: names[nine], holes: (1...9).map { Hole(number: $0, par: 4) })
                      })
    }

    // MARK: - One nine

    func testNineHoleCourseDefaultsToNineAndHasNoOtherSteps() {
        let setup = RoundSetup(course: course(nines: 1))

        XCTAssertEqual(setup.holeCount, 9)
        XCTAssertFalse(setup.asksForNines)
        XCTAssertFalse(setup.asksForStartingHole)
        XCTAssertTrue(setup.isComplete)
        XCTAssertEqual(setup.selection.selectedSubCourseIndices, [0])
        XCTAssertEqual(setup.selection.holeCount, 9)
    }

    func testNineHoleCoursePlayedTwiceIsEighteenHoles() {
        var setup = RoundSetup(course: course(nines: 1))
        setup.holeCount = 18
        let selection = setup.selection

        XCTAssertEqual(selection.selectedSubCourseIndices, [0, 0])
        XCTAssertEqual(selection.orderedHoles.map(\.number), Array(1...9) + Array(1...9))
        XCTAssertEqual((0..<18).map(selection.holeNumber(at:)), Array(1...18))
        XCTAssertEqual(selection.holeKey(at: 12)?.subCourse, "Front")
        XCTAssertEqual(selection.holeKey(at: 12)?.number, 4)
        XCTAssertEqual(selection.holeIndexes(subCourse: "Front", number: 4), [3, 12])
        XCTAssertEqual(selection.trimmed.orderedHoles.map(\.number), Array(1...9) + Array(1...9))
    }

    // MARK: - Nine names

    func testOnlyACourseWithThreeOrMoreNinesNamesItsNines() throws {
        XCTAssertFalse(RoundSetup(course: course(nines: 1)).selection.showsNineNames)
        XCTAssertFalse(RoundSetup(course: course(nines: 2)).selection.showsNineNames)

        let selection = CourseSelection(course: course(nines: 3), selectedSubCourseIndices: [2, 0])
        XCTAssertTrue(selection.showsNineNames)
        // The trimmed copy saved with a round has two nines, and still names them
        let decoded = try JSONDecoder().decode(CourseSelection.self, from: JSONEncoder().encode(selection.trimmed))
        for copy in [selection.trimmed, selection.with(tee: "Blue"), selection.trimmed.with(tee: "Blue"), decoded] {
            XCTAssertTrue(copy.showsNineNames)
            XCTAssertEqual(copy.holeKey(at: 0)?.subCourse, "Third")
            XCTAssertEqual(copy.holeKey(at: 9)?.subCourse, "Front")
        }
    }

    func testSelectionsOfATwoNineCourseCodeAsBefore() throws {
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(CourseSelection.test), encoding: .utf8))
        XCTAssertFalse(json.contains("hasManyNines"))
    }

    // MARK: - Two nines

    func testEighteenHoleCourseDefaultsToEighteenFromHoleOne() {
        let setup = RoundSetup(course: course(nines: 2))

        XCTAssertEqual(setup.holeCount, 18)
        XCTAssertFalse(setup.asksForNines)
        XCTAssertTrue(setup.asksForStartingHole)
        XCTAssertEqual(setup.startingHoleOptions, [1, 10])
        XCTAssertTrue(setup.isComplete)
        XCTAssertEqual(setup.selection.selectedSubCourseIndices, [0, 1])
        XCTAssertEqual(setup.selection.startIndex, 0)
    }

    func testFrontAndBackAreFoundByName() {
        let back = SubCourse(name: "Back", holes: (1...9).map { Hole(number: $0, par: 4) })
        let front = SubCourse(name: "Front", holes: (1...9).map { Hole(number: $0, par: 4) })
        let plain = course(nines: 2)
        let backFirst = Course(name: plain.name, location: plain.location, subCourses: [back, front])

        XCTAssertEqual(RoundSetup(course: backFirst).selection.selectedSubCourseIndices, [1, 0])
    }

    func testStartingOnTenPlaysTheBackNineFirst() {
        var setup = RoundSetup(course: course(nines: 2))
        setup.startingHole = 10
        let selection = setup.selection

        XCTAssertEqual(selection.selectedSubCourseIndices, [0, 1])
        XCTAssertEqual(selection.startIndex, 9)
        XCTAssertEqual(selection.holeNumber(at: 0), 10)
        XCTAssertEqual(selection.holeKey(at: 0)?.subCourse, "Back")
        XCTAssertEqual(selection.holeNumber(at: 17), 9)
    }

    func testShotgunStartsOnAnyOfTheEighteen() {
        var setup = RoundSetup(course: course(nines: 2))
        setup.startsOnAnyHole = true
        setup.startingHole = 14

        XCTAssertEqual(setup.startingHoleRange, 1...18)
        XCTAssertEqual(setup.selection.startIndex, 13)
        XCTAssertEqual(setup.selection.holeCount, 18)
    }

    func testTurningShotgunOffGoesBackToHoleOneUnlessOnAnOption() {
        var setup = RoundSetup(course: course(nines: 2))
        setup.startsOnAnyHole = true
        setup.startingHole = 14
        setup.startsOnAnyHole = false
        XCTAssertEqual(setup.startingHole, 1)

        setup.startsOnAnyHole = true
        setup.startingHole = 10
        setup.startsOnAnyHole = false
        XCTAssertEqual(setup.startingHole, 10)
    }

    func testNineHolesOfEighteenPlaysTheNineOfTheStartingHole() {
        var setup = RoundSetup(course: course(nines: 2))
        setup.holeCount = 9
        XCTAssertEqual(setup.startingHoleOptions, [1, 10])
        XCTAssertEqual(setup.selection.selectedSubCourseIndices, [0])
        XCTAssertEqual(setup.selection.startIndex, 0)

        setup.startingHole = 10
        XCTAssertEqual(setup.selection.selectedSubCourseIndices, [1])
        XCTAssertEqual(setup.selection.startIndex, 0)
        XCTAssertEqual(setup.selection.holeCount, 9)
        // The back nine keeps its numbers
        XCTAssertEqual((0..<9).map(setup.selection.holeNumber(at:)), Array(10...18))

        setup.startsOnAnyHole = true
        setup.startingHole = 14
        XCTAssertEqual(setup.startingHoleRange, 1...18)
        XCTAssertEqual(setup.selection.selectedSubCourseIndices, [1])
        XCTAssertEqual(setup.selection.startIndex, 4)
        XCTAssertEqual(setup.selection.holeNumber(at: 0), 14)

        setup.startingHole = 5
        XCTAssertEqual(setup.selection.selectedSubCourseIndices, [0])
        XCTAssertEqual(setup.selection.startIndex, 4)
    }

    // MARK: - Three or more nines

    func testThreeNinesNeedTwoPickedInOrderForEighteen() {
        var setup = RoundSetup(course: course(nines: 3))
        XCTAssertEqual(setup.holeCount, 18)
        XCTAssertTrue(setup.asksForNines)
        XCTAssertEqual(setup.ninesToPick, 2)
        XCTAssertFalse(setup.isComplete)

        setup.toggleNine(2)
        XCTAssertFalse(setup.isComplete)
        setup.toggleNine(0)
        XCTAssertTrue(setup.isComplete)
        XCTAssertEqual(setup.pickOrder(ofNine: 2), 1)
        XCTAssertEqual(setup.pickOrder(ofNine: 0), 2)
        XCTAssertNil(setup.pickOrder(ofNine: 1))

        // A third nine is not picked
        setup.toggleNine(1)
        XCTAssertEqual(setup.pickedNines, [2, 0])
        XCTAssertEqual(setup.selection.selectedSubCourseIndices, [2, 0])
        XCTAssertEqual(setup.startingHoleOptions, [1], "The order of the nines says which is first")

        setup.toggleNine(2)
        XCTAssertEqual(setup.pickedNines, [0])
        XCTAssertFalse(setup.isComplete)
    }

    func testThreeNinesPlayInTheOrderPicked() {
        var setup = RoundSetup(course: course(nines: 3))
        setup.toggleNine(2)
        setup.toggleNine(1)
        let selection = setup.selection

        XCTAssertEqual(selection.startIndex, 0)
        XCTAssertEqual(selection.holeKey(at: 0)?.subCourse, "Third")
        XCTAssertEqual(selection.holeKey(at: 9)?.subCourse, "Back")
    }

    func testThreeNinesCanStillShotgunStart() {
        var setup = RoundSetup(course: course(nines: 3))
        setup.toggleNine(2)
        setup.toggleNine(1)
        setup.startsOnAnyHole = true
        setup.startingHole = 12

        XCTAssertEqual(setup.startingHoleRange, 1...18)
        XCTAssertEqual(setup.selection.startIndex, 11)
        XCTAssertEqual(setup.selection.holeKey(at: 0)?.subCourse, "Back")

        setup.startsOnAnyHole = false
        XCTAssertEqual(setup.startingHole, 1)
    }

    func testNineHolesOfThreeNinesPicksOneNine() {
        var setup = RoundSetup(course: course(nines: 3))
        setup.toggleNine(0)
        setup.toggleNine(1)
        setup.holeCount = 9

        XCTAssertEqual(setup.ninesToPick, 1)
        XCTAssertEqual(setup.pickedNines, [0])
        XCTAssertEqual(setup.startingHoleOptions, [1])
        XCTAssertTrue(setup.isComplete)

        // Another nine replaces the picked one
        setup.toggleNine(2)
        XCTAssertEqual(setup.pickedNines, [2])
        XCTAssertEqual(setup.selection.selectedSubCourseIndices, [2])

        setup.startsOnAnyHole = true
        setup.startingHole = 6
        XCTAssertEqual(setup.startingHoleRange, 1...9)
        XCTAssertEqual(setup.selection.startIndex, 5)
    }

    func testStartingHoleStaysInRange() {
        var setup = RoundSetup(course: course(nines: 3))
        setup.toggleNine(0)
        setup.toggleNine(1)
        setup.startsOnAnyHole = true
        setup.startingHole = 16
        setup.holeCount = 9

        XCTAssertEqual(setup.clampedStartingHole, 9)
        XCTAssertEqual(setup.selection.startIndex, 8)
    }
}
