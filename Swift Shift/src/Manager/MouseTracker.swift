import Cocoa
import Accessibility
enum MouseAction: String { case move, resize, none }
enum Quadrant { case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight }
private enum MouseLocationCoordinateSpace { case appKit, coreGraphics }

enum EdgeTileZone: Equatable {
    case fill, left, right, topLeft, topRight, bottomLeft, bottomRight
}

enum EdgeTilingGeometry {
    static let edgeThreshold: CGFloat = 6
    static let maximumCornerSpan: CGFloat = 180

    static func zone(at point: NSPoint, in screenFrame: CGRect) -> EdgeTileZone? {
        guard screenFrame.width > 0, screenFrame.height > 0 else { return nil }
        let atLeft = point.x <= screenFrame.minX + edgeThreshold
        let atRight = point.x >= screenFrame.maxX - edgeThreshold
        let atTop = point.y >= screenFrame.maxY - edgeThreshold
        let atBottom = point.y <= screenFrame.minY + edgeThreshold
        let cornerSpan = min(maximumCornerSpan, min(screenFrame.width, screenFrame.height) * 0.25)
        let nearLeft = point.x <= screenFrame.minX + cornerSpan
        let nearRight = point.x >= screenFrame.maxX - cornerSpan
        let nearTop = point.y >= screenFrame.maxY - cornerSpan
        let nearBottom = point.y <= screenFrame.minY + cornerSpan

        if atLeft {
            if nearTop { return .topLeft }
            if nearBottom { return .bottomLeft }
            return .left
        }
        if atRight {
            if nearTop { return .topRight }
            if nearBottom { return .bottomRight }
            return .right
        }
        if atTop {
            if nearLeft { return .topLeft }
            if nearRight { return .topRight }
            return .fill
        }
        if atBottom {
            if nearLeft { return .bottomLeft }
            if nearRight { return .bottomRight }
        }
        return nil
    }

    static func targetFrame(for zone: EdgeTileZone, in visibleFrame: CGRect) -> CGRect {
        let halfWidth = floor(visibleFrame.width / 2)
        let halfHeight = floor(visibleFrame.height / 2)
        switch zone {
        case .fill:
            return visibleFrame
        case .left:
            return CGRect(x: visibleFrame.minX, y: visibleFrame.minY, width: halfWidth, height: visibleFrame.height)
        case .right:
            return CGRect(x: visibleFrame.minX + halfWidth, y: visibleFrame.minY,
                          width: visibleFrame.width - halfWidth, height: visibleFrame.height)
        case .topLeft:
            return CGRect(x: visibleFrame.minX, y: visibleFrame.minY + halfHeight,
                          width: halfWidth, height: visibleFrame.height - halfHeight)
        case .topRight:
            return CGRect(x: visibleFrame.minX + halfWidth, y: visibleFrame.minY + halfHeight,
                          width: visibleFrame.width - halfWidth, height: visibleFrame.height - halfHeight)
        case .bottomLeft:
            return CGRect(x: visibleFrame.minX, y: visibleFrame.minY, width: halfWidth, height: halfHeight)
        case .bottomRight:
            return CGRect(x: visibleFrame.minX + halfWidth, y: visibleFrame.minY,
                          width: visibleFrame.width - halfWidth, height: halfHeight)
        }
    }

    static func accessibilityFrame(fromAppKit frame: CGRect, mainScreenHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: mainScreenHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    static func appKitPoint(fromCoreGraphics point: NSPoint, mainScreenHeight: CGFloat) -> NSPoint {
        NSPoint(x: point.x, y: mainScreenHeight - point.y)
    }
}

private final class EdgeTilePreviewView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rect = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSColor.controlAccentColor.withAlphaComponent(0.20).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.78).setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

private final class EdgeTilePreview {
    private lazy var panel: NSPanel = {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = EdgeTilePreviewView(frame: .zero)
        return panel
    }()

    func show(frame: CGRect) {
        let previewFrame = frame.insetBy(dx: 5, dy: 5)
        panel.setFrame(previewFrame, display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }
}

enum ScrollResizeGeometry {
    static let scalePerStep: CGFloat = 1.0625
    static let minimumSize = CGSize(width: 160, height: 100)

    /// Scales a window while keeping the point beneath the cursor stationary.
    /// This mirrors AltSnap's Zoom action and feels less like the window is
    /// drifting away than resizing around its centre.
    static func resized(frame: CGRect, anchor: NSPoint, scrollSteps: CGFloat) -> CGRect {
        guard frame.width > 0, frame.height > 0, scrollSteps.isFinite else { return frame }
        let scale = pow(scalePerStep, scrollSteps)
        let width = max(frame.width * scale, min(frame.width, minimumSize.width))
        let height = max(frame.height * scale, min(frame.height, minimumSize.height))
        let anchorX = max(0, min(1, (anchor.x - frame.minX) / frame.width))
        let anchorY = max(0, min(1, (anchor.y - frame.minY) / frame.height))
        return CGRect(
            x: anchor.x - anchorX * width,
            y: anchor.y - anchorY * height,
            width: width,
            height: height
        )
    }
}

class MouseTracker {
    static let shared = MouseTracker()
    private var mouseEventMonitor: Any?, initialMouseLocation, initialWindowLocation: NSPoint?
    private var trackedWindow: AXUIElement?, trackedWindowIsFocused = false, shouldFocusWindow = false
    private var currentAction: MouseAction = .none, trackingTimer: Timer?
    private let trackingTimeout: TimeInterval = 10
    private var shouldUseQuadrants = false, quadrant: Quadrant?, windowSize: CGSize?, isTracking = false
    private var spaceChangeObserver: Any?, pendingMouseLocation: NSPoint?
    private var snapRects: [CGRect] = []
    private let snapDistance: CGFloat = 10
    private var mouseLocationCoordinateSpace: MouseLocationCoordinateSpace = .appKit
    private let trackingQueue = DispatchQueue(label: "com.swiftshift.mousetracker")
    private var queuedExternalMouseUpdate: (location: NSPoint, timestamp: TimeInterval)?
    private var queuedExternalMouseUpdateScheduled = false
    private var enhancedUIApp: AXUIElement?
    private var enhancedUIPrev: Bool?
    private var scrollResizeTimer: Timer?
    private var scrollResizeDelta: CGFloat = 0
    private var scrollResizeAnchor: NSPoint?
    private(set) var isScrollResizing = false
    private let edgeTilePreview = EdgeTilePreview()
    private var edgeTilingEnabled = false
    private var edgeTileTarget: CGRect?
    private var edgeTileZone: EdgeTileZone?
    private var edgeTilePreviewFrame: CGRect?
    private init() { registerForSpaceChangeNotifications() }
    deinit { unregisterForSpaceChangeNotifications() }
    private func registerForSpaceChangeNotifications() {
        spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.handleSpaceChange() }
    }
    private func unregisterForSpaceChangeNotifications() { if let obs = spaceChangeObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs) } }
    private func handleSpaceChange() {
        guard currentAction != .none, trackedWindow != nil else { return }
        if isScrollResizing { stopTracking(for: .resize) }
        else if isTracking { forceResetTracking() }
    }
    func startTracking(for action: MouseAction, button: MouseButton) {
        if currentAction != .none { stopTracking(for: currentAction) }
        prepareTracking(for: action, mouseLocation: NSEvent.mouseLocation, coordinateSpace: .appKit)
        if trackedWindow != nil { registerMouseEventMonitor(button: button); startTrackingTimer(); isTracking = true }
    }
    @discardableResult
    func startTrackingForExternalMouseUpdates(
        for action: MouseAction,
        initialMouseLocation: NSPoint,
        useQuadrants: Bool? = nil
    ) -> Bool {
        if currentAction != .none { stopTracking(for: currentAction) }
        prepareTracking(
            for: action,
            mouseLocation: initialMouseLocation,
            coordinateSpace: .coreGraphics,
            useQuadrants: useQuadrants
        )
        guard trackedWindow != nil else {
            return false
        }
        isTracking = true
        startTrackingTimer()
        return true
    }
    func stopTracking(for action: MouseAction) {
        guard currentAction == action else { return }
        // Apply the final pending move/resize while Enhanced UI is still disabled (fast path),
        // then restore the attribute, then run the remaining cleanup.
        flushQueuedExternalMouseUpdate(); flushPendingMouseUpdate()
        if action == .move, let target = edgeTileTarget {
            AXWindowWriter.shared.requestResize(origin: target.origin, size: target.size)
        }
        AXWindowWriter.shared.endGesture()
        edgeTilePreview.hide()
        restoreEnhancedUIForTrackedApp()
        invalidateTrackingTimer(); scrollResizeTimer?.invalidate(); scrollResizeTimer = nil
        removeMouseEventMonitor(); resetTrackingVariables(); clearQueuedExternalMouseUpdate(); isTracking = false
    }

    @discardableResult
    func resizeWithScroll(at mouseLocation: NSPoint, delta: CGFloat) -> Bool {
        guard delta.isFinite, delta != 0 else { return false }
        if !isScrollResizing {
            guard currentAction == .none else { return false }
            prepareTracking(for: .resize, mouseLocation: mouseLocation, coordinateSpace: .coreGraphics)
            guard trackedWindow != nil, initialWindowLocation != nil, windowSize != nil else {
                stopTracking(for: .resize)
                return false
            }
            isScrollResizing = true
            isTracking = true
        }
        guard let origin = initialWindowLocation, let size = windowSize else { return false }
        if scrollResizeAnchor == nil { scrollResizeAnchor = mouseLocation }
        guard let anchor = scrollResizeAnchor else { return false }
        scrollResizeDelta = max(-36, min(36, scrollResizeDelta + max(-3, min(3, delta))))
        let rect = ScrollResizeGeometry.resized(
            frame: CGRect(origin: origin, size: size),
            anchor: anchor,
            scrollSteps: scrollResizeDelta
        )
        if shouldFocusWindow && !trackedWindowIsFocused, let window = trackedWindow {
            WindowManager.focus(window: window)
            trackedWindowIsFocused = true
        }
        AXWindowWriter.shared.requestResize(origin: rect.origin, size: rect.size)
        scrollResizeTimer?.invalidate()
        let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
            self?.stopTracking(for: .resize)
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollResizeTimer = timer
        return true
    }
    private static let enhancedUIAttribute = "AXEnhancedUserInterface" as CFString
    /// Disables `AXEnhancedUserInterface` on the tracked window's app for the duration of a
    /// move/resize gesture, remembering the previous value so it can be restored on mouse-up.
    /// Chromium/Electron apps enable this attribute while an AX client is active, which makes
    /// AX `kAXPosition`/`kAXSize` updates slow and non-live (laggy drag/resize) even though native
    /// title-bar drag / corner-resize of the same window stays smooth. Apps that don't set the
    /// attribute (most native AppKit apps) are unaffected. Public AX API, no SIP.
    private func disableEnhancedUIForTrackedApp() {
        guard let window = trackedWindow else { return }
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success, pid > 0 else { return }
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        let readOK = AXUIElementCopyAttributeValue(app, MouseTracker.enhancedUIAttribute, &value) == .success
        var wasOn = false
        if readOK, let v = value, CFGetTypeID(v) == CFBooleanGetTypeID() { wasOn = CFBooleanGetValue((v as! CFBoolean)) }
        enhancedUIApp = app
        enhancedUIPrev = readOK ? wasOn : nil
        if wasOn { AXUIElementSetAttributeValue(app, MouseTracker.enhancedUIAttribute, kCFBooleanFalse) }
    }
    /// Restores the tracked app's `AXEnhancedUserInterface` to the value captured when the gesture
    /// began (only when it was originally enabled) and clears the saved reference.
    private func restoreEnhancedUIForTrackedApp() {
        if let app = enhancedUIApp, enhancedUIPrev == true {
            AXUIElementSetAttributeValue(app, MouseTracker.enhancedUIAttribute, kCFBooleanTrue)
        }
        enhancedUIApp = nil
        enhancedUIPrev = nil
    }
    func isActivelyTracking(for action: MouseAction) -> Bool {
        currentAction == action && trackedWindow != nil
    }
    func forceResetTracking() {
        guard currentAction != .none, let window = trackedWindow else { return }
        edgeTileTarget = nil
        edgeTileZone = nil
        edgeTilePreviewFrame = nil
        edgeTilePreview.hide()
        // Wait out any in-flight background write first, so the geometry read
        // below reflects everything actually applied to the window.
        AXWindowWriter.shared.synchronize()
        initialMouseLocation = currentMouseLocation()
        // A busy app can time out the re-read; keep the previous baseline then —
        // a slightly stale anchor beats a dead gesture (nil aborts every update).
        if let position = WindowManager.getPosition(window: window) { initialWindowLocation = position }
        if let size = WindowManager.getSize(window: window) { windowSize = size }
        pendingMouseLocation = nil
        AXWindowWriter.shared.reset(origin: initialWindowLocation, size: windowSize)
        if currentAction == .resize, shouldUseQuadrants, let m = initialMouseLocation, let w = initialWindowLocation, let s = windowSize {
            quadrant = determineQuadrant(mouseLocation: windowBoundsMouseLocation(m), windowSize: s, windowLocation: w)
        }
    }
    private func prepareTracking(
        for action: MouseAction,
        mouseLocation: NSPoint,
        coordinateSpace: MouseLocationCoordinateSpace,
        useQuadrants: Bool? = nil
    ) {
        mouseLocationCoordinateSpace = coordinateSpace
        let currentWindow = coordinateSpace == .coreGraphics ? WindowManager.getCurrentWindow(at: mouseLocation) : WindowManager.getCurrentWindow()
        guard let currentWindow = currentWindow, !shouldIgnore(window: currentWindow) else { trackedWindow = nil; return }
        shouldFocusWindow = PreferencesManager.loadBool(for: .focusOnApp, defaultValue: true)
        shouldUseQuadrants = useQuadrants ?? PreferencesManager.loadBool(for: .useQuadrants)
        trackedWindowIsFocused = false; currentAction = action; initialMouseLocation = mouseLocation
        trackedWindow = currentWindow; initialWindowLocation = WindowManager.getPosition(window: currentWindow)
        windowSize = WindowManager.getSize(window: currentWindow); pendingMouseLocation = nil
        edgeTilingEnabled = action == .move && PreferencesManager.loadBool(for: .tileAtScreenEdges, defaultValue: true)
        edgeTileTarget = nil
        edgeTileZone = nil
        edgeTilePreviewFrame = nil
        snapRects = PreferencesManager.loadBool(for: .snapToWindows, defaultValue: true)
            ? WindowManager.getVisibleWindowRects(excluding: currentWindow)
            : []
        AXWindowWriter.shared.beginGesture(window: currentWindow, origin: initialWindowLocation, size: windowSize)
        if action == .resize && shouldUseQuadrants, let m = initialMouseLocation, let w = initialWindowLocation, let s = windowSize {
            quadrant = determineQuadrant(mouseLocation: windowBoundsMouseLocation(m), windowSize: s, windowLocation: w)
        }
        disableEnhancedUIForTrackedApp()
    }
    private func shouldIgnore(window: AXUIElement) -> Bool {
        return WindowManager.shouldIgnoreWindow(window)
    }
    private func verticalDelta(from initial: NSPoint, to current: NSPoint) -> CGFloat {
        switch mouseLocationCoordinateSpace {
        case .appKit:
            return current.y - initial.y
        case .coreGraphics:
            return initial.y - current.y
        }
    }
    private func windowBoundsMouseLocation(_ mouseLocation: NSPoint) -> NSPoint {
        switch mouseLocationCoordinateSpace {
        case .appKit:
            return mouseLocation
        case .coreGraphics:
            return WindowManager.convertYCoordinateBecauseTheAreTwoFuckingCoordinateSystems(point: mouseLocation)
        }
    }
    private func determineQuadrant(mouseLocation: NSPoint, windowSize: CGSize, windowLocation: NSPoint) -> Quadrant {
        let b = WindowManager.getWindowBounds(windowLocation: windowLocation, windowSize: windowSize)
        let cSize = 0.25, sSize = (1 - cSize) / 2
        let tx = (b.topRight.x - b.topLeft.x) * sSize, ty = (b.topLeft.y - b.bottomLeft.y) * sSize
        let lx = b.topLeft.x + tx, rx = b.topRight.x - tx, tyP = b.topLeft.y - ty, by = b.bottomLeft.y + ty
        switch (mouseLocation.x, mouseLocation.y) {
            case (..<lx, tyP...): return .topLeft
            case (lx..<rx, tyP...): return .top
            case (rx..., tyP...): return .topRight
            case (..<lx, by..<tyP): return .left
            case (lx..<rx, by..<tyP): return .center
            case (rx..., by..<tyP): return .right
            case (..<lx, ..<by): return .bottomLeft
            case (lx..<rx, ..<by): return .bottom
            default: return .bottomRight
        }
    }
    private func registerMouseEventMonitor(button: MouseButton) {
        removeMouseEventMonitor()
        let dragMasks = button.buttons.compactMap(\.dragEventMask)
        let mask: NSEvent.EventTypeMask = dragMasks.isEmpty ? .mouseMoved : NSEvent.EventTypeMask(dragMasks)
        mouseEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [mask]) { [weak self] e in self?.handleMouseMoved(e) }
    }
    private func startTrackingTimer() {
        trackingTimer?.invalidate()
        trackingTimer = Timer.scheduledTimer(withTimeInterval: trackingTimeout, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.stopTracking(for: self.currentAction)
        }
    }
    private func handleMouseMoved(_ event: NSEvent) {
        updateTrackingFromCurrentMouseLocation(timestamp: event.timestamp)
    }
    func updateTrackingFromCurrentMouseLocation(timestamp: TimeInterval) {
        updateTracking(withMouseLocation: currentMouseLocation(), timestamp: timestamp)
    }
    func queueExternalMouseUpdate(withMouseLocation mouseLocation: NSPoint, timestamp: TimeInterval) {
        trackingQueue.async { [weak self] in
            guard let self = self else { return }
            self.queuedExternalMouseUpdate = (mouseLocation, timestamp)
            guard !self.queuedExternalMouseUpdateScheduled else { return }
            self.queuedExternalMouseUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in self?.drainQueuedExternalMouseUpdate() }
        }
    }
    func updateTracking(withMouseLocation mouseLocation: NSPoint, timestamp: TimeInterval, allowsKeyInterruption: Bool = true) {
        guard isTracking, let _ = initialMouseLocation, let _ = initialWindowLocation, let _ = trackedWindow else {
            return
        }
        if allowsKeyInterruption && checkForKeyPresses() {
            pauseTracking()
            return
        }
        if shouldFocusWindow && !trackedWindowIsFocused, let w = trackedWindow { WindowManager.focus(window: w); trackedWindowIsFocused = true }
        pendingMouseLocation = mouseLocation
        // No throttling here: the math below is trivial and AXWindowWriter
        // self-paces (latest-wins), so every event improves temporal resolution.
        flushPendingMouseUpdate()
    }
    private func drainQueuedExternalMouseUpdate() {
        guard let update = takeQueuedExternalMouseUpdate() else { return }
        updateTracking(withMouseLocation: update.location, timestamp: update.timestamp, allowsKeyInterruption: false)
        trackingQueue.async { [weak self] in
            guard let self = self else { return }
            if self.queuedExternalMouseUpdate != nil {
                DispatchQueue.main.async { [weak self] in self?.drainQueuedExternalMouseUpdate() }
            } else {
                self.queuedExternalMouseUpdateScheduled = false
            }
        }
    }
    private func flushQueuedExternalMouseUpdate() {
        guard let update = takeQueuedExternalMouseUpdate() else { return }
        updateTracking(withMouseLocation: update.location, timestamp: update.timestamp, allowsKeyInterruption: false)
    }
    private func takeQueuedExternalMouseUpdate() -> (location: NSPoint, timestamp: TimeInterval)? {
        trackingQueue.sync {
            let update = queuedExternalMouseUpdate
            queuedExternalMouseUpdate = nil
            if update == nil { queuedExternalMouseUpdateScheduled = false }
            return update
        }
    }
    private func clearQueuedExternalMouseUpdate() {
        trackingQueue.sync {
            queuedExternalMouseUpdate = nil
            queuedExternalMouseUpdateScheduled = false
        }
    }
    private func flushPendingMouseUpdate() {
        guard let loc = pendingMouseLocation else { return }; pendingMouseLocation = nil
        if currentAction == .move { moveWindowBasedOnMouseLocation(loc) } else if currentAction == .resize { resizeWindowBasedOnMouseLocation(loc) }
    }
    private func moveWindowBasedOnMouseLocation(_ loc: NSPoint) {
        guard let im = initialMouseLocation, let iw = initialWindowLocation, trackedWindow != nil else { return }
        updateEdgeTilingPreview(at: loc)
        let dx = loc.x - im.x, dy = loc.y - im.y
        let newY = mouseLocationCoordinateSpace == .coreGraphics ? iw.y + dy : iw.y - dy
        var newO = NSPoint(x: iw.x + dx, y: newY)
        if let size = windowSize { newO = snappedOrigin(forMoving: CGRect(origin: newO, size: size)) }
        AXWindowWriter.shared.requestMove(to: newO)
    }

    private func updateEdgeTilingPreview(at dragLocation: NSPoint) {
        guard edgeTilingEnabled else {
            edgeTileTarget = nil
            edgeTileZone = nil
            edgeTilePreviewFrame = nil
            edgeTilePreview.hide()
            return
        }
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let pointer: NSPoint
        switch mouseLocationCoordinateSpace {
        case .appKit:
            pointer = dragLocation
        case .coreGraphics:
            pointer = EdgeTilingGeometry.appKitPoint(
                fromCoreGraphics: dragLocation,
                mainScreenHeight: mainHeight
            )
        }
        guard let screen = screen(containing: pointer),
              let zone = EdgeTilingGeometry.zone(at: pointer, in: screen.frame) else {
            edgeTileTarget = nil
            edgeTileZone = nil
            edgeTilePreviewFrame = nil
            edgeTilePreview.hide()
            return
        }
        let appKitTarget = EdgeTilingGeometry.targetFrame(for: zone, in: screen.visibleFrame)
        edgeTileTarget = EdgeTilingGeometry.accessibilityFrame(fromAppKit: appKitTarget, mainScreenHeight: mainHeight)
        if edgeTileZone != zone || edgeTilePreviewFrame != appKitTarget {
            edgeTileZone = zone
            edgeTilePreviewFrame = appKitTarget
            edgeTilePreview.show(frame: appKitTarget)
        }
    }

    private func screen(containing point: NSPoint) -> NSScreen? {
        if let exact = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) { return exact }
        return NSScreen.screens.min { lhs, rhs in
            distanceSquared(from: point, to: lhs.frame) < distanceSquared(from: point, to: rhs.frame)
        }
    }

    private func distanceSquared(from point: NSPoint, to rect: CGRect) -> CGFloat {
        let dx = max(max(rect.minX - point.x, 0), point.x - rect.maxX)
        let dy = max(max(rect.minY - point.y, 0), point.y - rect.maxY)
        return dx * dx + dy * dy
    }
    private func resizeWindowBasedOnMouseLocation(_ loc: NSPoint) {
        guard let s = windowSize, let im = initialMouseLocation, let iw = initialWindowLocation, trackedWindow != nil else { return }
        var nw = s.width, nh = s.height, no = iw
        if shouldUseQuadrants, let q = quadrant {
            let dx = loc.x - im.x, dy = verticalDelta(from: im, to: loc)
            switch q {
                case .topLeft: nw -= dx; nh += dy; no.x += dx; no.y -= dy
                case .top: nh += dy; no.y -= dy
                case .topRight: nw += dx; nh += dy; no.y -= dy
                case .left: nw -= dx; no.x += dx
                case .center: nw += 2*dx; no.x -= dx; nh += 2*dy; no.y -= dy
                case .right: nw += dx
                case .bottomLeft: nw -= dx; nh -= dy; no.x += dx
                case .bottom: nh -= dy
                case .bottomRight: nw += dx; nh -= dy
            }
        } else {
            nw = s.width + (loc.x - im.x); nh = s.height - verticalDelta(from: im, to: loc)
        }
        nw = max(nw, 1); nh = max(nh, 1)
        let snapped = snappedResize(origin: no, size: CGSize(width: nw, height: nh))
        no = snapped.origin; nw = snapped.size.width; nh = snapped.size.height
        AXWindowWriter.shared.requestResize(origin: no, size: CGSize(width: nw, height: nh))
    }
    private func snappedOrigin(forMoving rect: CGRect) -> NSPoint {
        let dx = closestSnapDelta(
            from: [rect.minX, rect.maxX],
            candidates: snapRects.filter { rangesOverlap(rect.minY...rect.maxY, $0.minY...$0.maxY) }.flatMap { [$0.minX, $0.maxX] }
        ) ?? 0
        let dy = closestSnapDelta(
            from: [rect.minY, rect.maxY],
            candidates: snapRects.filter { rangesOverlap(rect.minX...rect.maxX, $0.minX...$0.maxX) }.flatMap { [$0.minY, $0.maxY] }
        ) ?? 0
        return NSPoint(x: rect.origin.x + dx, y: rect.origin.y + dy)
    }
    private func snappedResize(origin: NSPoint, size: CGSize) -> (origin: NSPoint, size: CGSize) {
        var left = origin.x, right = origin.x + size.width, top = origin.y, bottom = origin.y + size.height
        let edges = activeResizeEdges()
        let horizontalCandidates = snapRects.filter { rangesOverlap(top...bottom, $0.minY...$0.maxY) }.flatMap { [$0.minX, $0.maxX] }
        let verticalCandidates = snapRects.filter { rangesOverlap(left...right, $0.minX...$0.maxX) }.flatMap { [$0.minY, $0.maxY] }
        if edges.left, let dx = closestSnapDelta(from: [left], candidates: horizontalCandidates) { left += dx }
        if edges.right, let dx = closestSnapDelta(from: [right], candidates: horizontalCandidates) { right += dx }
        if edges.top, let dy = closestSnapDelta(from: [top], candidates: verticalCandidates) { top += dy }
        if edges.bottom, let dy = closestSnapDelta(from: [bottom], candidates: verticalCandidates) { bottom += dy }
        let snappedOrigin = NSPoint(x: min(left, right - 1), y: min(top, bottom - 1))
        let snappedSize = CGSize(width: max(right - left, 1), height: max(bottom - top, 1))
        return (snappedOrigin, snappedSize)
    }
    private func activeResizeEdges() -> (left: Bool, right: Bool, top: Bool, bottom: Bool) {
        guard shouldUseQuadrants, let q = quadrant else { return (false, true, false, true) }
        switch q {
            case .topLeft: return (true, false, true, false)
            case .top: return (false, false, true, false)
            case .topRight: return (false, true, true, false)
            case .left: return (true, false, false, false)
            case .center: return (true, true, true, true)
            case .right: return (false, true, false, false)
            case .bottomLeft: return (true, false, false, true)
            case .bottom: return (false, false, false, true)
            case .bottomRight: return (false, true, false, true)
        }
    }
    private func closestSnapDelta(from movingEdges: [CGFloat], candidates targetEdges: [CGFloat]) -> CGFloat? {
        var closest: CGFloat?
        for moving in movingEdges {
            for target in targetEdges {
                let delta = target - moving
                guard abs(delta) <= snapDistance else { continue }
                if closest == nil || abs(delta) < abs(closest!) { closest = delta }
            }
        }
        return closest
    }
    private func rangesOverlap(_ a: ClosedRange<CGFloat>, _ b: ClosedRange<CGFloat>) -> Bool {
        return a.lowerBound <= b.upperBound && b.lowerBound <= a.upperBound
    }
    private func invalidateTrackingTimer() { trackingTimer?.invalidate(); trackingTimer = nil }
    private func removeMouseEventMonitor() { if let m = mouseEventMonitor { NSEvent.removeMonitor(m); mouseEventMonitor = nil } }
    private func resetTrackingVariables() { pendingMouseLocation = nil; snapRects = []; trackedWindow = nil; initialMouseLocation = nil; initialWindowLocation = nil; currentAction = .none; quadrant = nil; windowSize = nil; mouseLocationCoordinateSpace = .appKit; isScrollResizing = false; scrollResizeDelta = 0; scrollResizeAnchor = nil; edgeTilingEnabled = false; edgeTileTarget = nil; edgeTileZone = nil; edgeTilePreviewFrame = nil }
    func pauseTracking() { isTracking = false }
    func resumeTracking() { if currentAction != .none && trackedWindow != nil { isTracking = true } }
    private func checkForKeyPresses() -> Bool {
        guard let ev = NSApp.currentEvent else { return false }
        if ev.type == .keyDown || ev.type == .keyUp { if (36...126).contains(ev.keyCode) { return true } }
        return false
    }
    private func currentMouseLocation() -> NSPoint {
        if mouseLocationCoordinateSpace == .coreGraphics, let event = CGEvent(source: nil) {
            return event.location
        }
        return NSEvent.mouseLocation
    }
}
