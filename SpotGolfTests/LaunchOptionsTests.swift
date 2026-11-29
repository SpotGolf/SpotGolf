import XCTest
@testable import SpotGolf

final class LaunchOptionsTests: XCTestCase {

    func testNoArgumentsIsANormalLaunch() {
        let options = LaunchOptions(arguments: ["SpotGolf"])

        XCTAssertFalse(options.isUITesting)
        XCTAssertFalse(options.keepsRounds)
        XCTAssertFalse(options.startsRound)
        XCTAssertFalse(options.asksAboutStrokes)
    }

    func testReadsEachArgument() {
        let options = LaunchOptions(arguments: ["SpotGolf", "--ui-testing", "--keep-rounds", "--start-round", "--ask-strokes"])

        XCTAssertTrue(options.isUITesting)
        XCTAssertTrue(options.keepsRounds)
        XCTAssertTrue(options.startsRound)
        XCTAssertTrue(options.asksAboutStrokes)
    }

}
