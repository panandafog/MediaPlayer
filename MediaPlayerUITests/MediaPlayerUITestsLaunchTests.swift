//
//  MediaPlayerUITestsLaunchTests.swift
//  MediaPlayerUITests
//
//  Created by Andrey Pantyuhin on 31.05.2026.
//

import XCTest

final class MediaPlayerUITestsLaunchTests: XCTestCase {

#if !os(macOS)
    override class var runsForEachTargetApplicationUIConfiguration: Bool {
        true
    }
#endif

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

#if os(macOS)
    // XCTest's system-wide appearance change waits for unrelated desktop apps.
    // Override Trackfold's appearance for this launch only.
    @MainActor
    func testLaunchLight() {
        captureLaunch(appearance: "Light")
    }

    @MainActor
    func testLaunchDark() {
        captureLaunch(appearance: "Dark")
    }
#else
    @MainActor
    func testLaunch() {
        captureLaunch()
    }
#endif

    @MainActor
    private func captureLaunch(appearance: String? = nil) {
        let app = XCUIApplication()
        if let appearance {
            app.launchEnvironment["TRACKFOLD_UI_TEST_APPEARANCE"] = appearance
        }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = appearance.map { "Launch Screen - \($0)" } ?? "Launch Screen"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
