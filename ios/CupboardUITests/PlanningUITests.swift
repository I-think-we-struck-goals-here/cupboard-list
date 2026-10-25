import XCTest

@MainActor
final class PlanningUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestMode"] + arguments
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Reminders"].waitForExistence(timeout: 10))
        return app
    }

    func testReminderCreateCompleteAndSwitchPeople() {
        let app = launch()
        app.tabBars.buttons["Reminders"].tap()
        app.buttons["add-reminder"].tap()
        let title = app.descendants(matching: .any)["reminder-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Check the new planner")
        app.buttons["High"].tap()
        app.navigationBars.buttons["Save"].tap()
        let complete = app.buttons["Complete Check the new planner"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        complete.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Completed '")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Reopen Check the new planner"].waitForExistence(timeout: 5))
        app.buttons["Reopen Check the new planner"].tap()
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        app.segmentedControls["reminder-person"].buttons["Adiba"].tap()
        XCTAssertFalse(complete.exists)
        attach(app, name: "Reminders-person-filter")
    }

    func testBothReminderIsOneTaskAcrossPeopleAndCompletesForBoth() {
        let app = launch()
        app.tabBars.buttons["Reminders"].tap()
        app.buttons["add-reminder"].tap()
        let title = app.descendants(matching: .any)["reminder-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        let task = "A shared planning task"
        title.typeText(task)
        app.segmentedControls["reminder-assignee"].buttons["Both"].tap()
        app.buttons["High"].tap()
        app.navigationBars.buttons["Save"].tap()
        let complete = app.buttons["Complete \(task)"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Edit \(task), for Both"].exists)
        app.segmentedControls["reminder-person"].buttons["Adiba"].tap()
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        complete.tap()
        XCTAssertTrue(complete.waitForNonExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Completed '")).firstMatch.tap()
        let reopen = app.buttons["Reopen \(task)"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 5))
        app.segmentedControls["reminder-person"].buttons["Zac"].tap()
        XCTAssertTrue(reopen.waitForExistence(timeout: 5))
        XCTAssertFalse(complete.exists)
        attach(app, name: "Both-reminder-completed-for-both")
    }

    func testLeaveBalancesAndNextYear() {
        let app = launch()
        app.tabBars.buttons["Leave"].tap()
        let zac = app.buttons["leave-balance-zac"]
        let adiba = app.buttons["leave-balance-adiba"]
        XCTAssertTrue(zac.waitForExistence(timeout: 5))
        XCTAssertEqual(zac.value as? String, "6")
        XCTAssertEqual(adiba.value as? String, "3")
        attach(app, name: "Leave-overview")
        adiba.tap()
        XCTAssertTrue(app.buttons["Next leave year"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["leave-detail-balance"].label, "3")
        app.buttons["Next leave year"].tap()
        XCTAssertEqual(app.staticTexts["leave-detail-balance"].label, "16")
        attach(app, name: "Adiba-next-year")
        app.buttons["Done"].tap()
        zac.tap()
        app.buttons["Next leave year"].tap()
        XCTAssertEqual(app.staticTexts["leave-detail-balance"].label, "30")
    }

    func testReserveUndatedLeaveAndEditSettings() {
        let app = launch()
        app.tabBars.buttons["Leave"].tap()
        app.buttons["add-leave"].tap()
        let title = app.textFields["leave-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("A day to decide")
        app.switches["Dates decided"].switches.firstMatch.tap()
        XCTAssertTrue(app.textFields["Days to reserve"].waitForExistence(timeout: 5))
        attach(app, name: "Undated-reservation-editor")
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["leave-balance-zac"].waitForExistence(timeout: 5))
        let balanceUpdated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '5'"), object: app.buttons["leave-balance-zac"])
        wait(for: [balanceUpdated], timeout: 5)
        app.buttons["leave-settings"].tap()
        app.buttons["Adiba's settings"].tap()
        let allowance = app.textFields["leave-annual-days"]
        XCTAssertTrue(allowance.waitForExistence(timeout: 5))
        XCTAssertEqual(allowance.value as? String, "26")
        attach(app, name: "Leave-settings")
    }

    func testLargeTextAndOfflineLocalSave() {
        let app = launch(["-UITestOffline", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"])
        app.tabBars.buttons["Reminders"].tap()
        app.buttons["add-reminder"].tap()
        let title = app.descendants(matching: .any)["reminder-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Saved while offline")
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Complete Saved while offline"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Leave"].tap()
        XCTAssertTrue(app.buttons["leave-balance-zac"].waitForExistence(timeout: 5))
        attach(app, name: "Leave-large-text-offline")
    }

    private func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLivePlanningPersistsAcrossAppRelaunch() async throws {
        let url = URL(string: "http://localhost:8790/api/v2/planning")!
        guard let (_, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-cupboard-test-api") == "isolated-planning" else {
            throw XCTSkip("Start the isolated planning test API to run the network journey.")
        }
        let app = launch(["-UITestPlanningAPIURL", "http://localhost:8790/api/v2/"])
        app.tabBars.buttons["Leave"].tap()
        let balance = app.buttons["leave-balance-adiba"]
        XCTAssertTrue(balance.waitForExistence(timeout: 20))
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '3'"), object: balance)
        await fulfillment(of: [expected], timeout: 20)
        attach(app, name: "Live-database-leave")
        app.tabBars.buttons["Reminders"].tap()
        app.buttons["add-reminder"].tap()
        let title = app.descendants(matching: .any)["reminder-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        let task = "Network QA \(UUID().uuidString.prefix(8))"
        title.typeText(task)
        app.segmentedControls["reminder-assignee"].buttons["Both"].tap()
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Complete \(task)"].waitForExistence(timeout: 5))
        // Read through HTTP until the command is actually acknowledged by Postgres.
        var saved = false
        var savedRecordId: String?
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: url)
            let snapshot = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let records = snapshot?["records"] as? [[String: Any]] ?? []
            let matches = records.filter { ($0["payload"] as? [String: Any])?["title"] as? String == task }
            if let record = matches.first, (record["payload"] as? [String: Any])?["shared"] as? Bool == true {
                XCTAssertEqual(matches.count, 1)
                savedRecordId = record["id"] as? String
                saved = true
                break
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertTrue(saved)
        app.terminate()
        app.launch()
        app.tabBars.buttons["Reminders"].tap()
        XCTAssertTrue(app.buttons["Complete \(task)"].waitForExistence(timeout: 20))
        app.segmentedControls["reminder-person"].buttons["Adiba"].tap()
        XCTAssertTrue(app.buttons["Complete \(task)"].waitForExistence(timeout: 5))
        app.buttons["Edit \(task), for Both"].tap()
        let delete = app.buttons["Delete reminder"]
        if !delete.isHittable { app.swipeUp() }
        delete.tap()
        // The editor and confirmation dialog both expose the same label.
        let confirmation = app.sheets["Delete this reminder?"].buttons["Delete reminder"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.tap()
        XCTAssertTrue(app.buttons["Complete \(task)"].waitForNonExistence(timeout: 5))
        var deleted = false
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: url)
            let snapshot = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let records = snapshot?["records"] as? [[String: Any]] ?? []
            deleted = records.contains {
                $0["id"] as? String == savedRecordId && $0["deleted"] as? Bool == true
            }
            if deleted { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertTrue(deleted)
        attach(app, name: "Live-reminder-deleted")
    }
}
