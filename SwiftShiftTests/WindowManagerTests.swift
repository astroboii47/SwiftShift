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

    // MARK: - Issue #201: fullscreen borderless games are never moved

    func testIsFullscreenRect_exactMatch() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertTrue(WindowManager.isFullscreenRect(windowRect: screen, screenFrame: screen))
    }

    func testIsFullscreenRect_withinTolerance() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let borderless = CGRect(x: 1, y: 1, width: 1511, height: 981)
        XCTAssertTrue(WindowManager.isFullscreenRect(windowRect: borderless, screenFrame: screen))
    }

    func testIsFullscreenRect_windowedIsNotFullscreen() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let windowed = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertFalse(WindowManager.isFullscreenRect(windowRect: windowed, screenFrame: screen))
    }

    func testIsFullscreenRect_smallOffsetIsNotFullscreen() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let shifted = CGRect(x: 10, y: 0, width: 1512, height: 982)
        XCTAssertFalse(WindowManager.isFullscreenRect(windowRect: shifted, screenFrame: screen))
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

    func testScrollResizeTriggerValidation() {
        XCTAssertTrue(ScrollResizeInput.shouldResize(triggerActive: true, vertical: 1, horizontal: 0, hasBlockingShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(triggerActive: false, vertical: 1, horizontal: 0, hasBlockingShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(triggerActive: true, vertical: 0, horizontal: 1, hasBlockingShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(triggerActive: true, vertical: 1, horizontal: 2, hasBlockingShortcut: false))
        XCTAssertFalse(ScrollResizeInput.shouldResize(triggerActive: true, vertical: 1, horizontal: 0, hasBlockingShortcut: true))
    }

    func testIndependentScrollResizeAcceptsKeyboardOrMousePath() {
        let configuration = ScrollResizeConfiguration(
            keyboardShortcut: KeyboardShortcut(keyCode: nil, modifierFlags: [.control]),
            mouseButton: .middleRight,
            keyboardEnabled: true,
            mouseEnabled: true,
            independentTriggers: true,
            keyboardMouseButton: .right
        )

        XCTAssertTrue(configuration.mouseCanTriggerIndependently)
        XCTAssertEqual(
            configuration.matchingScrollButtons(buttonsDown: [.right], keyboardActive: true),
            [.right]
        )
        XCTAssertEqual(
            configuration.matchingScrollButtons(buttonsDown: [.middle, .right], keyboardActive: false),
            [.middle, .right]
        )
    }

    func testIndependentScrollResizeKeyboardCanUseScrollWithoutClick() {
        let configuration = ScrollResizeConfiguration(
            keyboardShortcut: KeyboardShortcut(keyCode: nil, modifierFlags: [.control]),
            mouseButton: .middle,
            keyboardEnabled: true,
            mouseEnabled: true,
            independentTriggers: true,
            keyboardMouseButton: .none
        )

        XCTAssertEqual(configuration.keyboardActivationMouseButton, .none)
        XCTAssertEqual(configuration.watchedMouseButtons, [.middle])
    }

    func testCombinedScrollResizeRequiresKeyboardAndSharedMouseButtons() {
        let configuration = ScrollResizeConfiguration(
            keyboardShortcut: KeyboardShortcut(keyCode: nil, modifierFlags: [.control]),
            mouseButton: .middleRight,
            keyboardEnabled: true,
            mouseEnabled: true,
            independentTriggers: false,
            keyboardMouseButton: .left
        )

        XCTAssertFalse(configuration.mouseCanTriggerIndependently)
        XCTAssertEqual(configuration.keyboardActivationMouseButton, .middleRight)
        XCTAssertNil(configuration.matchingScrollButtons(buttonsDown: [.middle, .right], keyboardActive: false))
        XCTAssertEqual(
            configuration.matchingScrollButtons(buttonsDown: [.middle, .right], keyboardActive: true),
            [.middle, .right]
        )
    }

    func testScrollDeltaNormalization() {
        XCTAssertEqual(ScrollResizeInput.steps(vertical: 3, precise: false, directionInvertedFromDevice: false), 1)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: -3, precise: false, directionInvertedFromDevice: false), -1)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: 5, precise: true, directionInvertedFromDevice: false), 0.5)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: 50, precise: true, directionInvertedFromDevice: false), 1)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: 5, precise: true, directionInvertedFromDevice: true), -0.5)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: 5, precise: true, directionInvertedFromDevice: false, inverted: true), -0.5)
        XCTAssertEqual(ScrollResizeInput.steps(vertical: -3, precise: false, directionInvertedFromDevice: false, inverted: true), 1)
    }
}

final class EdgeTilingGeometryTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func testScreenEdgesAndCornersSelectNativeStyleZones() {
        XCTAssertEqual(EdgeTilingGeometry.zone(at: CGPoint(x: 0, y: 450), in: screen), .left)
        XCTAssertEqual(EdgeTilingGeometry.zone(at: CGPoint(x: 1440, y: 450), in: screen), .right)
        XCTAssertEqual(EdgeTilingGeometry.zone(at: CGPoint(x: 720, y: 900), in: screen), .fill)
        XCTAssertEqual(EdgeTilingGeometry.zone(at: CGPoint(x: 0, y: 900), in: screen), .topLeft)
        XCTAssertEqual(EdgeTilingGeometry.zone(at: CGPoint(x: 1440, y: 0), in: screen), .bottomRight)
        XCTAssertNil(EdgeTilingGeometry.zone(at: CGPoint(x: 720, y: 0), in: screen))
        XCTAssertNil(EdgeTilingGeometry.zone(at: CGPoint(x: 720, y: 450), in: screen))
    }

    func testTileTargetsUseVisibleDesktop() {
        let visible = CGRect(x: 0, y: 50, width: 1400, height: 820)
        XCTAssertEqual(EdgeTilingGeometry.targetFrame(for: .fill, in: visible), visible)
        XCTAssertEqual(EdgeTilingGeometry.targetFrame(for: .left, in: visible), CGRect(x: 0, y: 50, width: 700, height: 820))
        XCTAssertEqual(EdgeTilingGeometry.targetFrame(for: .topRight, in: visible), CGRect(x: 700, y: 460, width: 700, height: 410))
    }

    func testAppKitTargetConvertsToAccessibilityCoordinates() {
        let appKit = CGRect(x: 10, y: 450, width: 500, height: 400)
        XCTAssertEqual(
            EdgeTilingGeometry.accessibilityFrame(fromAppKit: appKit, mainScreenHeight: 900),
            CGRect(x: 10, y: 50, width: 500, height: 400)
        )
    }

    func testCoreGraphicsPointerConvertsToAppKitCoordinates() {
        XCTAssertEqual(
            EdgeTilingGeometry.appKitPoint(
                fromCoreGraphics: CGPoint(x: 720, y: 4),
                mainScreenHeight: 900
            ),
            CGPoint(x: 720, y: 896)
        )
    }
}

final class TrackpadGestureInputTests: XCTestCase {
    func testDecodesActiveThreeFingerSampleFromStableFirstContactFields() {
        var bytes = [UInt8](repeating: 0, count: TrackpadGestureInput.touchStride * 3)
        bytes.withUnsafeMutableBytes { raw in
            for index in 0..<3 {
                let base = index * TrackpadGestureInput.touchStride
                raw.storeBytes(of: Int32(4), toByteOffset: base + 20, as: Int32.self)
                raw.storeBytes(of: Float(0.2 + Float(index) * 0.1), toByteOffset: base + 32, as: Float.self)
                raw.storeBytes(of: Float(0.6 + Float(index) * 0.1), toByteOffset: base + 36, as: Float.self)
                raw.storeBytes(of: Float(0.5), toByteOffset: base + 48, as: Float.self)
            }
        }
        let sample = bytes.withUnsafeBytes {
            TrackpadGestureInput.activeThreeFingerSample(touches: $0.baseAddress, touchCount: 3)
        }
        guard let sample else { return XCTFail("Expected an active three-finger sample") }
        XCTAssertEqual(sample.position.x, 0.3, accuracy: 0.0001)
        XCTAssertEqual(sample.position.y, 0.7, accuracy: 0.0001)
        XCTAssertFalse(sample.isForcePressed)
    }

    func testDetectsForceTouchFromRawStateOrContactSize() {
        var bytes = [UInt8](repeating: 0, count: TrackpadGestureInput.touchStride * 3)
        bytes.withUnsafeMutableBytes { raw in
            for index in 0..<3 {
                let base = index * TrackpadGestureInput.touchStride
                raw.storeBytes(of: Int32(index == 1 ? 5 : 4), toByteOffset: base + 20, as: Int32.self)
                raw.storeBytes(of: Float(0.5), toByteOffset: base + 32, as: Float.self)
                raw.storeBytes(of: Float(0.5), toByteOffset: base + 36, as: Float.self)
                raw.storeBytes(of: Float(0.5), toByteOffset: base + 48, as: Float.self)
            }
        }
        let stateSample = bytes.withUnsafeBytes {
            TrackpadGestureInput.activeThreeFingerSample(touches: $0.baseAddress, touchCount: 3)
        }
        XCTAssertEqual(stateSample?.isForcePressed, true)

        bytes.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: Int32(4), toByteOffset: TrackpadGestureInput.touchStride + 20, as: Int32.self)
            raw.storeBytes(of: Float(1.2), toByteOffset: TrackpadGestureInput.touchStride * 2 + 48, as: Float.self)
        }
        let sizeSample = bytes.withUnsafeBytes {
            TrackpadGestureInput.activeThreeFingerSample(touches: $0.baseAddress, touchCount: 3)
        }
        XCTAssertEqual(sizeSample?.isForcePressed, true)
    }

    func testRejectsWrongFingerCountInactiveStateAndInvalidCoordinates() {
        var bytes = [UInt8](repeating: 0, count: TrackpadGestureInput.touchStride * 3)
        bytes.withUnsafeMutableBytes { raw in
            for index in 0..<3 {
                let base = index * TrackpadGestureInput.touchStride
                raw.storeBytes(of: Int32(index == 0 ? 2 : 4), toByteOffset: base + 20, as: Int32.self)
                raw.storeBytes(of: Float(0.5), toByteOffset: base + 32, as: Float.self)
                raw.storeBytes(of: Float(0.5), toByteOffset: base + 36, as: Float.self)
            }
        }
        bytes.withUnsafeBytes {
            XCTAssertNil(TrackpadGestureInput.activeThreeFingerSample(touches: $0.baseAddress, touchCount: 3))
            XCTAssertNil(TrackpadGestureInput.activeThreeFingerSample(touches: $0.baseAddress, touchCount: 2))
        }
    }
}

final class MouseChordTests: XCTestCase {
    func testStagedMiddleThenRightChordSurvivesMissingHIDState() {
        let required: Set<MouseButton> = [.middle, .right]
        let middle = MouseChordInput.stagedChordButtons(
            current: [], button: .middle, isDown: true, enabled: true, requiredButtons: required)
        XCTAssertEqual(middle, [.middle])

        let complete = MouseChordInput.stagedChordButtons(
            current: middle, button: .right, isDown: true, enabled: true, requiredButtons: required)
        XCTAssertEqual(complete, required)

        let released = MouseChordInput.stagedChordButtons(
            current: complete, button: .middle, isDown: false, enabled: true, requiredButtons: required)
        XCTAssertTrue(released.isEmpty)
    }

    func testStagedChordRequiresToggleAndMiddleFirst() {
        let required: Set<MouseButton> = [.middle, .right]
        XCTAssertTrue(MouseChordInput.stagedChordButtons(
            current: [], button: .middle, isDown: true, enabled: false, requiredButtons: required).isEmpty)
        XCTAssertTrue(MouseChordInput.stagedChordButtons(
            current: [], button: .right, isDown: true, enabled: true, requiredButtons: required).isEmpty)
    }

    func testActiveMiddleMoveCanSwitchToResizeOnRightDown() {
        XCTAssertTrue(MouseChordInput.shouldSwitchMoveToResize(
            activeAction: .move,
            pressedButton: .right,
            activeButtons: [.middle],
            currentButtons: [.middle, .right],
            enabled: true,
            resizeButtons: [.middle, .right]
        ))
    }

    func testMoveResizeSwitchRejectsWrongState() {
        XCTAssertFalse(MouseChordInput.shouldSwitchMoveToResize(
            activeAction: .move,
            pressedButton: .right,
            activeButtons: [.middle],
            currentButtons: [.middle, .right],
            enabled: false,
            resizeButtons: [.middle, .right]
        ))
        XCTAssertFalse(MouseChordInput.shouldSwitchMoveToResize(
            activeAction: .resize,
            pressedButton: .right,
            activeButtons: [.middle],
            currentButtons: [.middle, .right],
            enabled: true,
            resizeButtons: [.middle, .right]
        ))
    }
}

final class IndependentTriggerTests: XCTestCase {
    func testMouseCanTriggerWhenKeyboardIsAlsoEnabled() {
        let shortcut = UserShortcut(
            type: .move,
            mouseButton: .middle,
            keyboardEnabled: true,
            mouseEnabled: true,
            independentTriggers: true
        )
        XCTAssertTrue(shortcut.mouseCanTriggerIndependently)
        XCTAssertFalse(shortcut.keyboardRequiresMouseButton)
        XCTAssertEqual(shortcut.keyboardActivationMouseButton, .none)
    }

    func testCombinedModeDoesNotCreateMouseOnlyTrigger() {
        let shortcut = UserShortcut(
            type: .move,
            mouseButton: .middle,
            keyboardEnabled: true,
            mouseEnabled: true,
            independentTriggers: false
        )
        XCTAssertFalse(shortcut.mouseCanTriggerIndependently)
        XCTAssertTrue(shortcut.keyboardRequiresMouseButton)
        XCTAssertEqual(shortcut.keyboardActivationMouseButton, .middle)
    }

    func testMouseOnlyModeRemainsIndependent() {
        let shortcut = UserShortcut(
            type: .move,
            mouseButton: .middle,
            keyboardEnabled: false,
            mouseEnabled: true,
            independentTriggers: false
        )
        XCTAssertTrue(shortcut.mouseCanTriggerIndependently)
    }

    func testIndependentKeyboardCanOptionallyRequireItsOwnClick() {
        let shortcut = UserShortcut(
            type: .resize,
            mouseButton: .middleRight,
            keyboardEnabled: true,
            mouseEnabled: true,
            independentTriggers: true,
            keyboardMouseButton: .right
        )
        XCTAssertTrue(shortcut.keyboardRequiresMouseButton)
        XCTAssertEqual(shortcut.keyboardActivationMouseButton, .right)
        XCTAssertEqual(shortcut.mouseButton, .middleRight)
    }

    func testKeyboardClickDoesNotDependOnMouseTriggerBeingEnabled() {
        let shortcut = UserShortcut(
            type: .move,
            mouseButton: .middle,
            keyboardEnabled: true,
            mouseEnabled: false,
            independentTriggers: true,
            keyboardMouseButton: .left
        )
        XCTAssertFalse(shortcut.mouseCanTriggerIndependently)
        XCTAssertTrue(shortcut.keyboardRequiresMouseButton)
        XCTAssertEqual(shortcut.keyboardActivationMouseButton, .left)
    }

    func testCombinedModeKeepsUsingTheSharedMouseButton() {
        let shortcut = UserShortcut(
            type: .resize,
            mouseButton: .middleRight,
            keyboardEnabled: true,
            mouseEnabled: true,
            independentTriggers: false,
            keyboardMouseButton: .left
        )
        XCTAssertEqual(shortcut.keyboardActivationMouseButton, .middleRight)
    }
}
