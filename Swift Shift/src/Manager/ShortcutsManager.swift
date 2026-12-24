import ShortcutRecorder
import CGEventSupervisor
import AppKit

fileprivate let swiftShiftReplayMarker: Int64 = 0x5357465453484946
fileprivate let swiftShiftClickDragThreshold: CGFloat = 4
fileprivate let scrollResizeKeyboardShortcutKey = "Scroll Resize_keyboardShortcut"
fileprivate let scrollResizeKeyboardEnabledKey = "Scroll Resize_keyboardEnabled"
fileprivate let scrollResizeMouseButtonKey = "Scroll Resize_mouseButton"
fileprivate let scrollResizeMouseEnabledKey = "Scroll Resize_mouseEnabled"
fileprivate let scrollResizeIndependentTriggersKey = "Scroll Resize_independentTriggers"
fileprivate let scrollResizeKeyboardMouseButtonKey = "Scroll Resize_keyboardMouseButton"
fileprivate func isSwiftShiftReplay(_ event: CGEvent) -> Bool {
  event.getIntegerValueField(.eventSourceUserData) == swiftShiftReplayMarker
}
fileprivate func postSwiftShiftReplay(_ event: CGEvent) {
  guard let copy = event.copy() else { return }
  copy.setIntegerValueField(.eventSourceUserData, value: swiftShiftReplayMarker)
  copy.post(tap: .cghidEventTap)
}

enum ShortcutType: String, CaseIterable {
  case move = "Move"
  case resize = "Resize"
}

enum MouseButton: String, CaseIterable {
  case none = "None"
  case left = "Left"
  case right = "Right"
  case both = "Both"
  case middle = "Middle"
  case middleRight = "MiddleRight"

  static func parse(rawValue: String?) -> MouseButton {
    guard let rawValue = rawValue else { return .none }
    if let value = MouseButton(rawValue: rawValue) {
      return value
    } else {
      return .none
    }
  }

  /// Physical buttons that must be held for this trigger. Chords list both.
  var buttons: Set<MouseButton> {
    switch self {
    case .none: return []
    case .left: return [.left]
    case .right: return [.right]
    case .middle: return [.middle]
    case .both: return [.left, .right]
    case .middleRight: return [.middle, .right]
    }
  }

  /// The trigger whose physical buttons are exactly `buttons`, if one exists.
  init?(buttons: Set<MouseButton>) {
    guard let match = MouseButton.allCases.first(where: { $0.buttons == buttons }) else { return nil }
    self = match
  }

  var isChord: Bool { buttons.count == 2 }

  /// Only triggers that cannot be confused with an ordinary click may run without a keyboard shortcut.
  var canTriggerWithoutKeyboard: Bool { self == .middle || isChord }

  // Physical-button helpers (nil for none/both/middleRight).
  var cgMouseButton: CGMouseButton? {
    switch self {
    case .left: return .left
    case .right: return .right
    case .middle: return .center
    case .none, .both, .middleRight: return nil
    }
  }

  var downEventType: CGEventType? {
    switch self {
    case .left: return .leftMouseDown
    case .right: return .rightMouseDown
    case .middle: return .otherMouseDown
    case .none, .both, .middleRight: return nil
    }
  }

  var upEventType: CGEventType? {
    switch self {
    case .left: return .leftMouseUp
    case .right: return .rightMouseUp
    case .middle: return .otherMouseUp
    case .none, .both, .middleRight: return nil
    }
  }

  var dragEventType: CGEventType? {
    switch self {
    case .left: return .leftMouseDragged
    case .right: return .rightMouseDragged
    case .middle: return .otherMouseDragged
    case .none, .both, .middleRight: return nil
    }
  }

  var dragEventMask: NSEvent.EventTypeMask? {
    switch self {
    case .left: return .leftMouseDragged
    case .right: return .rightMouseDragged
    case .middle: return .otherMouseDragged
    case .none, .both, .middleRight: return nil
    }
  }

  /// The physical button a mouse CGEvent belongs to. otherMouse* events also fire for side
  /// buttons (button numbers 3+), which map to nil so callers leave them untouched.
  static func physicalButton(of event: CGEvent) -> MouseButton? {
    switch event.type {
    case .leftMouseDown, .leftMouseUp, .leftMouseDragged: return .left
    case .rightMouseDown, .rightMouseUp, .rightMouseDragged: return .right
    case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
      return event.getIntegerValueField(.mouseEventButtonNumber) == 2 ? .middle : nil
    default: return nil
    }
  }

  /// True when the event comes from one of this trigger's physical buttons.
  func matches(_ event: CGEvent) -> Bool {
    guard let button = MouseButton.physicalButton(of: event) else { return false }
    return buttons.contains(button)
  }
}

extension NSEvent.ModifierFlags {
  static let swiftShiftShortcutMask: NSEvent.ModifierFlags = [.command, .option, .shift, .control, .function]

  var swiftShiftShortcutFlags: NSEvent.ModifierFlags {
    intersection(.swiftShiftShortcutMask)
  }
}

enum ScrollResizeInput {
  static func shouldResize(triggerActive: Bool, vertical: CGFloat, horizontal: CGFloat, hasBlockingShortcut: Bool) -> Bool {
    return triggerActive && !hasBlockingShortcut &&
      vertical.isFinite && horizontal.isFinite && vertical != 0 &&
      abs(vertical) >= abs(horizontal)
  }

  /// Converts trackpad pixel deltas and mouse-wheel line deltas into stable
  /// zoom steps. Device direction is used so physical scroll-up always grows,
  /// regardless of the macOS "Natural scrolling" preference.
  static func steps(vertical: CGFloat, precise: Bool, directionInvertedFromDevice: Bool, inverted: Bool = false) -> CGFloat {
    guard vertical.isFinite, vertical != 0 else { return 0 }
    let physicalDelta = directionInvertedFromDevice ? -vertical : vertical
    let deviceDelta = inverted ? -physicalDelta : physicalDelta
    if precise { return max(-1, min(1, deviceDelta / 10)) }
    return deviceDelta > 0 ? 1 : -1
  }

}

enum MouseChordInput {
  /// Keeps a Middle-first chord armed even when a mouse driver does not report
  /// the held Middle button in the later Right-button event's HID state.
  static func stagedChordButtons(
    current: Set<MouseButton>,
    button: MouseButton,
    isDown: Bool,
    enabled: Bool,
    requiredButtons: Set<MouseButton>
  ) -> Set<MouseButton> {
    guard enabled, requiredButtons == Set([.middle, .right]) else { return [] }
    var result = current
    if isDown {
      if button == .middle {
        result = [.middle]
      } else if button == .right, result.contains(.middle) {
        result.insert(.right)
      }
    } else if button == .middle {
      result.removeAll()
    } else {
      result.remove(button)
    }
    return result
  }

  static func shouldSwitchMoveToResize(
    activeAction: MouseAction?,
    pressedButton: MouseButton,
    activeButtons: Set<MouseButton>,
    currentButtons: Set<MouseButton>,
    enabled: Bool,
    resizeButtons: Set<MouseButton>
  ) -> Bool {
    enabled &&
      activeAction == .move &&
      pressedButton == .right &&
      activeButtons.contains(.middle) &&
      resizeButtons == Set([.middle, .right]) &&
      currentButtons == resizeButtons
  }
}

struct KeyboardShortcut: Codable, Equatable {
  var keyCode: UInt16?
  private var modifierFlagsRawValue: UInt
  var characters: String?
  var charactersIgnoringModifiers: String?

  var modifierFlags: NSEvent.ModifierFlags {
    get { NSEvent.ModifierFlags(rawValue: modifierFlagsRawValue).swiftShiftShortcutFlags }
    set { modifierFlagsRawValue = newValue.swiftShiftShortcutFlags.rawValue }
  }

  var isModifierOnly: Bool {
    keyCode == nil
  }

  var usesFunctionModifier: Bool {
    modifierFlags.contains(.function)
  }

  var shortcutRecorderShortcut: Shortcut? {
    guard !usesFunctionModifier else { return nil }
    let rawKeyCode = keyCode ?? UInt16.max
    guard let shortcutKeyCode = KeyCode(rawValue: rawKeyCode) else { return nil }

    return Shortcut(
      code: shortcutKeyCode,
      modifierFlags: modifierFlags,
      characters: characters,
      charactersIgnoringModifiers: keyCode == nil ? nil : charactersIgnoringModifiers
    )
  }

  var displayString: String {
    let flags = modifierFlags
    var parts: [String] = []

    if flags.contains(.function) { parts.append("fn") }
    if flags.contains(.control) { parts.append("⌃") }
    if flags.contains(.option) { parts.append("⌥") }
    if flags.contains(.shift) { parts.append("⇧") }
    if flags.contains(.command) { parts.append("⌘") }

    if let keyCode = keyCode {
      parts.append(Self.displayString(forKeyCode: keyCode, charactersIgnoringModifiers: charactersIgnoringModifiers))
    }

    return parts.isEmpty ? "Record Shortcut" : parts.joined()
  }

  init(keyCode: UInt16?, modifierFlags: NSEvent.ModifierFlags, characters: String? = nil, charactersIgnoringModifiers: String? = nil) {
    self.keyCode = keyCode
    self.modifierFlagsRawValue = modifierFlags.swiftShiftShortcutFlags.rawValue
    self.characters = characters
    self.charactersIgnoringModifiers = charactersIgnoringModifiers
  }

  init(shortcut: Shortcut) {
    let legacyKeyCode = shortcut.keyCode.rawValue
    let isModifierOnly = shortcut.charactersIgnoringModifiers == nil || legacyKeyCode == UInt16.max
    self.init(
      keyCode: isModifierOnly ? nil : legacyKeyCode,
      modifierFlags: shortcut.modifierFlags,
      characters: shortcut.characters,
      charactersIgnoringModifiers: shortcut.charactersIgnoringModifiers
    )
  }

  static func canUseWithoutModifiers(keyCode: UInt16) -> Bool {
    functionKeyCodes.contains(keyCode)
  }

  private static let functionKeyCodes = Set<UInt16>([
    122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
    103, 111, 105, 107, 113, 106, 64, 79, 80, 90
  ])

  private static func displayString(forKeyCode keyCode: UInt16, charactersIgnoringModifiers: String?) -> String {
    if let charactersIgnoringModifiers = charactersIgnoringModifiers, !charactersIgnoringModifiers.isEmpty {
      if charactersIgnoringModifiers == " " {
        return "Space"
      }
      return charactersIgnoringModifiers.uppercased()
    }

    switch keyCode {
    case 36: return "Return"
    case 48: return "Tab"
    case 49: return "Space"
    case 51: return "Delete"
    case 53: return "Esc"
    case 64: return "F17"
    case 79: return "F18"
    case 80: return "F19"
    case 90: return "F20"
    case 96: return "F5"
    case 97: return "F6"
    case 98: return "F7"
    case 99: return "F3"
    case 100: return "F8"
    case 101: return "F9"
    case 103: return "F11"
    case 105: return "F13"
    case 106: return "F16"
    case 107: return "F14"
    case 109: return "F10"
    case 111: return "F12"
    case 113: return "F15"
    case 118: return "F4"
    case 120: return "F2"
    case 122: return "F1"
    case 123: return "Left"
    case 124: return "Right"
    case 125: return "Down"
    case 126: return "Up"
    default: return "<\(keyCode)>"
    }
  }
}

struct UserShortcut {
  var type: ShortcutType
  var shortcut: Shortcut?
  var keyboardShortcut: KeyboardShortcut?
  var mouseButton: MouseButton
  var keyboardEnabled: Bool
  var mouseEnabled: Bool
  var independentTriggers: Bool
  var keyboardMouseButton: MouseButton

  init(type: ShortcutType, shortcut: Shortcut? = nil, keyboardShortcut: KeyboardShortcut? = nil, mouseButton: MouseButton, keyboardEnabled: Bool = true, mouseEnabled: Bool = false, independentTriggers: Bool = true, keyboardMouseButton: MouseButton = .none) {
    self.type = type
    self.shortcut = shortcut
    self.keyboardShortcut = keyboardShortcut ?? shortcut.map { KeyboardShortcut(shortcut: $0) }
    self.mouseButton = mouseButton
    self.keyboardEnabled = keyboardEnabled
    self.mouseEnabled = mouseEnabled
    self.independentTriggers = independentTriggers
    self.keyboardMouseButton = keyboardMouseButton
  }

  var mouseCanTriggerIndependently: Bool {
    mouseEnabled && (!keyboardEnabled || independentTriggers)
  }

  var keyboardRequiresMouseButton: Bool {
    keyboardActivationMouseButton != .none
  }

  var keyboardActivationMouseButton: MouseButton {
    independentTriggers ? keyboardMouseButton : (mouseEnabled ? mouseButton : .none)
  }
}

struct ScrollResizeConfiguration: Equatable {
  var keyboardShortcut: KeyboardShortcut?
  var mouseButton: MouseButton
  var keyboardEnabled: Bool
  var mouseEnabled: Bool
  var independentTriggers: Bool = true
  var keyboardMouseButton: MouseButton = .none

  var mouseCanTriggerIndependently: Bool {
    mouseEnabled && (!keyboardEnabled || independentTriggers)
  }

  var keyboardActivationMouseButton: MouseButton {
    independentTriggers ? keyboardMouseButton : (mouseEnabled ? mouseButton : .none)
  }

  var watchedMouseButtons: Set<MouseButton> {
    var result: Set<MouseButton> = []
    if mouseCanTriggerIndependently { result.formUnion(mouseButton.buttons) }
    if keyboardEnabled { result.formUnion(keyboardActivationMouseButton.buttons) }
    return result
  }

  func matchingScrollButtons(buttonsDown: Set<MouseButton>, keyboardActive: Bool) -> Set<MouseButton>? {
    if keyboardEnabled && keyboardActive {
      let keyboardButtons = keyboardActivationMouseButton.buttons
      if !keyboardButtons.isEmpty, buttonsDown == keyboardButtons { return keyboardButtons }
    }
    if mouseCanTriggerIndependently {
      let mouseButtons = mouseButton.buttons
      if !mouseButtons.isEmpty, buttonsDown == mouseButtons { return mouseButtons }
    }
    return nil
  }

  func pendingScrollButtonSets(keyboardActive: Bool) -> [Set<MouseButton>] {
    var result: [Set<MouseButton>] = []
    if keyboardEnabled && keyboardActive, !keyboardActivationMouseButton.buttons.isEmpty {
      result.append(keyboardActivationMouseButton.buttons)
    }
    if mouseCanTriggerIndependently, !mouseButton.buttons.isEmpty,
       !result.contains(mouseButton.buttons) {
      result.append(mouseButton.buttons)
    }
    return result
  }
}

extension Notification.Name {
  static let shortcutsDidChange = Notification.Name("shortcutsDidChange")
}

class ShortcutsManager {
  static let shared = ShortcutsManager()
  var globalMonitors: [Any] = []
  private(set) var activeShortcuts: [ShortcutType: Bool] = [:]
  private var mouseSubscriptions: Set<String> = []
  private var workspaceNotificationObserver: Any?
  private var systemEventObservers: [Any] = []
  private(set) var isScrollResizeKeyboardActive = false
  private var scrollResizeResumeWorkItem: DispatchWorkItem?
  private var shortcutsSuspendedForScrollResize: Set<ShortcutType> = []
  var hasActiveShortcut: Bool {
    activeShortcuts.values.contains(true)
  }

  private init() {
    for type in ShortcutType.allCases {
      activeShortcuts[type] = false
    }
    registerForWorkspaceNotifications()
    registerForSystemEventNotifications()
    updateGlobalShortcuts()
  }

  deinit {
    unregisterForWorkspaceNotifications()
    unregisterForSystemEventNotifications()
  }

  private func registerForWorkspaceNotifications() {
    let notificationCenter = NSWorkspace.shared.notificationCenter
    workspaceNotificationObserver = notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification,
      object: nil,
      queue: .main) { [weak self] _ in
        self?.handleSpaceChange()
      }
  }

  private func unregisterForWorkspaceNotifications() {
    if let observer = workspaceNotificationObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      workspaceNotificationObserver = nil
    }
  }

  /// Register for system events that can silently disable the CGEventTap.
  /// macOS kills event taps on sleep/wake, display changes, and session
  /// transitions without notifying the app. We rebuild all input hooks
  /// when these occur — the same effect as restarting the app.
  private func registerForSystemEventNotifications() {
    let nc = NSWorkspace.shared.notificationCenter

    let wakeObserver = nc.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: .main) { [weak self] _ in
        self?.rebuildAllInputHooks()
      }
    systemEventObservers.append(wakeObserver)

    let sessionObserver = nc.addObserver(
      forName: NSWorkspace.sessionDidBecomeActiveNotification,
      object: nil,
      queue: .main) { [weak self] _ in
        self?.rebuildAllInputHooks()
      }
    systemEventObservers.append(sessionObserver)

    let screensObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main) { [weak self] _ in
        self?.rebuildAllInputHooks()
      }
    systemEventObservers.append(screensObserver)
  }

  private func unregisterForSystemEventNotifications() {
    let workspaceCenter = NSWorkspace.shared.notificationCenter
    let defaultCenter = NotificationCenter.default
    for observer in systemEventObservers {
      workspaceCenter.removeObserver(observer)
      defaultCenter.removeObserver(observer)
    }
    systemEventObservers = []
  }

  /// Fully tear down and rebuild all input interception infrastructure.
  /// Call this when the CGEventTap may have been disabled by the system
  /// (sleep, display change, session lock, etc.).
  private func rebuildAllInputHooks() {
    // After a system event we can't trust that modifier keys are still held.
    // Let the next key event re-establish tracking naturally.
    stopAllActiveTracking()
    CGEventSupervisor.shared.cancelAll()
    updateGlobalShortcuts()
    MouseOnlyActionManager.shared.forceRebuild()
    SideButtonModeManager.shared.updateSubscription()
    TrackpadGestureManager.shared.updateEnabledState()
  }

  func applyEnabledState() {
    stopAllActiveTracking()
    updateGlobalShortcuts()
    MouseOnlyActionManager.shared.updateSubscriptions()
    SideButtonModeManager.shared.updateSubscription()
  }

  private func stopAllActiveTracking() {
    for type in ShortcutType.allCases where activeShortcuts[type] == true {
      let action: MouseAction = type == .move ? .move : .resize
      MouseTracker.shared.stopTracking(for: action)
      cleanupMouseSubscriptions(action: action)
      activeShortcuts[type] = false
    }
  }

  private func handleSpaceChange() {
    isScrollResizeKeyboardActive = false
    scrollResizeResumeWorkItem?.cancel()
    scrollResizeResumeWorkItem = nil
    shortcutsSuspendedForScrollResize.removeAll()
    for type in ShortcutType.allCases where activeShortcuts[type] == true {
      let action: MouseAction = type == .move ? .move : .resize
      if let loaded = load(for: type) {
        stopTracking(loaded, action)
      } else {
        MouseTracker.shared.stopTracking(for: action)
        cleanupMouseSubscriptions(action: action)
        activeShortcuts[type] = false
      }
    }
  }

  func cleanupAllShortcuts() {
    scrollResizeResumeWorkItem?.cancel()
    scrollResizeResumeWorkItem = nil
    shortcutsSuspendedForScrollResize.removeAll()
    for type in ShortcutType.allCases {
      if activeShortcuts[type] == true {
        let action = type == .move ? MouseAction.move : MouseAction.resize
        MouseTracker.shared.stopTracking(for: action)
        cleanupMouseSubscriptions(action: action)
      }
    }
    removeGlobalMonitors()
    removeAllActions()
    for type in ShortcutType.allCases {
      activeShortcuts[type] = false
    }
    isScrollResizeKeyboardActive = false
    unregisterForWorkspaceNotifications()
  }

  func save(_ userShortcut: UserShortcut) {
    if let keyboardShortcut = userShortcut.keyboardShortcut {
      do {
        let data = try JSONEncoder().encode(keyboardShortcut)
        UserDefaults.standard.set(data, forKey: keyboardShortcutKey(for: userShortcut.type))

        if let shortcut = userShortcut.shortcut ?? keyboardShortcut.shortcutRecorderShortcut {
          let data = try NSKeyedArchiver.archivedData(withRootObject: shortcut, requiringSecureCoding: false)
          UserDefaults.standard.set(data, forKey: userShortcut.type.rawValue)
        } else {
          UserDefaults.standard.removeObject(forKey: userShortcut.type.rawValue)
        }
      } catch {
        print("Error: \(error)")
      }
    } else {
      UserDefaults.standard.removeObject(forKey: keyboardShortcutKey(for: userShortcut.type))
      UserDefaults.standard.removeObject(forKey: userShortcut.type.rawValue)
    }

    UserDefaults.standard.set(userShortcut.mouseButton.rawValue, forKey: mouseButtonKey(for: userShortcut.type))
    UserDefaults.standard.set(userShortcut.keyboardEnabled, forKey: keyboardEnabledKey(for: userShortcut.type))
    UserDefaults.standard.set(userShortcut.mouseEnabled, forKey: mouseEnabledKey(for: userShortcut.type))
    UserDefaults.standard.set(userShortcut.independentTriggers, forKey: independentTriggersKey(for: userShortcut.type))
    UserDefaults.standard.set(userShortcut.keyboardMouseButton.rawValue, forKey: keyboardMouseButtonKey(for: userShortcut.type))

    updateGlobalShortcuts()
    MouseOnlyActionManager.shared.updateSubscriptions()
    NotificationCenter.default.post(name: .shortcutsDidChange, object: userShortcut.type)
  }

  func loadScrollResizeConfiguration() -> ScrollResizeConfiguration {
    let defaults = UserDefaults.standard
    let hasSavedConfiguration = defaults.object(forKey: scrollResizeKeyboardEnabledKey) != nil ||
      defaults.object(forKey: scrollResizeMouseEnabledKey) != nil

    var keyboardShortcut: KeyboardShortcut? = KeyboardShortcut(keyCode: nil, modifierFlags: [.option])
    if let data = defaults.data(forKey: scrollResizeKeyboardShortcutKey),
       let decoded = try? JSONDecoder().decode(KeyboardShortcut.self, from: data) {
      keyboardShortcut = decoded
    }

    if hasSavedConfiguration {
      return ScrollResizeConfiguration(
        keyboardShortcut: keyboardShortcut,
        mouseButton: MouseButton.parse(rawValue: defaults.string(forKey: scrollResizeMouseButtonKey)),
        keyboardEnabled: defaults.bool(forKey: scrollResizeKeyboardEnabledKey),
        mouseEnabled: defaults.bool(forKey: scrollResizeMouseEnabledKey),
        independentTriggers: defaults.object(forKey: scrollResizeIndependentTriggersKey) == nil ? true : defaults.bool(forKey: scrollResizeIndependentTriggersKey),
        keyboardMouseButton: MouseButton.parse(rawValue: defaults.string(forKey: scrollResizeKeyboardMouseButtonKey))
      )
    }

    // Migrate the first scroll-resize implementation into the unified shortcut UI.
    let legacy = PreferencesManager.loadScrollResizeTrigger()
    let mouseButton: MouseButton
    switch (legacy.usesMiddleButton, legacy.usesRightButton) {
    case (true, true): mouseButton = .middleRight
    case (true, false): mouseButton = .middle
    case (false, true): mouseButton = .right
    case (false, false): mouseButton = .none
    }
    return ScrollResizeConfiguration(
      keyboardShortcut: keyboardShortcut,
      mouseButton: mouseButton,
      keyboardEnabled: legacy.usesOption,
      mouseEnabled: mouseButton != .none,
      independentTriggers: true,
      keyboardMouseButton: .none
    )
  }

  func saveScrollResizeConfiguration(_ configuration: ScrollResizeConfiguration) {
    let defaults = UserDefaults.standard
    if let keyboardShortcut = configuration.keyboardShortcut,
       let data = try? JSONEncoder().encode(keyboardShortcut) {
      defaults.set(data, forKey: scrollResizeKeyboardShortcutKey)
    } else {
      defaults.removeObject(forKey: scrollResizeKeyboardShortcutKey)
    }
    defaults.set(configuration.keyboardEnabled, forKey: scrollResizeKeyboardEnabledKey)
    defaults.set(configuration.mouseButton.rawValue, forKey: scrollResizeMouseButtonKey)
    defaults.set(configuration.mouseEnabled, forKey: scrollResizeMouseEnabledKey)
    defaults.set(configuration.independentTriggers, forKey: scrollResizeIndependentTriggersKey)
    defaults.set(configuration.keyboardMouseButton.rawValue, forKey: scrollResizeKeyboardMouseButtonKey)
    defaults.set(ScrollResizeTrigger.off.rawValue, forKey: PreferenceKey.scrollResizeTrigger.rawValue)

    updateGlobalShortcuts()
    MouseOnlyActionManager.shared.updateSubscriptions()
    NotificationCenter.default.post(name: .shortcutsDidChange, object: nil)
  }

  func load(for type: ShortcutType) -> UserShortcut? {
    let mouseButton = MouseButton.parse(rawValue: UserDefaults.standard.string(forKey: mouseButtonKey(for: type)))
    let hasSavedKeyboardTrigger = UserDefaults.standard.object(forKey: keyboardEnabledKey(for: type)) != nil
    let hasSavedMouseTrigger = UserDefaults.standard.object(forKey: mouseEnabledKey(for: type)) != nil
    let keyboardEnabled = loadTriggerBool(forKey: keyboardEnabledKey(for: type), defaultValue: true)
    let independentTriggers = loadTriggerBool(forKey: independentTriggersKey(for: type), defaultValue: true)
    let keyboardMouseButton = MouseButton.parse(rawValue: UserDefaults.standard.string(forKey: keyboardMouseButtonKey(for: type)))
    let mouseEnabled = loadTriggerBool(
      forKey: mouseEnabledKey(for: type),
      defaultValue: !hasSavedKeyboardTrigger && !hasSavedMouseTrigger && PreferencesManager.loadBool(for: .requireMouseClick) && mouseButton != .none
    )

    if let data = UserDefaults.standard.data(forKey: keyboardShortcutKey(for: type)) {
      do {
        let keyboardShortcut = try JSONDecoder().decode(KeyboardShortcut.self, from: data)
        let shortcut = loadLegacyShortcut(for: type) ?? keyboardShortcut.shortcutRecorderShortcut
        return UserShortcut(type: type, shortcut: shortcut, keyboardShortcut: keyboardShortcut, mouseButton: mouseButton, keyboardEnabled: keyboardEnabled, mouseEnabled: mouseEnabled, independentTriggers: independentTriggers, keyboardMouseButton: keyboardMouseButton)
      } catch {
        print("Error decoding shortcut: \(error.localizedDescription)")
      }
    }

    if let shortcut = loadLegacyShortcut(for: type) {
      let migrated = UserShortcut(type: type, shortcut: shortcut, mouseButton: mouseButton, keyboardEnabled: keyboardEnabled, mouseEnabled: mouseEnabled, independentTriggers: independentTriggers, keyboardMouseButton: keyboardMouseButton)

      if let keyboardShortcut = migrated.keyboardShortcut {
        do {
          let data = try JSONEncoder().encode(keyboardShortcut)
          UserDefaults.standard.set(data, forKey: keyboardShortcutKey(for: type))
          UserDefaults.standard.set(mouseButton.rawValue, forKey: mouseButtonKey(for: type))
        } catch {
          print("Error migrating shortcut: \(error.localizedDescription)")
        }
      }

      return migrated
    }

    return UserShortcut(type: type, mouseButton: mouseButton, keyboardEnabled: keyboardEnabled, mouseEnabled: mouseEnabled, independentTriggers: independentTriggers, keyboardMouseButton: keyboardMouseButton)
  }

  func delete(for type: ShortcutType) {
    UserDefaults.standard.removeObject(forKey: keyboardShortcutKey(for: type))
    UserDefaults.standard.removeObject(forKey: type.rawValue)
    UserDefaults.standard.removeObject(forKey: mouseButtonKey(for: type))
    UserDefaults.standard.removeObject(forKey: keyboardEnabledKey(for: type))
    UserDefaults.standard.removeObject(forKey: mouseEnabledKey(for: type))
    UserDefaults.standard.removeObject(forKey: independentTriggersKey(for: type))
    UserDefaults.standard.removeObject(forKey: keyboardMouseButtonKey(for: type))
    updateGlobalShortcuts()
    MouseOnlyActionManager.shared.updateSubscriptions()
    NotificationCenter.default.post(name: .shortcutsDidChange, object: type)
  }

  func removeClickActionsForAll() {
    for type in ShortcutType.allCases {
      if var userShortcut = load(for: type) {
        userShortcut.mouseButton = .none
        userShortcut.mouseEnabled = false
        self.save(userShortcut)
      }
    }
  }

  private func clearActionsAndMonitors() {
    removeAllActions()
    removeGlobalMonitors()
    cleanupAllMouseSubscriptions()
  }

  private func removeAllActions() {
    AppDelegate.shared.shortcutMonitor?.removeAllActions()
  }

  private func removeGlobalMonitors() {
    for monitor in self.globalMonitors {
      NSEvent.removeMonitor(monitor)
    }
    self.globalMonitors = []
  }

  private func cleanupAllMouseSubscriptions() {
    for subscriptionKey in mouseSubscriptions {
      CGEventSupervisor.shared.cancel(subscriber: subscriptionKey)
    }
    mouseSubscriptions.removeAll()
  }

  private func keyboardShortcutKey(for type: ShortcutType) -> String {
    "\(type.rawValue)_keyboardShortcut"
  }

  private func mouseButtonKey(for type: ShortcutType) -> String {
    "\(type.rawValue)_mouseButton"
  }

  private func keyboardEnabledKey(for type: ShortcutType) -> String {
    "\(type.rawValue)_keyboardEnabled"
  }

  private func mouseEnabledKey(for type: ShortcutType) -> String {
    "\(type.rawValue)_mouseEnabled"
  }

  private func independentTriggersKey(for type: ShortcutType) -> String {
    "\(type.rawValue)_independentTriggers"
  }

  private func keyboardMouseButtonKey(for type: ShortcutType) -> String {
    "\(type.rawValue)_keyboardMouseButton"
  }

  private func loadTriggerBool(forKey key: String, defaultValue: Bool) -> Bool {
    guard UserDefaults.standard.object(forKey: key) != nil else { return defaultValue }
    return UserDefaults.standard.bool(forKey: key)
  }

  private func loadLegacyShortcut(for type: ShortcutType) -> Shortcut? {
    guard let data = UserDefaults.standard.data(forKey: type.rawValue) else { return nil }
    do {
      return try NSKeyedUnarchiver.unarchivedObject(ofClass: Shortcut.self, from: data)
    } catch {
      print("Error unarchiving data: \(error.localizedDescription)")
      return nil
    }
  }

  // Regular shortcuts (key + modifiers)
  private func addActions(mouseAction: MouseAction, for userShortcut: UserShortcut) {
    guard let shortcut = userShortcut.shortcut else { return }

    let keydownAction = ShortcutAction(shortcut: shortcut) { _ in
      self.activeShortcuts[userShortcut.type] = true
      self.startTracking(userShortcut, mouseAction)
      return true
    }

    let keyupAction = ShortcutAction(shortcut: shortcut) { _ in
      self.stopTracking(userShortcut, mouseAction)
      self.activeShortcuts[userShortcut.type] = false
      return true
    }

    AppDelegate.shared.shortcutMonitor?.addAction(keydownAction, forKeyEvent: .down)
    AppDelegate.shared.shortcutMonitor?.addAction(keyupAction, forKeyEvent: .up)
  }

  // Handle modifier-only shortcuts
  private func addGlobalMonitors(mouseAction: MouseAction, for userShortcut: UserShortcut) {
    guard let shortcut = userShortcut.shortcut else { return }

    let flagsChangedHandler: (NSEvent) -> Void = { [weak self] event in
      guard let self = self else { return }

      let eventFlags = event.modifierFlags.swiftShiftShortcutFlags
      let shortcutFlags = shortcut.modifierFlags.swiftShiftShortcutFlags
      let shortcutType = userShortcut.type
      let isActive = self.activeShortcuts[shortcutType] ?? false
      let keysDown = self.checkForAdditionalKeysDown()

      if eventFlags == shortcutFlags && !isActive && !keysDown {
        self.startTracking(userShortcut, mouseAction)
        self.activeShortcuts[shortcutType] = true
      } else if eventFlags != shortcutFlags && isActive {
        self.stopTracking(userShortcut, mouseAction)
        self.activeShortcuts[shortcutType] = false
      }
    }

    if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged], handler: flagsChangedHandler) {
      globalMonitors.append(monitor)
    }

    // Monitor key events to release shortcut when non-modifier keys are pressed
    if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp], handler: { [weak self] event in
      guard let self = self else { return }

      for type in ShortcutType.allCases {
        if self.activeShortcuts[type] == true {
          let action = type == .move ? MouseAction.move : MouseAction.resize
          if let loaded = self.load(for: type) {
            self.stopTracking(loaded, action)
          } else {
            MouseTracker.shared.stopTracking(for: action)
          }
          self.activeShortcuts[type] = false
        }
      }
    }) {
      globalMonitors.append(monitor)
    }

    if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged], handler: { event in
      flagsChangedHandler(event)
      return event
    }) {
      globalMonitors.append(monitor)
    }
  }

  private func addEventMonitors(mouseAction: MouseAction, for userShortcut: UserShortcut) {
    guard userShortcut.keyboardShortcut != nil else { return }

    let eventHandler: (NSEvent) -> Void = { [weak self] event in
      self?.handleShortcutEvent(event, mouseAction: mouseAction, for: userShortcut)
    }

    if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp], handler: eventHandler) {
      globalMonitors.append(monitor)
    }

    if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp], handler: { event in
      eventHandler(event)
      return event
    }) {
      globalMonitors.append(monitor)
    }
  }

  private func handleShortcutEvent(_ event: NSEvent, mouseAction: MouseAction, for userShortcut: UserShortcut) {
    guard let keyboardShortcut = userShortcut.keyboardShortcut else { return }

    let shortcutType = userShortcut.type
    let isActive = activeShortcuts[shortcutType] ?? false

    switch event.type {
    case .flagsChanged:
      if keyboardShortcut.isModifierOnly {
        let isMatching = event.modifierFlags.swiftShiftShortcutFlags == keyboardShortcut.modifierFlags
        if isMatching && !isActive {
          startTracking(userShortcut, mouseAction)
          activeShortcuts[shortcutType] = true
        } else if !isMatching && isActive {
          stopTracking(userShortcut, mouseAction)
        }
      } else if isActive && event.modifierFlags.swiftShiftShortcutFlags != keyboardShortcut.modifierFlags {
        stopTracking(userShortcut, mouseAction)
      }
    case .keyDown:
      guard !event.isARepeat else { return }

      if keyboardShortcut.isModifierOnly {
        if isActive {
          stopTracking(userShortcut, mouseAction)
        }
      } else if matches(event, keyboardShortcut) {
        if !isActive {
          activeShortcuts[shortcutType] = true
          startTracking(userShortcut, mouseAction)
        }
      } else if isActive {
        stopTracking(userShortcut, mouseAction)
      }
    case .keyUp:
      if keyboardShortcut.isModifierOnly {
        if isActive {
          stopTracking(userShortcut, mouseAction)
        }
      } else if event.keyCode == keyboardShortcut.keyCode && isActive {
        stopTracking(userShortcut, mouseAction)
      }
    default:
      break
    }
  }

  private func matches(_ event: NSEvent, _ shortcut: KeyboardShortcut) -> Bool {
    guard let keyCode = shortcut.keyCode else { return false }
    return event.keyCode == keyCode && event.modifierFlags.swiftShiftShortcutFlags == shortcut.modifierFlags
  }

  private func checkForAdditionalKeysDown() -> Bool {
    guard let currentEvent = NSApp.currentEvent else { return false }
    switch currentEvent.type {
    case .keyDown, .keyUp:
      let nonModifierKeyCodes = Set<UInt16>(36...126)
      if nonModifierKeyCodes.contains(currentEvent.keyCode) {
        return true
      }
    default:
      break
    }
    return false
  }

  private func addScrollResizeKeyboardMonitors(for configuration: ScrollResizeConfiguration) {
    guard configuration.keyboardEnabled, let shortcut = configuration.keyboardShortcut else {
      isScrollResizeKeyboardActive = false
      return
    }

    let handler: (NSEvent) -> Void = { [weak self] event in
      self?.handleScrollResizeShortcutEvent(event, shortcut: shortcut)
    }
    if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp], handler: handler) {
      globalMonitors.append(monitor)
    }
    if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp], handler: { event in
      handler(event)
      return event
    }) {
      globalMonitors.append(monitor)
    }
  }

  private func handleScrollResizeShortcutEvent(_ event: NSEvent, shortcut: KeyboardShortcut) {
    let flagsMatch = event.modifierFlags.swiftShiftShortcutFlags == shortcut.modifierFlags
    switch event.type {
    case .flagsChanged:
      if shortcut.isModifierOnly {
        isScrollResizeKeyboardActive = flagsMatch && !shortcut.modifierFlags.isEmpty
      } else if isScrollResizeKeyboardActive && !flagsMatch {
        isScrollResizeKeyboardActive = false
      }
    case .keyDown:
      guard !event.isARepeat else { return }
      if shortcut.isModifierOnly {
        isScrollResizeKeyboardActive = false
      } else {
        isScrollResizeKeyboardActive = matches(event, shortcut)
      }
    case .keyUp:
      if shortcut.isModifierOnly || event.keyCode == shortcut.keyCode {
        isScrollResizeKeyboardActive = false
      }
    default:
      break
    }
  }

  private func updateGlobalShortcuts() {
    scrollResizeResumeWorkItem?.cancel()
    scrollResizeResumeWorkItem = nil
    shortcutsSuspendedForScrollResize.removeAll()
    clearActionsAndMonitors()
    isScrollResizeKeyboardActive = false
    guard PreferencesManager.isSwiftShiftEnabled else { return }

    for type in ShortcutType.allCases {
      if let userShortcut = load(for: type), userShortcut.keyboardEnabled, let keyboardShortcut = userShortcut.keyboardShortcut {
        let mouseAction = type == .move ? MouseAction.move : MouseAction.resize

        if keyboardShortcut.usesFunctionModifier || userShortcut.shortcut == nil {
          addEventMonitors(mouseAction: mouseAction, for: userShortcut)
        } else if let shortcut = userShortcut.shortcut {
          let isModifierOnlyShortcut = keyboardShortcut.isModifierOnly || shortcut.charactersIgnoringModifiers == nil

          if isModifierOnlyShortcut {
            addGlobalMonitors(mouseAction: mouseAction, for: userShortcut)
          } else {
            addActions(mouseAction: mouseAction, for: userShortcut)
          }
        } else {
          addEventMonitors(mouseAction: mouseAction, for: userShortcut)
        }
      }
    }
    addScrollResizeKeyboardMonitors(for: loadScrollResizeConfiguration())
    addScrollResizeSubscription()
  }

  private func addScrollResizeSubscription() {
    let key = "scrollResize"
    CGEventSupervisor.shared.subscribe(as: key, to: .cgEvents(.scrollWheel), using: { [weak self] event in
      guard let self = self, !SideButtonModeManager.shared.isHeld,
            let scrollEvent = NSEvent(cgEvent: event) else { return }
      let configuration = self.loadScrollResizeConfiguration()
      guard configuration.keyboardEnabled,
            configuration.keyboardActivationMouseButton == .none
      else { return }
      let vertical = scrollEvent.scrollingDeltaY
      let horizontal = scrollEvent.scrollingDeltaX
      guard ScrollResizeInput.shouldResize(
        triggerActive: self.isScrollResizeKeyboardActive,
        vertical: vertical,
        horizontal: horizontal,
        hasBlockingShortcut: false
      ) else { return }
      if scrollEvent.momentumPhase != [] {
        if MouseTracker.shared.isScrollResizing { event.cancel() }
        return
      }
      self.suspendConflictingModifierShortcutsForScrollResize()
      let steps = ScrollResizeInput.steps(
        vertical: vertical,
        precise: scrollEvent.hasPreciseScrollingDeltas,
        directionInvertedFromDevice: scrollEvent.isDirectionInvertedFromDevice,
        inverted: PreferencesManager.loadBool(for: .invertScrollResize)
      )
      if MouseTracker.shared.resizeWithScroll(at: event.location, delta: steps) {
        self.scheduleSuspendedShortcutResume()
        event.cancel()
      } else {
        self.scheduleSuspendedShortcutResume(delay: 0)
      }
    })
    mouseSubscriptions.insert(key)
  }

  /// A modifier-only Move/Resize shortcut may intentionally share the same keys as
  /// Scroll Resize (for example Control). Scrolling temporarily yields the window
  /// tracker to Scroll Resize, then restores it if the modifier is still held.
  private func suspendConflictingModifierShortcutsForScrollResize() {
    for type in ShortcutType.allCases where activeShortcuts[type] == true {
      guard let shortcut = load(for: type),
            shortcut.keyboardEnabled,
            shortcut.keyboardShortcut?.isModifierOnly == true,
            shortcut.keyboardActivationMouseButton == .none,
            isShortcutStillPressed(shortcut)
      else { continue }
      let action: MouseAction = type == .move ? .move : .resize
      guard MouseTracker.shared.isActivelyTracking(for: action) else { continue }
      MouseTracker.shared.stopTracking(for: action)
      shortcutsSuspendedForScrollResize.insert(type)
    }
  }

  private func scheduleSuspendedShortcutResume(delay: TimeInterval = 0.36) {
    guard !shortcutsSuspendedForScrollResize.isEmpty else { return }
    scrollResizeResumeWorkItem?.cancel()
    let workItem = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      if MouseTracker.shared.isScrollResizing {
        self.scheduleSuspendedShortcutResume()
        return
      }
      let suspended = self.shortcutsSuspendedForScrollResize
      self.shortcutsSuspendedForScrollResize.removeAll()
      self.scrollResizeResumeWorkItem = nil
      for type in suspended where self.activeShortcuts[type] == true {
        guard let shortcut = self.load(for: type),
              shortcut.keyboardShortcut?.isModifierOnly == true,
              shortcut.keyboardActivationMouseButton == .none,
              self.isShortcutStillPressed(shortcut)
        else { continue }
        self.startTracking(shortcut, type == .move ? .move : .resize)
      }
    }
    scrollResizeResumeWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
  }

  private func startTracking(_ userShortcut: UserShortcut, _ action: MouseAction) {
    let mouseButton = userShortcut.keyboardActivationMouseButton
    if mouseButton == .none {
      MouseTracker.shared.startTracking(for: action, button: .none)
      return
    }

    if mouseButton.isChord {
      startTrackingWithChord(userShortcut, mouseButton: mouseButton, action)
      return
    }

    guard let downEvent = mouseButton.downEventType,
          let dragEvent = mouseButton.dragEventType,
          let upEvent = mouseButton.upEventType
    else { return }
    let downKey = "\(action.rawValue)_mouseDown"
    let dragKey = "\(action.rawValue)_mouseDrag"
    let upKey = "\(action.rawValue)_mouseUp"
    var pendingDown: CGEvent?
    var pendingLocation: CGPoint = .zero
    var didStartTracking = false

    // Be defensive: shortcut events can arrive repeatedly or cleanup can be skipped
    // by system state changes. Ensure we never accumulate duplicate event taps.
    cleanupMouseSubscriptions(action: action)

    CGEventSupervisor.shared.subscribe(
      as: downKey,
      to: .cgEvents(downEvent),
      using: { [weak self] event in
        guard let self = self, self.activeShortcuts[userShortcut.type] == true else { return }
        guard mouseButton.matches(event) else { return }
        if isSwiftShiftReplay(event) { return }
        guard self.isShortcutStillPressed(userShortcut) else {
          self.stopTracking(userShortcut, action)
          return
        }
        if WindowManager.isIgnoredApp(at: event.location) { return }
        pendingDown = event.copy()
        pendingLocation = event.location
        didStartTracking = false
        event.cancel()
      })

    CGEventSupervisor.shared.subscribe(
      as: dragKey,
      to: .cgEvents(dragEvent),
      using: { [weak self] event in
        guard let self = self, self.activeShortcuts[userShortcut.type] == true else { return }
        guard mouseButton.matches(event) else { return }
        if isSwiftShiftReplay(event) { return }
        guard self.isShortcutStillPressed(userShortcut) else { return }
        if didStartTracking {
          MouseTracker.shared.queueExternalMouseUpdate(
            withMouseLocation: event.location,
            timestamp: ProcessInfo.processInfo.systemUptime
          )
          event.cancel()
          return
        }
        guard pendingDown != nil else { return }
        let dx = event.location.x - pendingLocation.x
        let dy = event.location.y - pendingLocation.y
        guard hypot(dx, dy) > swiftShiftClickDragThreshold else {
          event.cancel()
          return
        }
        if MouseTracker.shared.startTrackingForExternalMouseUpdates(
          for: action,
          initialMouseLocation: pendingLocation
        ) {
          didStartTracking = true
          MouseTracker.shared.queueExternalMouseUpdate(
            withMouseLocation: event.location,
            timestamp: ProcessInfo.processInfo.systemUptime
          )
          event.cancel()
        } else if let pending = pendingDown {
          postSwiftShiftReplay(pending)
          pendingDown = nil
        }
      })

    CGEventSupervisor.shared.subscribe(
      as: upKey,
      to: .cgEvents(upEvent),
      using: { [weak self] event in
        guard let self = self, self.activeShortcuts[userShortcut.type] == true else { return }
        guard mouseButton.matches(event) else { return }
        if isSwiftShiftReplay(event) { return }
        guard self.isShortcutStillPressed(userShortcut) else {
          self.stopTracking(userShortcut, action)
          return
        }
        guard let pending = pendingDown else { return }
        pendingDown = nil
        event.cancel()
        if didStartTracking {
          didStartTracking = false
          MouseTracker.shared.stopTracking(for: action)
        } else {
          postSwiftShiftReplay(pending)
          postSwiftShiftReplay(event)
        }
      })

    mouseSubscriptions.insert(downKey)
    mouseSubscriptions.insert(dragKey)
    mouseSubscriptions.insert(upKey)
  }

  private func startTrackingWithChord(_ userShortcut: UserShortcut, mouseButton: MouseButton, _ action: MouseAction) {
    let chord = mouseButton.buttons
    let pair = chord.sorted { $0.rawValue < $1.rawValue }
    guard pair.count == 2,
          let downA = pair[0].downEventType, let downB = pair[1].downEventType,
          let upA = pair[0].upEventType, let upB = pair[1].upEventType
    else { return }
    let downKey = "\(action.rawValue)_mouseDown"
    let upKey = "\(action.rawValue)_mouseUp"
    var isDown: [MouseButton: Bool] = [:]
    var downEvents: [MouseButton: CGEvent] = [:]
    var isMouseTracking = false

    cleanupMouseSubscriptions(action: action)

    CGEventSupervisor.shared.subscribe(
      as: downKey,
      to: .cgEvents(downA, downB),
      using: { [weak self] event in
        guard let self = self, self.activeShortcuts[userShortcut.type] == true else { return }
        guard let button = MouseButton.physicalButton(of: event), chord.contains(button) else { return }
        if isSwiftShiftReplay(event) { return }
        guard self.isShortcutStillPressed(userShortcut) else {
          self.stopTracking(userShortcut, action)
          return
        }

        if WindowManager.isIgnoredApp(at: event.location) { return }

        isDown[button] = true
        downEvents[button] = event.copy()

        event.cancel()

        if chord.allSatisfy({ isDown[$0] == true }) && !isMouseTracking {
          isMouseTracking = true
          MouseTracker.shared.startTracking(for: action, button: mouseButton)
        }
      })

    CGEventSupervisor.shared.subscribe(
      as: upKey,
      to: .cgEvents(upA, upB),
      using: { [weak self] event in
        guard let self = self, self.activeShortcuts[userShortcut.type] == true else { return }
        guard let button = MouseButton.physicalButton(of: event), chord.contains(button) else { return }
        if isSwiftShiftReplay(event) { return }
        guard self.isShortcutStillPressed(userShortcut) else {
          self.stopTracking(userShortcut, action)
          return
        }

        let wasIntercepted = isDown[button] == true
        guard wasIntercepted else { return }

        let pendingDown: CGEvent? = downEvents[button]
        isDown[button] = false
        downEvents[button] = nil

        event.cancel()

        if isMouseTracking {
          MouseTracker.shared.stopTracking(for: action)
          isMouseTracking = false
        } else if let pending = pendingDown {
          postSwiftShiftReplay(pending)
          postSwiftShiftReplay(event)
        }
      })

    mouseSubscriptions.insert(downKey)
    mouseSubscriptions.insert(upKey)
  }

  private func stopTracking(_ userShortcut: UserShortcut, _ action: MouseAction) {
    MouseTracker.shared.stopTracking(for: action)
    cleanupMouseSubscriptions(action: action)
    activeShortcuts[userShortcut.type] = false
  }

  private func isShortcutStillPressed(_ userShortcut: UserShortcut) -> Bool {
    guard let keyboardShortcut = userShortcut.keyboardShortcut else { return false }
    return NSEvent.modifierFlags.swiftShiftShortcutFlags == keyboardShortcut.modifierFlags
  }

  private func cleanupMouseSubscriptions(action: MouseAction) {
    let downKey = "\(action.rawValue)_mouseDown"
    let dragKey = "\(action.rawValue)_mouseDrag"
    let upKey = "\(action.rawValue)_mouseUp"

    CGEventSupervisor.shared.cancel(subscriber: downKey)
    CGEventSupervisor.shared.cancel(subscriber: dragKey)
    CGEventSupervisor.shared.cancel(subscriber: upKey)

    mouseSubscriptions.remove(downKey)
    mouseSubscriptions.remove(dragKey)
    mouseSubscriptions.remove(upKey)
  }
}

class MouseOnlyActionManager {
  static let shared = MouseOnlyActionManager()

  private let subscriberKey = "mouseOnlyTriggers"
  private var isSubscribed = false
  private var triggers: [Set<MouseButton>: MouseAction] = [:]
  private var watched: Set<MouseButton> = []
  private var buttonsDown: Set<MouseButton> = []
  private var pendingDowns: [(button: MouseButton, event: CGEvent)] = []
  private var activeAction: MouseAction?
  private var activeButtons: Set<MouseButton> = []   // the buttons the running gesture was started with
  private var scrollGestureButtons: Set<MouseButton> = []
  private var stagedResizeChordButtons: Set<MouseButton> = []
  private var didSwitchMoveToResize = false
  private var suppressUntilAllUp = false
  private var isPassingThrough = false
  private var workspaceNotificationObserver: Any?
  private var healthCheckTimer: Timer?

  private init() {
    registerForWorkspaceNotifications()
    startHealthCheckTimer()
  }

  deinit {
    cleanup()
  }

  func updateSubscriptions() {
    let newTriggers = configuredTriggers()
    var newWatched = newTriggers.keys.reduce(into: Set<MouseButton>()) { $0.formUnion($1) }
    let scrollConfiguration = ShortcutsManager.shared.loadScrollResizeConfiguration()
    newWatched.formUnion(scrollConfiguration.watchedMouseButtons)

    if newTriggers != triggers || newWatched != watched {
      reset()
      unsubscribe()
    }
    triggers = newTriggers
    watched = newWatched

    if watched.isEmpty {
      reset()
      unsubscribe()
    } else {
      subscribeIfNeeded()
    }
  }

  /// Force teardown and rebuild of mouse-only subscriptions.
  /// Use after system events (sleep, display change, session lock)
  /// that may have disabled the CGEventTap without our knowledge.
  func forceRebuild() {
    reset()
    unsubscribe()
    triggers = [:]
    watched = []
    updateSubscriptions()
  }

  /// Periodic health check for the CGEventTap. macOS can silently disable
  /// taps during Secure Input sessions (password prompts, sudo in Terminal)
  /// with no notification. This timer ensures we recover within 60 seconds.
  private func startHealthCheckTimer() {
    healthCheckTimer?.invalidate()
    healthCheckTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      guard let self = self, self.isSubscribed else { return }
      // Don't rebuild mid-gesture — would drop pending mouse events
      guard self.activeAction == nil, self.pendingDowns.isEmpty else { return }
      self.forceRebuild()
    }
  }

  func cleanup() {
    healthCheckTimer?.invalidate()
    healthCheckTimer = nil
    reset()
    unsubscribe()
    unregisterForWorkspaceNotifications()
  }

  private func registerForWorkspaceNotifications() {
    let notificationCenter = NSWorkspace.shared.notificationCenter
    workspaceNotificationObserver = notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification,
      object: nil,
      queue: .main) { [weak self] _ in
        self?.reset()
      }
  }

  private func unregisterForWorkspaceNotifications() {
    if let observer = workspaceNotificationObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      workspaceNotificationObserver = nil
    }
  }

  private func subscribeIfNeeded() {
    guard !isSubscribed else { return }

    var types = watched.flatMap { [$0.downEventType, $0.upEventType, $0.dragEventType] }.compactMap { $0 }
    if !ShortcutsManager.shared.loadScrollResizeConfiguration().watchedMouseButtons.isEmpty {
      types.append(.scrollWheel)
    }
    guard !types.isEmpty else { return }

    CGEventSupervisor.shared.subscribe(
      as: subscriberKey,
      to: CGEventSupervisor.EventDescriptor<CGEventType>(rawValue: types),
      using: { [weak self] event in
        self?.handle(event)
      })

    isSubscribed = true
  }

  private func unsubscribe() {
    guard isSubscribed else { return }
    CGEventSupervisor.shared.cancel(subscriber: subscriberKey)
    isSubscribed = false
  }

  private func configuredTriggers() -> [Set<MouseButton>: MouseAction] {
    guard PreferencesManager.isSwiftShiftEnabled else { return [:] }
    var result: [Set<MouseButton>: MouseAction] = [:]
    for type in ShortcutType.allCases {
      guard let shortcut = ShortcutsManager.shared.load(for: type),
            shortcut.mouseCanTriggerIndependently, shortcut.mouseButton.canTriggerWithoutKeyboard
      else { continue }
      result[shortcut.mouseButton.buttons] = type == .move ? .move : .resize
    }
    return result
  }

  private func handle(_ event: CGEvent) {
    if isSwiftShiftReplay(event) { return }
    if SideButtonModeManager.shared.isHeld || SideButtonModeManager.shared.isFinishing { return }
    if TrackpadGestureManager.shared.isGestureActive {
      if event.type == .leftMouseDown || event.type == .leftMouseUp { event.cancel() }
      return
    }
    if event.type == .scrollWheel {
      handleMouseButtonScroll(event)
      return
    }
    guard let button = MouseButton.physicalButton(of: event), watched.contains(button) else { return }

    syncButtonStateFromSystem()
    updateStagedResizeChord(button: button, eventType: event.type)
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      buttonsDown.insert(button)
    case .leftMouseUp, .rightMouseUp, .otherMouseUp:
      buttonsDown.remove(button)
    default:
      break
    }
    buttonsDown.formUnion(stagedResizeChordButtons)

    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      handleDown(button, event)
    case .leftMouseUp, .rightMouseUp, .otherMouseUp:
      handleUp(button, event)
    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      handleDrag(event)
    default:
      break
    }

    if buttonsDown.isEmpty { reset() }
  }

  private func handleDown(_ button: MouseButton, _ event: CGEvent) {
    if switchMoveToResizeIfConfigured(button: button, event: event) { return }

    if activeAction != nil || suppressUntilAllUp {
      event.cancel()
      return
    }

    if isPassingThrough { return }

    // A keyboard-held shortcut owns the mouse.
    if ShortcutsManager.shared.hasActiveShortcut { return }

    if pendingDowns.isEmpty, WindowManager.isIgnoredApp(at: event.location) {
      isPassingThrough = true
      return
    }

    guard let copy = event.copy() else { return }
    pendingDowns.append((button, copy))
    event.cancel()

    if let action = triggers[buttonsDown], buttonsDown.count == 2 {
      startAction(action, at: event.location, cancelling: event)
    } else if triggers[buttonsDown] != nil {
      // Single-button trigger: starts once the pointer moves past the click threshold.
    } else if isPendingScrollResizeChord(buttonsDown) {
      // Keep the button press pending until scrolling, dragging, or release reveals intent.
    } else if !triggers.keys.contains(where: { buttonsDown.isStrictSubset(of: $0) }) {
      // Nothing we watch can still be reached: hand the presses back to the app.
      replayPendingDowns()
      isPassingThrough = true
    }
    // Otherwise a partial chord: keep holding the pending down.
  }

  private func handleDrag(_ event: CGEvent) {
    if !scrollGestureButtons.isEmpty {
      event.cancel()
      return
    }
    if activeAction != nil {
      MouseTracker.shared.queueExternalMouseUpdate(withMouseLocation: event.location, timestamp: ProcessInfo.processInfo.systemUptime)
      event.cancel()
      return
    }

    if suppressUntilAllUp {
      event.cancel()
      return
    }

    if isPassingThrough || pendingDowns.isEmpty { return }

    if let action = triggers[buttonsDown] {
      if buttonsDown.count == 2 {
        startAction(action, at: event.location, cancelling: event)
      } else {
        let origin = pendingDowns[0].event.location
        if hypot(event.location.x - origin.x, event.location.y - origin.y) > swiftShiftClickDragThreshold {
          startAction(action, at: origin, cancelling: event)
        } else {
          event.cancel()
        }
      }
    } else {
      replayPendingDowns()
      postSwiftShiftReplay(event)
      event.cancel()
      isPassingThrough = true
    }
  }

  private func handleUp(_ button: MouseButton, _ event: CGEvent) {
    if scrollGestureButtons.contains(button) {
      if MouseTracker.shared.isScrollResizing { MouseTracker.shared.stopTracking(for: .resize) }
      scrollGestureButtons = []
      event.cancel()
      return
    }
    if activeAction != nil {
      if didSwitchMoveToResize,
         activeAction == .resize,
         button == .right,
         buttonsDown.contains(.middle) {
        switchResizeBackToMove(at: event.location)
        event.cancel()
        return
      }
      // Releasing one of the gesture's own buttons ends it. An extra button that was
      // swallowed mid-gesture is swallowed again on the way up and changes nothing.
      if activeButtons.contains(button) {
        stopActiveAction()
        suppressUntilAllUp = true
      }
      event.cancel()
      return
    }

    if suppressUntilAllUp {
      event.cancel()
      return
    }

    if !pendingDowns.isEmpty {
      replayPendingDowns()
      postSwiftShiftReplay(event)
      event.cancel()
    }
  }

  private func startAction(_ action: MouseAction, at location: CGPoint, cancelling event: CGEvent) {
    if MouseTracker.shared.startTrackingForExternalMouseUpdates(for: action, initialMouseLocation: location) {
      activeAction = action
      activeButtons = buttonsDown
      pendingDowns.removeAll()
      event.cancel()
    } else {
      replayPendingDowns()
      isPassingThrough = true
    }
  }

  private func handleMouseButtonScroll(_ event: CGEvent) {
    let configuration = ShortcutsManager.shared.loadScrollResizeConfiguration()
    guard let requiredButtons = configuration.matchingScrollButtons(
            buttonsDown: buttonsDown,
            keyboardActive: ShortcutsManager.shared.isScrollResizeKeyboardActive
          ),
          !isPassingThrough,
          !suppressUntilAllUp,
          activeAction == nil,
          !ShortcutsManager.shared.hasActiveShortcut,
          (scrollGestureButtons == requiredButtons || requiredButtons.allSatisfy { button in
            pendingDowns.contains(where: { $0.button == button })
          }),
          let scrollEvent = NSEvent(cgEvent: event)
    else { return }

    let vertical = scrollEvent.scrollingDeltaY
    let horizontal = scrollEvent.scrollingDeltaX
    guard ScrollResizeInput.shouldResize(
      triggerActive: true,
      vertical: vertical,
      horizontal: horizontal,
      hasBlockingShortcut: false
    ) else { return }
    if scrollEvent.momentumPhase != [] {
      if MouseTracker.shared.isScrollResizing { event.cancel() }
      return
    }
    let steps = ScrollResizeInput.steps(
      vertical: vertical,
      precise: scrollEvent.hasPreciseScrollingDeltas,
      directionInvertedFromDevice: scrollEvent.isDirectionInvertedFromDevice,
      inverted: PreferencesManager.loadBool(for: .invertScrollResize)
    )
    if MouseTracker.shared.resizeWithScroll(at: event.location, delta: steps) {
      pendingDowns.removeAll { requiredButtons.contains($0.button) }
      scrollGestureButtons = requiredButtons
      event.cancel()
    }
  }

  private func isPendingScrollResizeChord(_ currentButtons: Set<MouseButton>) -> Bool {
    let configuration = ShortcutsManager.shared.loadScrollResizeConfiguration()
    return configuration.pendingScrollButtonSets(
      keyboardActive: ShortcutsManager.shared.isScrollResizeKeyboardActive
    ).contains { requiredButtons in
      !currentButtons.isEmpty && currentButtons.isSubset(of: requiredButtons)
    }
  }

  private func updateStagedResizeChord(button: MouseButton, eventType: CGEventType) {
    let resizeShortcut = ShortcutsManager.shared.load(for: .resize)
    let isDown = eventType == .leftMouseDown || eventType == .rightMouseDown || eventType == .otherMouseDown
    let isUp = eventType == .leftMouseUp || eventType == .rightMouseUp || eventType == .otherMouseUp
    guard isDown || isUp else { return }
    stagedResizeChordButtons = MouseChordInput.stagedChordButtons(
      current: stagedResizeChordButtons,
      button: button,
      isDown: isDown,
      enabled: resizeShortcut?.mouseCanTriggerIndependently == true &&
        PreferencesManager.loadBool(for: .allowStagedResizeChord),
      requiredButtons: resizeShortcut?.mouseButton.buttons ?? []
    )
  }

  private func switchMoveToResizeIfConfigured(button: MouseButton, event: CGEvent) -> Bool {
    let resizeShortcut = ShortcutsManager.shared.load(for: .resize)
    let enabled = resizeShortcut?.mouseCanTriggerIndependently == true &&
      PreferencesManager.loadBool(for: .allowStagedResizeChord)
    guard MouseChordInput.shouldSwitchMoveToResize(
      activeAction: activeAction,
      pressedButton: button,
      activeButtons: activeButtons,
      currentButtons: buttonsDown,
      enabled: enabled,
      resizeButtons: resizeShortcut?.mouseButton.buttons ?? []
    ) else { return false }

    MouseTracker.shared.stopTracking(for: .move)
    activeAction = nil
    activeButtons = []
    if MouseTracker.shared.startTrackingForExternalMouseUpdates(for: .resize, initialMouseLocation: event.location) {
      activeAction = .resize
      activeButtons = buttonsDown
      didSwitchMoveToResize = true
    } else if MouseTracker.shared.startTrackingForExternalMouseUpdates(for: .move, initialMouseLocation: event.location) {
      activeAction = .move
      activeButtons = [.middle]
    }
    event.cancel()
    return true
  }

  private func switchResizeBackToMove(at location: CGPoint) {
    MouseTracker.shared.stopTracking(for: .resize)
    activeAction = nil
    activeButtons = []
    didSwitchMoveToResize = false
    if MouseTracker.shared.startTrackingForExternalMouseUpdates(for: .move, initialMouseLocation: location) {
      activeAction = .move
      activeButtons = [.middle]
    }
  }

  private func replayPendingDowns() {
    for pending in pendingDowns { postSwiftShiftReplay(pending.event) }
    pendingDowns.removeAll()
  }

  private func stopActiveAction() {
    if let activeAction {
      MouseTracker.shared.stopTracking(for: activeAction)
      self.activeAction = nil
    }
    activeButtons = []
    didSwitchMoveToResize = false
  }

  private func reset() {
    if !scrollGestureButtons.isEmpty, MouseTracker.shared.isScrollResizing { MouseTracker.shared.stopTracking(for: .resize) }
    stopActiveAction()
    pendingDowns.removeAll()
    suppressUntilAllUp = false
    isPassingThrough = false
    scrollGestureButtons = []
    stagedResizeChordButtons = []
    didSwitchMoveToResize = false
    buttonsDown = []
  }

  private func syncButtonStateFromSystem() {
    buttonsDown = watched.filter { button in
      guard let cgButton = button.cgMouseButton else { return false }
      return CGEventSource.buttonState(.hidSystemState, button: cgButton)
    }
  }
}

/// Optional side-button gesture, activated either by a mouse button event or by
/// the modifier-only shortcut event generated by Logi Options+.
final class SideButtonModeManager {
  static let shared = SideButtonModeManager()
  private let subscriber = "sideButtonMode"
  private let logiShortcutKeyCode: Int64 = 0xffff
  static let detectionNotification = Notification.Name("sideButtonDetection")
  private(set) var isDetecting = false
  private var detectionGeneration = 0
  private var detectedButtonPendingUp: Int?
  private var selectedButton = 0
  private(set) var isHeld = false
  private(set) var isFinishing = false
  private var down: CGEvent?
  private var pendingButton: CGMouseButton?
  private var activeButton: CGMouseButton?
  private var activeAction: MouseAction?
  private var scrolling = false

  private init() {}

  func beginDetection() {
    isDetecting = true
    detectionGeneration += 1
    let generation = detectionGeneration
    updateSubscription()
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
      guard let self, self.isDetecting, self.detectionGeneration == generation else { return }
      self.isDetecting = false
      self.updateSubscription()
      NotificationCenter.default.post(name: Self.detectionNotification, object: nil,
        userInfo: ["status": "No mouse button event received. Try assigning Back or Forward in Logi Options+."])
    }
  }

  func updateSubscription() {
    reset()
    CGEventSupervisor.shared.cancel(subscriber: subscriber)
    selectedButton = PreferencesManager.isSwiftShiftEnabled
      ? UserDefaults.standard.integer(forKey: PreferenceKey.sideButtonMode.rawValue) : 0
    guard selectedButton == -1 || (3...15).contains(selectedButton) || isDetecting else { return }
    let types: [CGEventType] = [.otherMouseDown, .otherMouseUp,
      .leftMouseDown, .leftMouseUp, .leftMouseDragged,
      .rightMouseDown, .rightMouseUp, .rightMouseDragged, .scrollWheel]
      + (selectedButton == -1 ? [.keyDown, .keyUp, .flagsChanged] : [])
    CGEventSupervisor.shared.subscribe(as: subscriber,
      to: CGEventSupervisor.EventDescriptor<CGEventType>(rawValue: types),
      using: { [weak self] event in self?.handle(event) })
  }

  func cleanup() {
    CGEventSupervisor.shared.cancel(subscriber: subscriber)
    reset()
  }

  private func reset() {
    if let action = activeAction { MouseTracker.shared.stopTracking(for: action) }
    if scrolling && MouseTracker.shared.isScrollResizing { MouseTracker.shared.stopTracking(for: .resize) }
    isHeld = false
    isFinishing = false
    down = nil
    pendingButton = nil
    activeButton = nil
    activeAction = nil
    scrolling = false
  }

  private func handle(_ event: CGEvent) {
    if isSwiftShiftReplay(event) { return }
    if selectedButton == -1 {
      if event.type == .keyDown,
         event.getIntegerValueField(.keyboardEventKeycode) == logiShortcutKeyCode,
         event.flags.contains(.maskControl) {
        if !isHeld && !isFinishing && !TrackpadGestureManager.shared.isGestureActive &&
           !ShortcutsManager.shared.hasActiveShortcut &&
           !WindowManager.isIgnoredApp(at: event.location) {
          isHeld = true
        }
        event.cancel()
        return
      }
      if isHeld && ((event.type == .flagsChanged && !event.flags.contains(.maskControl)) ||
                    (event.type == .keyUp &&
                     event.getIntegerValueField(.keyboardEventKeycode) == logiShortcutKeyCode)) {
        finishHeldGesture()
        return
      }
    }
    if event.type == .otherMouseDown || event.type == .otherMouseUp {
      let number = Int(event.getIntegerValueField(.mouseEventButtonNumber))
      if event.type == .otherMouseUp && detectedButtonPendingUp == number {
        detectedButtonPendingUp = nil
        event.cancel()
        return
      }
      if isDetecting && event.type == .otherMouseDown && (3...15).contains(number) {
        detectedButtonPendingUp = number
        isDetecting = false
        detectionGeneration += 1
        UserDefaults.standard.set(number, forKey: PreferenceKey.sideButtonMode.rawValue)
        NotificationCenter.default.post(name: Self.detectionNotification, object: nil,
          userInfo: ["status": "Detected Mouse \(number + 1)"])
        updateSubscription()
        event.cancel()
        return
      }
      guard number == selectedButton else { return }
      if event.type == .otherMouseDown {
        guard !isHeld && !isFinishing && !TrackpadGestureManager.shared.isGestureActive &&
              !ShortcutsManager.shared.hasActiveShortcut &&
              !WindowManager.isIgnoredApp(at: event.location) else { return }
        isHeld = true
      } else {
        guard isHeld else { return }
        finishHeldGesture()
      }
      event.cancel()
      return
    }
    guard isHeld || isFinishing else { return }
    if event.type == .scrollWheel {
      guard isHeld, !isFinishing, pendingButton == nil, activeButton == nil,
            activeAction == nil, let scroll = NSEvent(cgEvent: event),
            scroll.momentumPhase == [],
            ScrollResizeInput.shouldResize(triggerActive: true,
              vertical: scroll.scrollingDeltaY, horizontal: scroll.scrollingDeltaX,
              hasBlockingShortcut: false) else { return }
      let delta = ScrollResizeInput.steps(vertical: scroll.scrollingDeltaY,
        precise: scroll.hasPreciseScrollingDeltas,
        directionInvertedFromDevice: scroll.isDirectionInvertedFromDevice,
        inverted: PreferencesManager.loadBool(for: .invertScrollResize))
      if MouseTracker.shared.resizeWithScroll(at: event.location, delta: delta) {
        scrolling = true
        event.cancel()
      }
      return
    }
    let button: CGMouseButton
    let action: MouseAction
    let downType: CGEventType
    let upType: CGEventType
    let dragType: CGEventType
    switch event.type {
    case .leftMouseDown, .leftMouseUp, .leftMouseDragged:
      button = .left; action = .move
      downType = .leftMouseDown; upType = .leftMouseUp; dragType = .leftMouseDragged
    case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
      button = .right; action = .resize
      downType = .rightMouseDown; upType = .rightMouseUp; dragType = .rightMouseDragged
    default: return
    }
    if isFinishing {
      if event.type == upType && (pendingButton == button || activeButton == button) {
        if activeButton == nil { postSwiftShiftReplay(event) }
        isFinishing = false
        pendingButton = nil
        activeButton = nil
        event.cancel()
      } else if activeButton == button && event.type == dragType { event.cancel() }
      return
    }
    if event.type == downType {
      guard activeButton == nil && pendingButton == nil &&
            !WindowManager.isIgnoredApp(at: event.location) else { return }
      // A wheel resize can still be active (or its idle timer may have just
      // ended). Finish it before starting a click drag, without releasing the
      // side-button trigger.
      if scrolling {
        if MouseTracker.shared.isScrollResizing { MouseTracker.shared.stopTracking(for: .resize) }
        scrolling = false
      }
      down = event.copy()
      pendingButton = button
      event.cancel()
    } else if event.type == dragType {
      if activeButton == button {
        MouseTracker.shared.queueExternalMouseUpdate(withMouseLocation: event.location,
          timestamp: ProcessInfo.processInfo.systemUptime)
        event.cancel()
      } else if pendingButton == button, let down {
        guard hypot(event.location.x - down.location.x,
                    event.location.y - down.location.y) > swiftShiftClickDragThreshold else {
          event.cancel(); return
        }
        if MouseTracker.shared.startTrackingForExternalMouseUpdates(for: action,
             initialMouseLocation: down.location) {
          activeAction = action
          activeButton = button
          self.down = nil
          pendingButton = nil
          MouseTracker.shared.queueExternalMouseUpdate(withMouseLocation: event.location,
            timestamp: ProcessInfo.processInfo.systemUptime)
          event.cancel()
        } else {
          postSwiftShiftReplay(down)
          self.down = nil
          pendingButton = nil
        }
      }
    } else if event.type == upType {
      if activeButton == button {
        MouseTracker.shared.stopTracking(for: action)
        activeAction = nil
        activeButton = nil
        event.cancel()
      } else if pendingButton == button, let down {
        postSwiftShiftReplay(down)
        postSwiftShiftReplay(event)
        self.down = nil
        pendingButton = nil
        event.cancel()
      }
    }
  }

  private func finishHeldGesture() {
    isHeld = false
    if let action = activeAction { MouseTracker.shared.stopTracking(for: action) }
    activeAction = nil
    if scrolling && MouseTracker.shared.isScrollResizing { MouseTracker.shared.stopTracking(for: .resize) }
    scrolling = false
    if let down { postSwiftShiftReplay(down) }
    down = nil
    isFinishing = pendingButton != nil || activeButton != nil
    pendingButton = nil
  }
}
