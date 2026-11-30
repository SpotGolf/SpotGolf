import XCTest

/// The golf bag setup shown at launch until the player has set up their bag. Each test starts on
/// its Golf Bag screen and closes it, so each test launches the app again.
final class BagSetupUITests: UITestGroup {
    private var next: XCUIElement { app.buttons["BagSetupNext"] }
    private var done: XCUIElement { app.buttons["BagSetupDone"] }
    private var later: XCUIElement { app.buttons["BagSetupLater"] }

    override func beforeGroup() {
        launch(["--bag-setup"], waitForList: false)
        XCTAssertTrue(next.waitToExist(timeout: UIWait.slow), "The launch should show the golf bag setup")
    }

    override func isAtGroupStart() -> Bool {
        next.exists && app.navigationBars["Golf Bag"].exists
    }

    /// The club count on Settings' Golf Bag link.
    private func settingsBagLabel() -> String {
        openSettings()
        let openBag = app.buttons["OpenGolfBag"]
        XCTAssertTrue(openBag.waitToExist(), "Settings should have a Golf Bag link")
        return openBag.label
    }

    func testLaterOnTheBagSavesNothingAndShowsTheRoundList() throws {
        XCTAssertEqual(app.navigationBars["Golf Bag"].buttons.count, 0, "The setup has no back button and no Distances button")
        XCTAssertTrue(element("BagSetupIntro").exists, "The setup says why the bag matters")
        XCTAssertEqual(element("BagSetupLaterNote").label, "You can set this up later in Settings.")

        app.buttons["Club-5w"].tap()
        XCTAssertEqual(app.staticTexts["BagCount"].label, "13 of 14 clubs")
        later.tap()

        XCTAssertTrue(app.navigationBars["Rounds"].waitToExist(), "Later should show the round list")
        XCTAssertTrue(settingsBagLabel().contains("14 clubs"), "Later should not save the bag")
        showRounds()
    }

    func testNextSavesTheBagAndDoneSavesTheDistances() throws {
        app.buttons["Club-5w"].tap()
        next.tap()

        let distances = app.navigationBars["Club Distances"]
        XCTAssertTrue(distances.waitToExist(), "Next should show the distances")
        XCTAssertEqual(distances.buttons.count, 0, "The distances have no back button")
        XCTAssertTrue(element("BagSetupIntro").exists, "The setup says why the distances matter")
        XCTAssertEqual(element("BagSetupLaterNote").label, "You can set this up later in Settings.")
        XCTAssertFalse(app.textFields["Distance-5w"].exists, "A club taken out of the bag has no distance to set")

        let driver = app.textFields["Distance-dr"]
        driver.tap()
        driver.typeText("245")
        distances.buttons["Done"].tap()
        XCTAssertTrue(done.waitToExist(), "The setup's buttons should show again once the keyboard closes")
        done.tap()

        XCTAssertTrue(app.navigationBars["Rounds"].waitToExist(), "Done should show the round list")
        let openBag = app.buttons["OpenGolfBag"]
        XCTAssertTrue(settingsBagLabel().contains("13 clubs"), "Next should save the bag")
        openBag.tap()
        app.buttons["EditDistances"].tap()
        XCTAssertTrue(app.textFields["Distance-dr"].waitToExist())
        XCTAssertEqual(app.textFields["Distance-dr"].value as? String, "245", "Done should save the distances")
    }

    func testLaterOnTheDistancesKeepsTheBagAndNotTheDistances() throws {
        app.buttons["Club-5w"].tap()
        next.tap()
        let distances = app.navigationBars["Club Distances"]
        XCTAssertTrue(distances.waitToExist(), "Next should show the distances")

        let driver = app.textFields["Distance-dr"]
        driver.tap()
        driver.typeText("245")
        distances.buttons["Done"].tap()
        XCTAssertTrue(later.waitToExist(), "The setup's buttons should show again once the keyboard closes")
        later.tap()

        XCTAssertTrue(app.navigationBars["Rounds"].waitToExist(), "Later should show the round list")
        let openBag = app.buttons["OpenGolfBag"]
        XCTAssertTrue(settingsBagLabel().contains("13 clubs"), "The bag was saved by Next")
        openBag.tap()
        app.buttons["EditDistances"].tap()
        XCTAssertTrue(app.textFields["Distance-dr"].waitToExist())
        XCTAssertEqual(app.textFields["Distance-dr"].value as? String, "230", "Later should not save the distances")
    }
}
