import XCTest

@MainActor
final class CupboardUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testFixtureLoadsAndQuantityCanIncrease() {
        let app = launchApp()
        XCTAssertTrue(app.buttons["add-item-button"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["A&Z Cupboard"].exists)
        XCTAssertFalse(app.buttons["sync-status"].exists)
        XCTAssertTrue(app.staticTexts["Spaghetti"].waitForExistence(timeout: 5))

        let increase = app.buttons["Increase Spaghetti quantity"]
        XCTAssertTrue(increase.exists)
        increase.tap()
        let quantity = app.buttons["Spaghetti quantity"]
        let updated = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == '3'"),
            object: quantity
        )
        wait(for: [updated], timeout: 3)
    }

    func testAddSearchAndDeleteRecoveryFlow() {
        let app = launchApp()
        let add = app.buttons["add-item-button"]
        let name = app.textFields["item-name-field"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        for _ in 0..<3 where !name.exists {
            app.activate()
            _ = add.waitUntilHittable(timeout: 2)
            add.tap()
            _ = name.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(name.exists)
        name.tap()
        name.typeText("Test oats")

        let category = app.textFields["item-category-field"]
        category.tap()
        category.clearAndType("Breakfast")
        app.buttons["save-item-button"].tap()

        XCTAssertTrue(app.staticTexts["Test oats"].waitForExistence(timeout: 3))
    }

    func testExactDecimalQuantityCanBeEntered() {
        let app = launchApp(
            extraArguments: [
                "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"
            ]
        )
        let quantity = app.buttons["Spaghetti quantity"]
        let field = app.textFields["quantity-field"]
        XCTAssertTrue(quantity.waitForExistence(timeout: 5))
        for _ in 0..<4 {
            if quantity.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(quantity.waitUntilHittable(timeout: 5))

        for _ in 0..<2 where !field.exists {
            quantity.tap()
            _ = field.waitForExistence(timeout: 2)
        }

        XCTAssertTrue(field.exists)
        field.clearAndType("1.25")
        let save = app.buttons["save-quantity-button"]
        XCTAssertTrue(save.waitUntilHittable(timeout: 2))
        save.tap()

        let updated = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == '1.25'"),
            object: quantity
        )
        wait(for: [updated], timeout: 3)
        XCTAssertLessThanOrEqual(quantity.frame.height, 48)

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Decimal quantity at maximum text size"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testEditorExplainsQuantityAndRunningLowThreshold() {
        let app = launchApp()
        XCTAssertTrue(app.buttons["Edit Miso paste"].waitForExistence(timeout: 5))
        app.buttons["Edit Miso paste"].tap()

        XCTAssertTrue(app.staticTexts["Current quantity"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["How much you have now."].exists)
        XCTAssertTrue(app.staticTexts["Running-low threshold"].exists)
        XCTAssertTrue(app.staticTexts["The item is marked Running low at this quantity or below."].exists)
        XCTAssertEqual(app.textFields["item-quantity-field"].label, "Current quantity")
        XCTAssertEqual(app.textFields["item-low-level-field"].label, "Running-low threshold")
    }

    func testOfflineProblemShowsBanner() {
        let app = launchApp(extraArguments: ["-UITestOffline"])
        let status = app.buttons["sync-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(status.label.contains("Offline"))
        status.tap()
        XCTAssertTrue(app.navigationBars["Sync Status"].waitForExistence(timeout: 2))
    }

    func testDeleteAndUndoRestoresTheItem() {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["Miso paste"].waitForExistence(timeout: 5))
        app.buttons["Edit Miso paste"].tap()

        let delete = app.buttons["delete-item-button"]
        for _ in 0..<4 {
            if delete.exists && delete.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(delete.waitForExistence(timeout: 2))
        delete.tap()
        app.buttons["Delete Item"].tap()

        let undo = app.buttons["undo-delete-button"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Miso paste"].exists)
        undo.tap()
        XCTAssertTrue(app.staticTexts["Miso paste"].waitForExistence(timeout: 3))
    }

    func testPullingPastTopSnapsContentBackUnderToolbarAtLargeText() {
        let app = launchApp(
            extraArguments: [
                "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"
            ]
        )
        let scroll = app.scrollViews["cupboard-scroll"]
        let allFilter = app.buttons["filter-All"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        XCTAssertTrue(allFilter.waitForExistence(timeout: 5))
        let initialTop = allFilter.frame.minY

        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)

        let returnedToTop = XCTNSPredicateExpectation(
            predicate: NSPredicate(
                block: { _, _ in abs(allFilter.frame.minY - initialTop) <= 4 }
            ),
            object: allFilter
        )
        wait(for: [returnedToTop], timeout: 2)

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "List returns beneath toolbar after pulling past top"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testMealCanBePlannedForOnePerson() {
        let app = launchApp()
        XCTAssertTrue(app.tabBars.buttons["Meals"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Meals"].tap()

        let dinner = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dinner, not planned'")).firstMatch
        XCTAssertTrue(dinner.waitForExistence(timeout: 5))
        dinner.tap()

        let field = app.textFields["meal-title-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        field.typeText("Pizza")
        app.buttons["add-recipe-link-button"].tap()
        let recipeField = app.textFields["recipe-link-field"]
        XCTAssertTrue(recipeField.waitForExistence(timeout: 2))
        recipeField.tap()
        recipeField.typeText("example.com/pizza")
        app.buttons["Zac only"].tap()
        app.buttons["save-meal-button"].tap()

        XCTAssertTrue(app.staticTexts["Pizza"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Zac only"].exists)
        XCTAssertTrue(app.buttons["open-recipe-link"].exists)
        XCTAssertFalse(app.staticTexts["5 meals planned. Tap any lunch or dinner to add or change it."].exists)
    }

    private func launchApp(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestMode"] + extraArguments
        app.launch()
        return app
    }
}

private extension XCUIElement {
    func waitUntilHittable(timeout: TimeInterval) -> Bool {
        XCTWaiter.wait(
            for: [
                XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "exists == true AND hittable == true"),
                    object: self
                )
            ],
            timeout: timeout
        ) == .completed
    }

    func clearAndType(_ text: String) {
        tap()
        if let value = value as? String, !value.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        typeText(text)
    }
}
