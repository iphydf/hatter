import UIKit
import XCTest

/// Tests for the gallery. Most of them use its page "changing".
class GalleryUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        open("changing")
        XCTAssert(item(1).waitForExistence(timeout: 15))
    }

    func open(_ page: String) {
        app.launchEnvironment["GALLERY_PAGE"] = page
        app.launch()
    }

    func item(_ n: Int) -> XCUIElement { app.staticTexts["Item \(n)"] }

    /// Wait for something on the screen. If it doesn't come, we print everything that's there.
    func waitFor(_ element: XCUIElement, timeout: TimeInterval = 5) {
        XCTAssert(element.waitForExistence(timeout: timeout), app.debugDescription)
    }

    func testNewLineInRowShows() {
        app.buttons["Line"].tap()
        XCTAssertGreaterThan(app.staticTexts["Line 2"].frame.height, 0)
    }

    func testJumpToEnd() {
        // Without the older items, the end is also near the start.
        app.buttons["Older"].tap()
        app.buttons["End"].tap()
        XCTAssert(item(60).exists)
        waitFor(app.staticTexts["ListEnd"])
    }

    func testOlderItemsAfterHeading() {
        let before = item(5).frame.minY
        app.buttons["Older"].tap()
        XCTAssertEqual(item(5).frame.minY, before, accuracy: 1)
    }

    func testRowsMoveWithFinger() {
        app.buttons["Older"].tap()
        app.buttons["End"].tap()
        drag(by: 200)
        let before = item(40).frame.minY
        for distance: CGFloat in [200, 200, 200, -200, -200, -200] {
            drag(by: distance)
        }
        XCTAssertEqual(item(40).frame.minY, before, accuracy: 30)
    }

    func testListStaysAtItsEndWhenTheLastRowGrows() {
        open("chat")
        let send = app.buttons["Send"], last = app.staticTexts["Line 8"]
        waitFor(send, timeout: 15)
        send.tap()
        waitFor(last)
        XCTAssertLessThan(last.frame.maxY, send.frame.minY)
    }

    func testListEndsAboveTheHomeBar() {
        open("chats")
        let list = app.scrollViews.firstMatch
        waitFor(list, timeout: 15)
        XCTAssertEqual(list.frame.maxY, app.frame.maxY, accuracy: 1)
        for _ in 1...10 {
            app.swipeUp(velocity: .fast)
        }
        let last = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Contact 60'")).firstMatch
        waitFor(last)
        XCTAssertLessThan(last.frame.maxY, app.frame.maxY - 20)
        // Go to another page and back. We should still see the last row.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chats'")).firstMatch.tap()
        waitFor(app.textFields["Search"])
        XCTAssertFalse(last.exists)
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 300, dy: 0)))
        waitFor(last)
    }

    func testFieldReadsItsNameOnce() {
        open("controls")
        XCTAssert(app.textFields["Name"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Name"].exists)
        XCTAssertFalse(app.staticTexts["Your name"].exists)
        XCTAssert(app.textFields["Search"].exists)
    }

    func testCoveredTextIsHidden() {
        open("controls")
        XCTAssert(app.textFields["Search"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Covered"].exists)
    }

    func testWebPageAndMapTellTheApp() {
        open("embedded")
        waitFor(app.staticTexts["Loaded 1"], timeout: 30)
        app.webViews.firstMatch.tap()
        // The map starts at a latitude of 52 and a longitude of 5.
        app.maps.firstMatch.swipeLeft()
        let region = NSPredicate(format: "label MATCHES '5[12][.][0-9]+,[5-7][.][0-9]+,[0-9.]+'")
        waitFor(app.staticTexts.matching(region).firstMatch)
        // Tapping the page doesn't send the event again.
        XCTAssert(app.staticTexts["Loaded 1"].exists)
    }

    func testColumnGetsTouchesThatButtonIgnores() {
        open("touches")
        let button = app.buttons["Button"]
        waitFor(button, timeout: 15)
        button.press(forDuration: 1)
        waitFor(app.staticTexts["held"])
        let start = button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 150, dy: 0)))
        waitFor(app.staticTexts["swiped"])
        button.tap()
        waitFor(app.staticTexts["tapped"])
    }

    func testButtonHasTheColourOfTheApp() throws {
        open("touches")
        let button = app.buttons["Button"]
        waitFor(button, timeout: 15)
        let picture = try XCTUnwrap(button.screenshot().image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        _ = pixel.withUnsafeMutableBytes { bytes in
            // Draw the picture so that a point above the label is on our only pixel.
            CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(picture, in: CGRect(x: -picture.width / 2, y: -picture.height * 9 / 10,
                                          width: picture.width, height: picture.height))
        }
        XCTAssert(pixel[0] > 200 && pixel[1] < 90 && pixel[2] < 90, "The button is \(pixel), not red.")
    }

    func testEachCallRecords() {
        open("calls")
        waitFor(app.buttons["Start"], timeout: 15)
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        for call in 1...3 {
            app.buttons["Start"].tap()
            // iOS asks for the microphone in the first call.
            if call == 1, allow.waitForExistence(timeout: 5) {
                allow.tap()
            }
            for _ in 1...10 where !app.staticTexts["recording"].exists {
                Thread.sleep(forTimeInterval: 1)
                app.buttons["Count"].tap()
            }
            XCTAssert(app.staticTexts["recording"].exists, "Call \(call) is quiet.")
            app.buttons["End"].tap()
        }
    }

    func testPageFillsTheScreenAfterTurning() {
        open("turning")
        let field = app.textFields["Name"].firstMatch, button = app.buttons["Bottom"]
        waitFor(field, timeout: 15)
        let bottom = button.frame.maxY
        field.tap()
        waitFor(app.keyboards.firstMatch)
        XCTAssertLessThan(button.frame.maxY, bottom - 100)
        // The keyboard goes away with the field.
        XCUIDevice.shared.orientation = .landscapeLeft
        waitFor(app.staticTexts["Wide"])
        XCUIDevice.shared.orientation = .portrait
        waitFor(field)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(button.frame.maxY, bottom, accuracy: 1)
    }

    func testLayoutCases() throws {
        open("layout")
        XCTAssert(app.otherElements["screen"].firstMatch.waitForExistence(timeout: 15))
        continueAfterFailure = true
        let page = try app.snapshot()
        XCTAssertGreaterThanOrEqual(checkBoxes(in: page, screen: page.frame), 39)
    }

    /// Compare the place of each box with its label (see Hatter.LayoutCases), and
    /// count the boxes.
    func checkBoxes(in view: XCUIElementSnapshot, screen: CGRect) -> Int {
        let screen = view.label == "screen" ? view.frame : screen
        // A label inside a text box has the same name, but another size.
        let isBox = view.elementType == .other
            && view.label.range(of: "^[0-9]+ [0-9]+ [0-9]+ [0-9]+$", options: .regularExpression) != nil
        if isBox {
            let at = view.frame.offsetBy(dx: -screen.minX, dy: -screen.minY)
            let place = [at.minX, at.minY, at.width, at.height].map { String(Int($0.rounded())) }
            XCTAssertEqual(place.joined(separator: " "), view.label)
        }
        return view.children.reduce(isBox ? 1 : 0) { $0 + checkBoxes(in: $1, screen: screen) }
    }

    /// Drag slowly and hold at the end so the list doesn't keep scrolling.
    func drag(by distance: CGFloat) {
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: distance)),
                     withVelocity: .slow, thenHoldForDuration: 0.5)
    }
}
