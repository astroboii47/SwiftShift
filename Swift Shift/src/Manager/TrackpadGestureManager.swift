import AppKit
import CoreGraphics
import Darwin
import CGEventSupervisor

private typealias MTDeviceRef = UnsafeRawPointer
private typealias MTFrameCallback = @convention(c) (
  MTDeviceRef?, UnsafeRawPointer?, Int32, Double, Int32
) -> Void
private typealias MTDeviceCreateListFunction = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTRegisterCallbackFunction = @convention(c) (MTDeviceRef, MTFrameCallback) -> Void
private typealias MTUnregisterCallbackFunction = @convention(c) (MTDeviceRef, MTFrameCallback) -> Void
private typealias MTDeviceStartFunction = @convention(c) (MTDeviceRef, Int32) -> Int32
private typealias MTDeviceStopFunction = @convention(c) (MTDeviceRef) -> Int32

private func swiftShiftTrackpadFrameCallback(
  _ device: MTDeviceRef?,
  _ touches: UnsafeRawPointer?,
  _ touchCount: Int32,
  _ timestamp: Double,
  _ frame: Int32
) {
  TrackpadGestureManager.shared.receiveFrame(
    device: device,
    touches: touches,
    touchCount: Int(touchCount),
    timestamp: timestamp
  )
}

enum TrackpadGestureInput {
  struct Sample: Equatable {
    let position: CGPoint
    let isForcePressed: Bool
  }

  static let touchStride = 96
  static let forceSizeThreshold: Float = 1.05

  /// The first contact's state and normalized position have remained stable on
  /// macOS 26+ even where the private per-contact stride changed. The framework's
  /// own touchCount is used instead of indexing later contacts.
  static func activeThreeFingerSample(
    touches: UnsafeRawPointer?,
    touchCount: Int
  ) -> Sample? {
    guard touchCount == 3, let touches else { return nil }
    var xTotal: Float = 0
    var yTotal: Float = 0
    var isForcePressed = false
    for index in 0..<touchCount {
      let base = index * touchStride
      let state = touches.load(fromByteOffset: base + 20, as: Int32.self)
      guard state == 3 || state == 4 || state == 5 else { return nil }
      let x = touches.load(fromByteOffset: base + 32, as: Float.self)
      let y = touches.load(fromByteOffset: base + 36, as: Float.self)
      let size = touches.load(fromByteOffset: base + 48, as: Float.self)
      guard x.isFinite, y.isFinite, (Float(0)...Float(1)).contains(x), (Float(0)...Float(1)).contains(y) else {
        return nil
      }
      xTotal += x
      yTotal += y
      isForcePressed = isForcePressed || state == 5 || (size.isFinite && size >= forceSizeThreshold)
    }
    return Sample(
      position: CGPoint(x: CGFloat(xTotal / 3), y: CGFloat(yTotal / 3)),
      isForcePressed: isForcePressed
    )
  }
}

/// Optional three-finger move and Force Touch resize support.
///
/// AppKit does not expose global raw contact frames, so this feature dynamically
/// loads MultitouchSupport at runtime. Nothing is loaded and no touch callback is
/// registered unless the user explicitly enables the preference. Failure is safe:
/// mouse and keyboard controls continue to operate normally.
final class TrackpadGestureManager {
  static let shared = TrackpadGestureManager()

  private enum GestureAction { case move, resize }

  private let frameworkPath = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
  private let eventSubscriberKey = "trackpadGestures"
  private let movementScale = CGSize(width: 1500, height: 1000)
  private let activationDistance: CGFloat = 0.004
  private let smoothingFactor: CGFloat = 0.38
  private let movementDeadZone: CGFloat = 0.00025
  private let cursorWarpInterval: TimeInterval = 1.0 / 60.0

  private var frameworkHandle: UnsafeMutableRawPointer?
  private var deviceList: CFArray?
  private var devices: [MTDeviceRef] = []
  private var registerCallback: MTRegisterCallbackFunction?
  private var unregisterCallback: MTUnregisterCallbackFunction?
  private var stopDevice: MTDeviceStopFunction?
  private var pressureMonitors: [Any] = []

  // Access to this flag occurs from the private framework's callback thread.
  private let callbackLock = NSLock()
  private var callbackSawThreeFingers = false

  // Main-thread gesture state.
  private var candidateTouchPosition: CGPoint?
  private var lastTouchPosition: CGPoint?
  private var smoothedTouchPosition: CGPoint?
  private var virtualPointerLocation: CGPoint?
  private var lastCursorWarpTime: TimeInterval = 0
  private var activeAction: GestureAction?
  private var wakeObserver: Any?

  private init() {
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self, self.shouldRun else { return }
      self.stop()
      self.start()
    }
  }

  deinit { cleanup() }

  var isGestureActive: Bool { activeAction != nil }

  func updateEnabledState() {
    if shouldRun { start() } else { stop() }
  }

  func cleanup() {
    stop()
    if let observer = wakeObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      wakeObserver = nil
    }
  }

  fileprivate func receiveFrame(
    device: MTDeviceRef?,
    touches: UnsafeRawPointer?,
    touchCount: Int,
    timestamp: Double
  ) {
    let sample = TrackpadGestureInput.activeThreeFingerSample(touches: touches, touchCount: touchCount)
    callbackLock.lock()
    let wasThreeFingers = callbackSawThreeFingers
    callbackSawThreeFingers = sample != nil
    callbackLock.unlock()

    if let sample {
      DispatchQueue.main.async { [weak self] in self?.handleThreeFingerSample(sample, timestamp: timestamp) }
    } else if wasThreeFingers {
      DispatchQueue.main.async { [weak self] in self?.finishGesture() }
    }
  }

  private var shouldRun: Bool {
    PreferencesManager.isSwiftShiftEnabled &&
      PreferencesManager.loadBool(for: .trackpadGesturesEnabled)
  }

  private func start() {
    guard devices.isEmpty, loadFramework() else {
      if !devices.isEmpty { installEventSubscription() }
      return
    }
    guard let createList: MTDeviceCreateListFunction = symbol("MTDeviceCreateList"),
          let register: MTRegisterCallbackFunction = symbol("MTRegisterContactFrameCallback"),
          let unregister: MTUnregisterCallbackFunction = symbol("MTUnregisterContactFrameCallback"),
          let startDevice: MTDeviceStartFunction = symbol("MTDeviceStart"),
          let stopDevice: MTDeviceStopFunction = symbol("MTDeviceStop"),
          let list = createList()?.takeRetainedValue()
    else {
      unloadFramework()
      return
    }

    self.deviceList = list
    self.registerCallback = register
    self.unregisterCallback = unregister
    self.stopDevice = stopDevice

    for index in 0..<CFArrayGetCount(list) {
      guard let device = CFArrayGetValueAtIndex(list, index) else { continue }
      register(device, swiftShiftTrackpadFrameCallback)
      _ = startDevice(device, 0)
      devices.append(device)
    }
    installEventSubscription()
    installPressureMonitors()
  }

  private func stop() {
    finishGesture()
    CGEventSupervisor.shared.cancel(subscriber: eventSubscriberKey)
    pressureMonitors.forEach(NSEvent.removeMonitor)
    pressureMonitors = []
    if let unregisterCallback, let stopDevice {
      for device in devices {
        unregisterCallback(device, swiftShiftTrackpadFrameCallback)
        _ = stopDevice(device)
      }
    }
    devices = []
    deviceList = nil
    registerCallback = nil
    unregisterCallback = nil
    stopDevice = nil
    callbackLock.lock()
    callbackSawThreeFingers = false
    callbackLock.unlock()
  }

  private func installEventSubscription() {
    let rawTypes = [
      CGEventType.leftMouseDown,
      CGEventType.leftMouseUp,
      CGEventType(rawValue: UInt32(NSEvent.EventType.gesture.rawValue)),
      CGEventType(rawValue: UInt32(NSEvent.EventType.pressure.rawValue))
    ].compactMap { $0 }
    CGEventSupervisor.shared.cancel(subscriber: eventSubscriberKey)
    CGEventSupervisor.shared.subscribe(
      as: eventSubscriberKey,
      to: CGEventSupervisor.EventDescriptor<CGEventType>(rawValue: rawTypes)
    ) { [weak self] event in
      self?.handleSystemEvent(event)
    }
  }

  private func installPressureMonitors() {
    pressureMonitors.forEach(NSEvent.removeMonitor)
    pressureMonitors = []
    let handler: (NSEvent) -> Void = { [weak self] event in
      guard event.stage >= 2 else { return }
      self?.switchToResize()
    }
    if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .pressure, handler: handler) {
      pressureMonitors.append(monitor)
    }
    if let monitor = NSEvent.addLocalMonitorForEvents(matching: .pressure, handler: { event in
      handler(event)
      return event
    }) {
      pressureMonitors.append(monitor)
    }
  }

  private func handleSystemEvent(_ event: CGEvent) {
    guard isGestureActive else { return }
    let rawType = event.type.rawValue
    if rawType == UInt32(NSEvent.EventType.pressure.rawValue),
       let pressureEvent = NSEvent(cgEvent: event), pressureEvent.stage >= 2 {
      switchToResize()
      event.cancel()
      return
    }
    if rawType == UInt32(NSEvent.EventType.gesture.rawValue) ||
       event.type == .leftMouseDown || event.type == .leftMouseUp {
      // Keep the three-finger gesture from also clicking the underlying app or
      // activating Mission Control once Swift Shift owns the gesture.
      event.cancel()
    }
  }

  private func handleThreeFingerSample(_ sample: TrackpadGestureInput.Sample, timestamp: Double) {
    guard shouldRun else { finishGesture(); return }
    let touchPosition = filteredPosition(sample.position)
    if activeAction == nil {
      if candidateTouchPosition == nil {
        candidateTouchPosition = touchPosition
        lastTouchPosition = touchPosition
        virtualPointerLocation = CGEvent(source: nil)?.location
        return
      }
      guard let candidate = candidateTouchPosition,
            (sample.isForcePressed || hypot(touchPosition.x - candidate.x, touchPosition.y - candidate.y) >= activationDistance),
            let pointer = virtualPointerLocation,
            MouseTracker.shared.startTrackingForExternalMouseUpdates(for: .move, initialMouseLocation: pointer)
      else { return }
      activeAction = .move
    }

    if sample.isForcePressed { switchToResize() }

    guard let previous = lastTouchPosition, var pointer = virtualPointerLocation else { return }
    var deltaX = touchPosition.x - previous.x
    var deltaY = touchPosition.y - previous.y
    if abs(deltaX) < movementDeadZone { deltaX = 0 }
    if abs(deltaY) < movementDeadZone { deltaY = 0 }
    pointer.x += deltaX * movementScale.width
    pointer.y -= deltaY * movementScale.height
    lastTouchPosition = touchPosition
    virtualPointerLocation = pointer
    let now = ProcessInfo.processInfo.systemUptime
    if now - lastCursorWarpTime >= cursorWarpInterval {
      CGWarpMouseCursorPosition(pointer)
      lastCursorWarpTime = now
    }
    MouseTracker.shared.queueExternalMouseUpdate(withMouseLocation: pointer, timestamp: timestamp)
  }

  private func filteredPosition(_ raw: CGPoint) -> CGPoint {
    guard let previous = smoothedTouchPosition else {
      smoothedTouchPosition = raw
      return raw
    }
    let filtered = CGPoint(
      x: previous.x + (raw.x - previous.x) * smoothingFactor,
      y: previous.y + (raw.y - previous.y) * smoothingFactor
    )
    smoothedTouchPosition = filtered
    return filtered
  }

  private func switchToResize() {
    guard activeAction == .move, let pointer = virtualPointerLocation else { return }
    MouseTracker.shared.stopTracking(for: .move)
    if MouseTracker.shared.startTrackingForExternalMouseUpdates(for: .resize, initialMouseLocation: pointer) {
      activeAction = .resize
    } else {
      activeAction = nil
    }
  }

  private func finishGesture() {
    switch activeAction {
    case .move: MouseTracker.shared.stopTracking(for: .move)
    case .resize: MouseTracker.shared.stopTracking(for: .resize)
    case nil: break
    }
    activeAction = nil
    candidateTouchPosition = nil
    lastTouchPosition = nil
    smoothedTouchPosition = nil
    virtualPointerLocation = nil
    lastCursorWarpTime = 0
  }

  private func loadFramework() -> Bool {
    if frameworkHandle != nil { return true }
    frameworkHandle = dlopen(frameworkPath, RTLD_NOW | RTLD_LOCAL)
    return frameworkHandle != nil
  }

  private func unloadFramework() {
    if let frameworkHandle { dlclose(frameworkHandle) }
    frameworkHandle = nil
  }

  private func symbol<T>(_ name: String) -> T? {
    guard let frameworkHandle, let pointer = dlsym(frameworkHandle, name) else { return nil }
    return unsafeBitCast(pointer, to: T.self)
  }

}
