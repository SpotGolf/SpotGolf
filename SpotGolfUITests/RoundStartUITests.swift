import XCTest

/// Starting a round from the + tab: picking the course, holes and tee, leaving the questions,
/// and a round from start to end. Each test starts on the round list with no round, and ends any
/// round it starts.
final class RoundStartUITests: UITestGroup {
    /// On the round list, with no active round.
    override func isAtGroupStart() -> Bool {
        app.navigationBars["Rounds"].exists && app.buttons["New Round"].exists && !app.buttons["End Round"].exists
    }

    func testSelectCourseAndStartRound() throws {
        app.buttons["New Round"].tap()

        // CourseSelectionView should appear with Broadlands in the list
        let broadlands = app.staticTexts["Broadlands Golf Course"]
        XCTAssertTrue(broadlands.waitToExist(timeout: UIWait.slow), "Broadlands should appear in nearby courses")
        broadlands.tap()

        // The holes step: 18 holes from hole 1 for an 18-hole course, with no nines to pick
        XCTAssertTrue(app.navigationBars["Select Holes"].waitToExist(), "The holes step should appear")
        XCTAssertTrue(app.buttons["18"].isSelected, "18 holes should be picked for an 18-hole course")
        XCTAssertFalse(app.buttons["9"].isSelected)
        XCTAssertFalse(app.staticTexts["Front"].exists, "A course with two nines has no nines to pick")
        XCTAssertTrue(app.buttons["1"].isSelected, "The round should start on hole 1")
        XCTAssertTrue(app.buttons["10"].exists, "Hole 10 should be the other starting hole")
        XCTAssertFalse(app.steppers["StartingHole"].exists, "The stepper is for Shotgun/Other only")

        // Shotgun/Other swaps 1 and 10 for the stepper, and back
        let shotgun = app.switches["ShotgunOther"]
        shotgun.switches.firstMatch.tap()
        XCTAssertTrue(app.steppers["StartingHole"].waitToExist(), "Shotgun/Other should show the stepper")
        XCTAssertFalse(app.buttons["10"].exists, "Shotgun/Other should hide 1 and 10")
        shotgun.switches.firstMatch.tap()
        XCTAssertTrue(app.buttons["10"].waitToExist(), "1 and 10 should show again")
        XCTAssertFalse(app.steppers["StartingHole"].exists)

        // Back is beside Next at the bottom of the list, not in the navigation bar
        let back = app.buttons["Back"]
        let next = app.buttons["Next"]
        XCTAssertFalse(app.navigationBars.buttons["Back"].exists, "Back should not be in the navigation bar")
        XCTAssertEqual(back.frame.midY, next.frame.midY, accuracy: 1, "Back and Next should be side by side")
        XCTAssertLessThan(back.frame.maxX, next.frame.minX, "Back should be left of Next")
        next.tap()

        // The tee step has Back alone in the same place, and it goes back to the holes
        XCTAssertTrue(app.navigationBars["Select Tee"].waitToExist(), "Tee selection should appear")
        XCTAssertFalse(app.navigationBars.buttons["Back"].exists, "Back should not be in the navigation bar")
        app.buttons["Back"].tap()
        XCTAssertTrue(app.navigationBars["Select Holes"].waitToExist(), "Back should show the holes again")
        app.buttons["Next"].tap()

        // Then the tee, which starts the round
        XCTAssertTrue(app.navigationBars["Select Tee"].waitToExist(), "Tee selection should appear")
        let tee = app.buttons["Tee-Gold"]
        XCTAssertTrue(tee.waitToExist(), "The Gold tee should be listed")
        tee.tap()

        // Should navigate directly to the map view
        XCTAssertTrue(app.waitForShownHole(1), "Should navigate to map showing Hole 1")

        // 18 holes play both nines, so the header lists 18 holes
        XCTAssertTrue(app.holeButton(18).exists, "Header should list all 18 holes")
        XCTAssertFalse(app.holeButton(19).exists, "Header should stop at hole 18")

        // The round starts on the Rounds tab, and + opens its map
        app.buttons["Back"].tap()
        XCTAssertTrue(app.navigationBars["Rounds"].waitToExist(), "Back from the map should show the round list")
        XCTAssertTrue(app.staticTexts["Active"].exists, "The round should be at the top of the list")
        let currentRound = app.buttons["Current Round"]
        XCTAssertTrue(currentRound.exists, "+ should be for the round in progress")
        currentRound.tap()
        XCTAssertTrue(app.waitForShownHole(1), "+ should open the round's map")

        endRound()
    }

    func testNineHolesFromTenPlaysTheBackNine() throws {
        app.buttons["New Round"].tap()
        let broadlands = app.staticTexts["Broadlands Golf Course"]
        XCTAssertTrue(broadlands.waitToExist(timeout: UIWait.slow), "Broadlands should appear in nearby courses")
        broadlands.tap()

        XCTAssertTrue(app.navigationBars["Select Holes"].waitToExist(), "The holes step should appear")
        app.buttons["9"].tap()
        app.buttons["10"].tap()
        app.buttons["Next"].tap()
        let tee = app.buttons["Tee-Gold"]
        XCTAssertTrue(tee.waitToExist(), "The Gold tee should be listed")
        tee.tap()

        XCTAssertTrue(app.waitForShownHole(10), "The round should start on hole 10")
        XCTAssertTrue(app.holeButton(18).exists, "Header should list holes 10 to 18")
        XCTAssertFalse(app.holeButton(9).exists, "Header should not list the front nine")

        endRound()
    }

    func testScorecardNamesTheNinesOfACourseWithThreeNines() throws {
        app.buttons["New Round"].tap()
        let search = app.textFields["CourseSearch"]
        XCTAssertTrue(search.waitToExist(), "The search field should be in the tab bar")
        search.tap()
        search.typeText("Interlocken")
        let interlocken = app.staticTexts["Omni Interlocken Resort"]
        XCTAssertTrue(interlocken.waitToExist(timeout: UIWait.slow), "Omni Interlocken should be found")
        interlocken.tap()

        // Three nines, so the two played are picked, here not in the order the course lists them
        XCTAssertTrue(app.navigationBars["Select Holes"].waitToExist(), "The holes step should appear")
        app.buttons["Nine-Vista"].tap()
        app.buttons["Nine-Eldorado"].tap()
        app.buttons["Next"].tap()
        let tee = app.buttons["Tee-Gold"]
        XCTAssertTrue(tee.waitToExist(), "The Gold tee should be listed")
        tee.tap()
        XCTAssertTrue(app.waitForShownHole(1), "The round should start on hole 1")

        element("ScoreBox").tap()
        XCTAssertTrue(element("ScorecardTotal").waitToExist(), "The score box should open the scorecard")
        let nines = [element("ScorecardNine-1"), element("ScorecardNine-2")]
        XCTAssertEqual(nines.map(\.label), ["Vista", "Eldorado"], "The top row should name each nine")
        // Each name is one cell over its nine's holes, above the hole numbers
        for (nine, holes) in zip(nines, [(1, 9), (10, 18)]) {
            let first = element("ScorecardHole-\(holes.0)").frame
            let last = element("ScorecardHole-\(holes.1)").frame
            XCTAssertEqual(nine.frame.minX, first.minX, accuracy: 1)
            XCTAssertEqual(nine.frame.maxX, last.maxX, accuracy: 1)
            XCTAssertEqual(nine.frame.maxY, first.minY, accuracy: 1)
        }
        attachScreenshot("Scorecard nine names")

        app.buttons["CloseScorecard"].tap()
        XCTAssertTrue(element("ScorecardTotal").waitToVanish(), "Close should close the scorecard")
        endRound()
    }

    func testAnotherTabLeavesTheNewRoundQuestions() throws {
        app.buttons["New Round"].tap()
        XCTAssertTrue(app.navigationBars["Select Course"].waitToExist(), "The new round questions should show")
        XCTAssertTrue(app.buttons["New Round"].isSelected, "+ should be the active tab")
        XCTAssertFalse(app.buttons["Cancel"].exists, "Another tab leaves, so there is no Cancel")

        showRounds()
        XCTAssertFalse(app.staticTexts["Active"].exists, "No round should start")
    }

    func testTheSearchFieldSitsAboveTheTabButtons() throws {
        let rounds = app.buttons["Rounds"]
        let buttons = rounds.frame
        app.buttons["New Round"].tap()
        XCTAssertTrue(app.navigationBars["Select Course"].waitToExist(), "The new round questions should show")
        let search = app.textFields["CourseSearch"]
        XCTAssertTrue(search.waitToExist(), "The search field should be in the tab bar")
        XCTAssertEqual(rounds.frame, buttons, "The tab buttons should not move")
        XCTAssertLessThanOrEqual(search.frame.maxY, rounds.frame.minY, "The search field should be above the tab buttons")

        search.tap()
        search.typeText("Broadlands")
        XCTAssertTrue(app.staticTexts["Search Results"].waitToExist(), "Typing should search the courses")
        XCTAssertTrue(app.staticTexts["Broadlands Golf Course"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(rounds.waitToExist(), "The tab buttons should show again when the keyboard goes away")
        XCTAssertEqual(rounds.frame, buttons, "The tab buttons should be where they were")
        XCTAssertEqual(search.value as? String, "Search courses", "Cancel should empty the search")

        showRounds()
    }

    func testFullRoundFlow() throws {
        let locations = LocationTestHelper.loadTestLocations()
        XCTAssertGreaterThanOrEqual(locations.count, 2, "Need at least 2 test locations")

        app.startRoundWithCourse()
        XCTAssertTrue(app.holeButton(18).exists, "Header should list 18 holes")

        var currentHole = 1
        for (index, location) in locations.enumerated() {
            if currentHole != location.hole {
                app.goToHole(location.hole)
                currentHole = location.hole
            }
            XCTAssertTrue(app.holeButton(location.hole).isSelected, "Should be on Hole \(location.hole) for location \(index)")
            LocationTestHelper.setSimulatorLocation(latitude: location.latitude, longitude: location.longitude)
        }

        app.goToHole(1)
        endRound()
    }
}
