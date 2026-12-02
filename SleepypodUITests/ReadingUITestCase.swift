import XCTest

/// Shared navigation for reading screens on compact, Duo, and tablet displays.
@MainActor class ReadingUITestCase: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    func revealReadingElement(_ element: XCUIElement, in app: XCUIApplication, initiallyTowardTop: Bool = false,
                              file: StaticString = #filePath, line: UInt = #line) {
        for attempt in 0..<28 {
            // Compact system navigation can expose its own scroll view. Choose
            // the visible reading pane, not whichever scroll view appears first.
            let pane = app.scrollViews.allElementsBoundByIndex.filter {
                let visible = $0.frame.intersection(app.frame)
                return visible.height > 140 && visible.width > 120 && $0.isHittable
            }.max { first, second in first.frame.width * first.frame.height < second.frame.width * second.frame.height }
            let bounds = pane?.frame.intersection(app.frame) ?? app.frame
            let viewport = bounds.insetBy(dx: 8, dy: 70)
            let frame = element.exists ? element.frame : .zero
            if frame.height > 0, element.isHittable,
               viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                XCTAssertGreaterThanOrEqual(frame.minX, app.frame.minX, file: file, line: line)
                XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX, file: file, line: line)
                return
            }
            // Lazy lists can discard a row above the current viewport. Search
            // both directions, and drag inside the content instead of Duo's rail.
            let towardTop = frame.isEmpty ? (attempt < 14 ? initiallyTowardTop : !initiallyTowardTop) : frame.midY < viewport.minY
            let container = pane ?? app
            // The app's Duo panes already exclude the system rail. Their margin
            // avoids the interactive temperature dial; Forms need an interior drag.
            let horizontalPosition = pane?.identifier.hasPrefix("duo.") == true ? 0.02 : 0.35
            // Search long lazy forms at normal speed; once the row has a frame,
            // finish with short, slow drags so landscape cannot overshoot it.
            let searchDistance = bounds.height * 0.5
            let desiredDistance = frame.isEmpty ? (towardTop ? searchDistance : -searchDistance) : (viewport.midY - frame.midY) * 0.5
            let boundedDistance = max(-searchDistance, min(searchDistance, desiredDistance))
            let distance = abs(boundedDistance) < 24 ? (towardTop ? 24.0 : -24.0) : boundedDistance
            let start = container.coordinate(withNormalizedOffset: CGVector(dx: horizontalPosition, dy: distance > 0 ? 0.25 : 0.75))
            let end = start.withOffset(CGVector(dx: 0, dy: distance))
            if frame.isEmpty {
                start.press(forDuration: 0.05, thenDragTo: end)
            } else {
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
            }
        }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Unreachable-reading-control"; attachment.lifetime = .keepAlways; add(attachment)
        XCTFail("The requested reading control could not be revealed", file: file, line: line)
    }

    func navigateBack(in app: XCUIApplication) {
        let systemBack = app.buttons["BackButton"].firstMatch
        if systemBack.exists { systemBack.tap() }
        else { app.navigationBars.buttons.element(boundBy: 0).tap() }
    }
}
