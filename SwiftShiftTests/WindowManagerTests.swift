import XCTest
import Cocoa
@testable import Swift_Shift_Dev

final class WindowManagerTests: XCTestCase {

    // MARK: - Coordinate Conversion

    func testConvertYCoordinate_flipsYAxis() {
        // In AppKit, y=0 is at bottom; in CoreGraphics, y=0 is at top
        // convertYCoordinateBecauseTheAreTwoFuckingCoordinateSystems flips relative to main display height
        let mainDisplayHeight = CGDisplayBounds(CGMainDisplayID()).height
        let point = NSPoint(x: 100, y: 200)

        let converted = WindowManager.convertYCoordinateBecauseTheAreTwoFuckingCoordinateSystems(point: point)

        XCTAssertEqual(converted.x, 100)
        XCTAssertEqual(converted.y, mainDisplayHeight - 200)
    }

    func testConvertYCoordinate_doubleConversionIsIdentity() {
        let original = NSPoint(x: 500, y: 300)
        let convertedOnce = WindowManager.convertYCoordinateBecauseTheAreTwoFuckingCoordinateSystems(point: original)
        let convertedTwice = WindowManager.convertYCoordinateBecauseTheAreTwoFuckingCoordinateSystems(point: convertedOnce)

        XCTAssertEqual(convertedTwice.x, original.x, accuracy: 0.01)
        XCTAssertEqual(convertedTwice.y, original.y, accuracy: 0.01)
    }

    func testConvertYCoordinate_atOrigin() {
        let converted = WindowManager.convertYCoordinateBecauseTheAreTwoFuckingCoordinateSystems(point: NSPoint(x: 0, y: 0))
        let mainDisplayHeight = CGDisplayBounds(CGMainDisplayID()).height

        XCTAssertEqual(converted.x, 0)
        XCTAssertEqual(converted.y, mainDisplayHeight)
    }

    // MARK: - Window Bounds

    func testGetWindowBounds_producesCorrectCorners() {
        let location = NSPoint(x: 100, y: 200)
        let size = CGSize(width: 300, height: 400)
        let displayHeight = CGDisplayBounds(CGMainDisplayID()).height

        let bounds = WindowManager.getWindowBounds(windowLocation: location, windowSize: size)

        // The function converts the Y coordinate: y' = displayHeight - y
        let expectedY = displayHeight - location.y

        // topLeft: the point itself after conversion
        XCTAssertEqual(bounds.topLeft.x, location.x, accuracy: 0.01)
        XCTAssertEqual(bounds.topLeft.y, expectedY, accuracy: 0.01)

        // topRight: x + width
        XCTAssertEqual(bounds.topRight.x, location.x + size.width, accuracy: 0.01)
        XCTAssertEqual(bounds.topRight.y, expectedY, accuracy: 0.01)

        // bottomLeft: x, y - height
        XCTAssertEqual(bounds.bottomLeft.x, location.x, accuracy: 0.01)
        XCTAssertEqual(bounds.bottomLeft.y, expectedY - size.height, accuracy: 0.01)

        // bottomRight: x + width, y - height
        XCTAssertEqual(bounds.bottomRight.x, location.x + size.width, accuracy: 0.01)
        XCTAssertEqual(bounds.bottomRight.y, expectedY - size.height, accuracy: 0.01)
    }

    func testGetWindowBounds_withZeroSize() {
        let location = NSPoint(x: 0, y: 0)
        let size = CGSize(width: 0, height: 0)

        let bounds = WindowManager.getWindowBounds(windowLocation: location, windowSize: size)
        let displayHeight = CGDisplayBounds(CGMainDisplayID()).height

        // All corners should be at the same point (top-left after conversion)
        XCTAssertEqual(bounds.topLeft.x, 0, accuracy: 0.01)
        XCTAssertEqual(bounds.topLeft.y, displayHeight, accuracy: 0.01)
        XCTAssertEqual(bounds.topRight.x, 0, accuracy: 0.01)
        XCTAssertEqual(bounds.topRight.y, displayHeight, accuracy: 0.01)
        XCTAssertEqual(bounds.bottomLeft.x, 0, accuracy: 0.01)
        XCTAssertEqual(bounds.bottomLeft.y, displayHeight, accuracy: 0.01)
        XCTAssertEqual(bounds.bottomRight.x, 0, accuracy: 0.01)
        XCTAssertEqual(bounds.bottomRight.y, displayHeight, accuracy: 0.01)
    }

    // MARK: - Window Bounds Structure

    func testWindowBounds_isFullyDefined() {
        let bounds = WindowBounds(
            topLeft: NSPoint(x: 0, y: 100),
            topRight: NSPoint(x: 100, y: 100),
            bottomLeft: NSPoint(x: 0, y: 0),
            bottomRight: NSPoint(x: 100, y: 0)
        )

        XCTAssertEqual(bounds.topLeft.x, 0)
        XCTAssertEqual(bounds.topLeft.y, 100)
        XCTAssertEqual(bounds.topRight.x, 100)
        XCTAssertEqual(bounds.bottomRight.y, 0)
    }
}

final class ScrollResizeTests: XCTestCase {
    func testScrollResizesAroundPointerAnchor() {
        let original = CGRect(x: 100, y: 200, width: 300, height: 400)
        let anchor = CGPoint(x: 175, y: 300)
        let larger = ScrollResizeGeometry.resized(frame: original, anchor: anchor, scrollSteps: 1)
        let smaller = ScrollResizeGeometry.resized(frame: original, anchor: anchor, scrollSteps: -1)

        XCTAssertEqual(larger.width, original.width * ScrollResizeGeometry.scalePerStep, accuracy: 0.001)
        XCTAssertEqual(larger.height, original.height * ScrollResizeGeometry.scalePerStep, accuracy: 0.001)
        XCTAssertEqual(smaller.width, original.width / ScrollResizeGeometry.scalePerStep, accuracy: 0.001)
        XCTAssertEqual(smaller.height, original.height / ScrollResizeGeometry.scalePerStep, accuracy: 0.001)
        XCTAssertEqual((anchor.x - larger.minX) / larger.width, 0.25, accuracy: 0.001)
        XCTAssertEqual((anchor.y - larger.minY) / larger.height, 0.25, accuracy: 0.001)
        XCTAssertEqual((anchor.x - smaller.minX) / smaller.width, 0.25, accuracy: 0.001)
        XCTAssertEqual((anchor.y - smaller.minY) / smaller.height, 0.25, accuracy: 0.001)
    }

    func testScrollDoesNotShrinkBelowSafeSizeOrGrowUndersizedWindow() {
        let normal = ScrollResizeGeometry.resized(frame: CGRect(x: 0, y: 0, width: 300, height: 250), anchor: .zero, scrollSteps: -100)
        XCTAssertEqual(normal.size.width, 160)
        XCTAssertEqual(normal.size.height, 100)

        let small = ScrollResizeGeometry.resized(frame: CGRect(x: 0, y: 0, width: 70, height: 80), anchor: .zero, scrollSteps: -100)
        XCTAssertEqual(small.size.width, 70)
        XCTAssertEqual(small.size.height, 80)
    }

    func testOptionAndRightButtonScrollTriggers() {
        let option: CGEventFlags = .maskAlternate
        XCTAssertTrue(ScrollResizeInput.shouldResize(trigger: .option, flags: option, vertical: 1, horizontal: 0, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(trigger: .off, flags: option, vertical: 1, horizontal: 0, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertTrue(ScrollResizeInput.shouldResize(trigger: .rightButton, flags: [], vertical: 1, horizontal: 0, rightButtonDown: true, hasActiveShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(trigger: .rightButton, flags: [], vertical: 1, horizontal: 0, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertTrue(ScrollResizeInput.shouldResize(trigger: .middleButton, flags: [], vertical: 1, horizontal: 0, middleButtonDown: true, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(trigger: .middleButton, flags: [], vertical: 1, horizontal: 0, middleButtonDown: false, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertTrue(ScrollResizeInput.shouldResize(trigger: .all, flags: [], vertical: 1, horizontal: 0, middleButtonDown: true, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertTrue(ScrollResizeInput.shouldResize(trigger: .both, flags: option, vertical: 1, horizontal: 0, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertTrue(ScrollResizeInput.shouldResize(trigger: .both, flags: [], vertical: 1, horizontal: 0, rightButtonDown: true, hasActiveShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(trigger: .option, flags: [.maskAlternate, .maskShift], vertical: 1, horizontal: 0, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(trigger: .option, flags: option, vertical: 0, horizontal: 1, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(trigger: .option, flags: option, vertical: 1, horizontal: 2, rightButtonDown: false, hasActiveShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(trigger: .option, flags: option, vertical: 1, horizontal: 0, rightButtonDown: false, hasActiveShortcut: true))
    }

    func testScrollDeltaNormalization() {
        XCTAssertEqual(ScrollResizeInput.steps(vertical: 3, precise: false, directionInvertedFromDevice: false), 1)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: -3, precise: false, directionInvertedFromDevice: false), -1)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: 5, precise: true, directionInvertedFromDevice: false), 0.5)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: 50, precise: true, directionInvertedFromDevice: false), 1)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: 5, precise: true, directionInvertedFromDevice: true), -0.5)
    }
}
