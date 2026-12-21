import SwiftUI
import AppKit

final class FnShortcutRecorderControl: NSButton {
  var onShortcutChange: ((KeyboardShortcut?) -> Void)?
  var shortcut: KeyboardShortcut? {
    didSet {
      if !isRecordingShortcut {
        updateTitle()
      }
    }
  }

  private var isRecordingShortcut = false
  private var recordedModifierFlags: NSEvent.ModifierFlags = []
  private var recordedModifierKeyCodes = Set<UInt16>()

  override var acceptsFirstResponder: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    configure()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    configure()
  }

  override func performClick(_ sender: Any?) {
    beginRecording()
  }

  override func mouseDown(with event: NSEvent) {
    beginRecording()
  }

  override func keyDown(with event: NSEvent) {
    guard isRecordingShortcut else {
      super.keyDown(with: event)
      return
    }

    let modifierFlags = event.modifierFlags.swiftShiftShortcutFlags

    if modifierFlags.isEmpty && event.keyCode == 53 {
      cancelRecording()
      return
    }

    if modifierFlags.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {
      finishRecording(with: nil)
      return
    }

    if modifierFlags.isEmpty && !KeyboardShortcut.canUseWithoutModifiers(keyCode: event.keyCode) {
      NSSound.beep()
      return
    }

    finishRecording(with: KeyboardShortcut(
      keyCode: event.keyCode,
      modifierFlags: modifierFlags,
      characters: event.characters,
      charactersIgnoringModifiers: event.charactersIgnoringModifiers
    ))
  }

  override func flagsChanged(with event: NSEvent) {
    guard isRecordingShortcut else {
      super.flagsChanged(with: event)
      return
    }

    updateRecordedModifierKeys(with: event)

    if recordedModifierKeyCodes.isEmpty {
      if !recordedModifierFlags.isEmpty {
        finishRecording(with: KeyboardShortcut(keyCode: nil, modifierFlags: recordedModifierFlags))
      }
      return
    }

    let modifierFlags = event.modifierFlags.swiftShiftShortcutFlags
    recordedModifierFlags.formUnion(modifierFlags)
    title = KeyboardShortcut(keyCode: nil, modifierFlags: recordedModifierFlags).displayString
  }

  private func updateRecordedModifierKeys(with event: NSEvent) {
    if event.modifierFlags.swiftShiftShortcutFlags.contains(modifierFlag(for: event.keyCode)) {
      recordedModifierKeyCodes.insert(event.keyCode)
    } else {
      recordedModifierKeyCodes.remove(event.keyCode)
    }
  }

  private func modifierFlag(for keyCode: UInt16) -> NSEvent.ModifierFlags {
    switch keyCode {
    case 54, 55: return .command
    case 56, 60: return .shift
    case 58, 61: return .option
    case 59, 62: return .control
    case 63: return .function
    default: return []
    }
  }

  override func resignFirstResponder() -> Bool {
    if isRecordingShortcut {
      cancelRecording()
    }
    return super.resignFirstResponder()
  }

  private func configure() {
    setButtonType(.momentaryPushIn)
    bezelStyle = .rounded
    controlSize = .small
    font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    focusRingType = .default
    lineBreakMode = .byTruncatingTail
    alignment = .center
    updateTitle()
  }

  private func beginRecording() {
    isRecordingShortcut = true
    recordedModifierFlags = []
    recordedModifierKeyCodes = []
    title = "Press shortcut"
    state = .on
    window?.makeFirstResponder(self)
    needsDisplay = true
  }

  private func cancelRecording() {
    isRecordingShortcut = false
    recordedModifierFlags = []
    recordedModifierKeyCodes = []
    state = .off
    updateTitle()
  }

  private func finishRecording(with newShortcut: KeyboardShortcut?) {
    isRecordingShortcut = false
    recordedModifierFlags = []
    recordedModifierKeyCodes = []
    state = .off
    shortcut = newShortcut
    onShortcutChange?(newShortcut)
    window?.makeFirstResponder(nil)
  }

  private func updateTitle() {
    title = shortcut?.displayString ?? "Record Shortcut"
  }
}

struct ShortcutRecorderView: NSViewRepresentable {
  @Binding var shortcut: KeyboardShortcut?

  func makeNSView(context: Context) -> FnShortcutRecorderControl {
    let recorder = FnShortcutRecorderControl()
    recorder.onShortcutChange = { newShortcut in
      context.coordinator.parent.shortcut = newShortcut
    }
    return recorder
  }

  func updateNSView(_ nsView: FnShortcutRecorderControl, context: Context) {
    nsView.shortcut = shortcut
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }

  class Coordinator {
    var parent: ShortcutRecorderView

    init(_ parent: ShortcutRecorderView) {
      self.parent = parent
    }
  }
}

struct ShortcutFnWarningView: View {
  let onDismiss: () -> Void
  private let keyboardSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.yellow)
        .padding(.top, 1)

      Button {
        NSWorkspace.shared.open(keyboardSettingsURL)
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text("Disable the fn key Emoji & Symbols shortcut in System Settings → Keyboard for more reliable shortcuts.")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

          Text("Open Keyboard Settings")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Open Keyboard settings")

      Spacer(minLength: 0)

      Button(action: onDismiss) {
        Image(systemName: "xmark")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.tertiary)
          .frame(width: 16, height: 16)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Dismiss")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }
}

private struct TriggerToggleButton: View {
  let title: String
  let icon: String
  let isOn: Bool
  let canTurnOff: Bool
  let isFlashingError: Bool
  let onToggle: (Bool) -> Void

  var body: some View {
    Button {
      if isOn && !canTurnOff { return }
      onToggle(!isOn)
    } label: {
      HStack(spacing: 4) {
        Image(systemName: icon)
          .font(.system(size: 10))
        Text(title)
          .font(.system(size: 10, weight: isOn ? .semibold : .regular))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 6)
      .background(
        Capsule()
          .fill(triggerBackgroundColor)
      )
      .clipShape(Capsule())
    }
    .buttonStyle(.plain)
    .foregroundStyle(isFlashingError ? .red : (isOn ? .teal : .secondary))
    .animation(.easeInOut(duration: 0.18), value: isFlashingError)
    .help(isOn && !canTurnOff ? "At least one trigger is required" : "")
  }

  private var triggerBackgroundColor: Color {
    if isFlashingError {
      return .red.opacity(0.28)
    }

    return isOn ? Color.teal.opacity(0.2) : Color.primary.opacity(0.05)
  }
}

private enum TriggerKind {
  case keyboard
  case mouse
}

struct ShortcutCard<Content: View>: View {
  var verticalPadding: CGFloat = 10
  @ViewBuilder let content: Content

  var body: some View {
    content
      .padding(.horizontal, 10)
      .padding(.vertical, verticalPadding)
      .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color.primary.opacity(0.08), lineWidth: 1)
      )
  }
}

struct ShortcutView: View {
  @State private var shortcut: UserShortcut
  @AppStorage(PreferenceKey.allowStagedResizeChord.rawValue) private var allowStagedResizeChord = false
  @State private var keyboardTriggerErrorPulse = false
  @State private var mouseTriggerErrorPulse = false
  @State private var errorToastVisible = false
  @State private var errorToastMessage = ""
  let onShortcutChanged: () -> Void

  init(type: ShortcutType, onShortcutChanged: @escaping () -> Void = {}) {
    let loaded = ShortcutsManager.shared.load(for: type) ?? UserShortcut(type: type, mouseButton: .none)
    self.shortcut = loaded
    self.onShortcutChanged = onShortcutChanged
  }

  var body: some View {
    ShortcutCard {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Image(systemName: actionIcon())
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.tint)
            .frame(width: 22)
            .accessibilityHidden(true)

          Text(shortcut.type.rawValue)
            .font(.system(size: 15, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
        }

        VStack(spacing: 6) {
          keyboardRow
          mouseRow
        }

        if shortcut.keyboardEnabled && shortcut.mouseEnabled {
          independentTriggersRow
        }

        if shortcut.keyboardEnabled && shortcut.independentTriggers {
          keyboardClickRow
        }

        if shortcut.type == .resize {
          stagedResizeChordRow
        }

        if errorToastVisible {
          errorToast
            .transition(.opacity.combined(with: .scale(scale: 0.98)))
        }
      }
    }
    .onAppear {
      loadShortcutFromStorage()
    }
    .onReceive(NotificationCenter.default.publisher(for: .shortcutsDidChange)) { _ in
      loadShortcutFromStorage()
    }
  }

  private var keyboardRow: some View {
    LazyVGrid(columns: shortcutRowColumns, spacing: 0) {
      TriggerToggleButton(
        title: "Keyboard",
        icon: "keyboard",
        isOn: shortcut.keyboardEnabled,
        canTurnOff: shortcut.mouseEnabled,
        isFlashingError: keyboardTriggerErrorPulse,
        onToggle: setKeyboardEnabled
      )

      HStack(spacing: 4) {
        ShortcutRecorderView(shortcut: $shortcut.keyboardShortcut)
          .frame(maxWidth: .infinity)
          .onChange(of: shortcut.keyboardShortcut) { newValue in
            shortcut.shortcut = newValue?.shortcutRecorderShortcut
            saveShortcut()
          }
          .disabled(!shortcut.keyboardEnabled)

        Button {
          shortcut.shortcut = nil
          shortcut.keyboardShortcut = nil
          saveShortcut()
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .disabled(!shortcut.keyboardEnabled)
      }
      .opacity(shortcut.keyboardEnabled ? 1 : 0.25)
      .animation(.easeInOut(duration: 0.18), value: shortcut.keyboardEnabled)
    }
    .animation(.easeInOut(duration: 0.18), value: shortcut.keyboardEnabled)
  }

  private var mouseRow: some View {
    LazyVGrid(columns: shortcutRowColumns, spacing: 0) {
      TriggerToggleButton(
        title: "Mouse",
        icon: "computermouse",
        isOn: shortcut.mouseEnabled,
        canTurnOff: shortcut.keyboardEnabled,
        isFlashingError: mouseTriggerErrorPulse,
        onToggle: setMouseEnabled
      )

      mouseButtonPicker
        .disabled(!shortcut.mouseEnabled)
        .opacity(shortcut.mouseEnabled ? 1 : 0.25)
        .animation(.easeInOut(duration: 0.18), value: shortcut.mouseEnabled)
    }
    .animation(.easeInOut(duration: 0.18), value: shortcut.mouseEnabled)
  }

  private var shortcutRowColumns: [GridItem] {
    [
      GridItem(.flexible(), spacing: 8),
      GridItem(.flexible(), spacing: 0)
    ]
  }

  private var stagedResizeChordRow: some View {
    let isAvailable = shortcut.mouseCanTriggerIndependently && shortcut.mouseButton == .middleRight
    return HStack(spacing: 8) {
      Image(systemName: "button.programmable")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 1) {
        Text("Middle, then Right")
          .font(.system(size: 11, weight: .medium))
        Text("Hold Right while moving with Middle to resize")
          .font(.system(size: 9))
          .foregroundStyle(.tertiary)
      }
      Spacer()
      Toggle("", isOn: $allowStagedResizeChord)
        .toggleStyle(.switch)
        .controlSize(.mini)
        .labelsHidden()
        .disabled(!isAvailable)
    }
    .opacity(isAvailable ? 1 : 0.35)
  }

  private var independentTriggersRow: some View {
    HStack(spacing: 8) {
      Image(systemName: "arrow.triangle.branch")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 1) {
        Text("Independent triggers")
          .font(.system(size: 11, weight: .medium))
        Text("Keyboard or mouse can activate \(shortcut.type.rawValue.lowercased())")
          .font(.system(size: 9))
          .foregroundStyle(.tertiary)
      }
      Spacer()
      Toggle("", isOn: Binding(
        get: { shortcut.independentTriggers },
        set: setIndependentTriggers
      ))
        .toggleStyle(.switch)
        .controlSize(.mini)
        .labelsHidden()
    }
  }

  private var keyboardClickRow: some View {
    LazyVGrid(columns: shortcutRowColumns, spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "cursorarrow.click")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
        Text("Keyboard click")
          .font(.system(size: 11, weight: .medium))
      }

      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 4),
        spacing: 3
      ) {
        ForEach([MouseButton.none, .left, .middle, .right], id: \.self) { button in
          let selected = shortcut.keyboardMouseButton == button
          Button {
            shortcut.keyboardMouseButton = button
            saveShortcut()
          } label: {
            Text(keyboardClickTitle(button))
              .font(.system(size: 8, weight: selected ? .semibold : .regular))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 6)
              .background(Capsule().fill(selected ? Color.teal.opacity(0.2) : Color.primary.opacity(0.05)))
              .clipShape(Capsule())
          }
          .buttonStyle(.plain)
          .foregroundStyle(selected ? .teal : .secondary)
          .accessibilityLabel("\(keyboardClickTitle(button)) for keyboard shortcut")
          .accessibilityValue(selected ? "Selected" : "Not selected")
        }
      }
    }
  }

  private var errorToast: some View {
    HStack(spacing: 6) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 10, weight: .semibold))
      Text(errorToastMessage)
        .font(.system(size: 10, weight: .medium))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .foregroundStyle(.red)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  private var mouseButtonPicker: some View {
    LazyVGrid(
      columns: [
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4)
      ],
      spacing: 4
    ) {
      ForEach([MouseButton.left, .middle, .right], id: \.self) { mouseButton in
        let selected = isMouseButtonSelected(mouseButton)
        Button {
          setMouseButton(nextMouseButton(tapping: mouseButton))
        } label: {
          Image(systemName: clickIcon(mouseButton))
            .font(.system(size: 11, weight: selected ? .semibold : .regular))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 7)
          .background(
            Capsule()
              .fill(selected ? Color.teal.opacity(0.2) : Color.primary.opacity(0.05))
          )
          .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .foregroundStyle(selected ? .teal : .secondary)
        .accessibilityLabel("\(mouseButton.rawValue) mouse button")
        .accessibilityValue(selected ? "On" : "Off")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(mouseButton.rawValue)
      }
    }
  }

  private func isMouseButtonSelected(_ mouseButton: MouseButton) -> Bool {
    shortcut.mouseButton.buttons.contains(mouseButton)
  }

  private func nextMouseButton(tapping tapped: MouseButton) -> MouseButton {
    var buttons = shortcut.mouseButton.buttons
    if buttons.contains(tapped) { buttons.remove(tapped) } else { buttons.insert(tapped) }
    // Combinations without a trigger (e.g. left + middle) collapse to the tapped button alone.
    return MouseButton(buttons: buttons) ?? tapped
  }

  private func setMouseButton(_ next: MouseButton) {
    if !shortcut.keyboardEnabled || shortcut.independentTriggers {
      guard next.canTriggerWithoutKeyboard else {
        showTriggerError("Mouse-only shortcuts need the middle button or a two-button combination", on: .mouse)
        return
      }
      guard !hasOtherMouseOnlyAction(using: next) else {
        showTriggerConflict(on: .mouse)
        return
      }

      shortcut.mouseEnabled = true
      shortcut.mouseButton = next
      saveShortcut()
      return
    }

    shortcut.mouseEnabled = (next != .none)
    shortcut.mouseButton = next
    saveShortcut()
  }

  private func setKeyboardEnabled(_ enabled: Bool) {
    guard enabled || shortcut.mouseEnabled else { return }

    let mouseOnlyButton: MouseButton = shortcut.mouseButton.canTriggerWithoutKeyboard ? shortcut.mouseButton : .both
    if !enabled && shortcut.mouseEnabled && hasOtherMouseOnlyAction(using: mouseOnlyButton) {
      showTriggerConflict(on: .keyboard)
      return
    }

    shortcut.keyboardEnabled = enabled
    if !enabled {
      shortcut.mouseEnabled = true
      shortcut.mouseButton = mouseOnlyButton
    } else if shortcut.mouseEnabled && shortcut.mouseButton == .none {
      shortcut.mouseButton = .left
    }

    saveShortcut()
  }

  private func setMouseEnabled(_ enabled: Bool) {
    guard enabled || shortcut.keyboardEnabled else { return }

    let mouseOnlyButton: MouseButton = shortcut.mouseButton.canTriggerWithoutKeyboard ? shortcut.mouseButton : .both
    if enabled && (!shortcut.keyboardEnabled || shortcut.independentTriggers) && hasOtherMouseOnlyAction(using: mouseOnlyButton) {
      showTriggerConflict(on: .mouse)
      return
    }

    shortcut.mouseEnabled = enabled
    if enabled {
      if shortcut.keyboardEnabled && !shortcut.independentTriggers {
        if shortcut.mouseButton == .none {
          shortcut.mouseButton = .left
        }
      } else {
        shortcut.mouseButton = mouseOnlyButton
      }
    } else {
      shortcut.mouseButton = .none
    }

    saveShortcut()
  }

  private func setIndependentTriggers(_ enabled: Bool) {
    if enabled && shortcut.mouseEnabled {
      guard shortcut.mouseButton.canTriggerWithoutKeyboard else {
        showTriggerError("Independent mouse triggers need the middle button or a two-button combination", on: .mouse)
        return
      }
      guard !hasOtherMouseOnlyAction(using: shortcut.mouseButton) else {
        showTriggerConflict(on: .mouse)
        return
      }
    }
    shortcut.independentTriggers = enabled
    saveShortcut()
  }

  private func showTriggerConflict(on trigger: TriggerKind) {
    showTriggerError("You cannot use the same trigger for both actions", on: trigger)
  }

  private func showTriggerError(_ message: String, on trigger: TriggerKind) {
    errorToastMessage = message

    withAnimation(.easeIn(duration: 0.08)) {
      errorToastVisible = true
      switch trigger {
      case .keyboard:
        keyboardTriggerErrorPulse = true
      case .mouse:
        mouseTriggerErrorPulse = true
      }
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
      withAnimation(.easeOut(duration: 0.45)) {
        keyboardTriggerErrorPulse = false
        mouseTriggerErrorPulse = false
      }
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
      withAnimation(.easeOut(duration: 0.2)) {
        errorToastVisible = false
      }
    }
  }

  private func hasOtherMouseOnlyAction(using button: MouseButton) -> Bool {
    ShortcutType.allCases.contains { type in
      guard type != shortcut.type, let other = ShortcutsManager.shared.load(for: type) else { return false }
      return other.mouseCanTriggerIndependently && other.mouseButton == button
    }
  }

  private func saveShortcut() {
    ShortcutsManager.shared.save(shortcut)
    onShortcutChanged()
  }

  private func loadShortcutFromStorage() {
    let loaded = ShortcutsManager.shared.load(for: shortcut.type) ?? UserShortcut(type: shortcut.type, mouseButton: .none)
    self.shortcut = loaded
  }

  private func actionIcon() -> String {
    switch shortcut.type {
    case .move: return "arrow.up.and.down.and.arrow.left.and.right"
    case .resize: return "arrow.up.left.and.arrow.down.right"
    }
  }

  private func clickIcon(_ clickType: MouseButton) -> String {
    switch clickType {
    case .left: return "capsule.lefthalf.filled"
    case .right: return "capsule.righthalf.filled"
    case .both: return "capsule.fill"
    case .middle: return "circle.fill"
    case .middleRight: return "circle.fill"
    case .none: return ""
    }
  }

  private func keyboardClickTitle(_ button: MouseButton) -> String {
    switch button {
    case .none: return "None"
    case .left: return "Left"
    case .middle: return "Middle"
    case .right: return "Right"
    case .both: return "L+R"
    case .middleRight: return "M+R"
    }
  }
}

struct ScrollResizeShortcutView: View {
  @State private var configuration = ShortcutsManager.shared.loadScrollResizeConfiguration()
  @State private var keyboardTriggerErrorPulse = false
  @State private var mouseTriggerErrorPulse = false
  @State private var errorToastVisible = false
  @State private var errorToastMessage = ""
  @AppStorage(PreferenceKey.invertScrollResize.rawValue) private var invertScrollDirection = false
  let onShortcutChanged: () -> Void

  init(onShortcutChanged: @escaping () -> Void = {}) {
    self.onShortcutChanged = onShortcutChanged
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(.tint)
          .frame(width: 22)
        Text("Scroll Resize")
          .font(.system(size: 15, weight: .semibold))
      }

      VStack(spacing: 6) {
        keyboardRow
        mouseRow
      }

      if configuration.keyboardEnabled && configuration.mouseEnabled {
        independentTriggersRow
      }

      if configuration.keyboardEnabled && configuration.independentTriggers {
        keyboardClickRow
      }

      HStack(spacing: 8) {
        Image(systemName: "arrow.up.arrow.down")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .frame(width: 18)
        VStack(alignment: .leading, spacing: 1) {
          Text("Invert scroll direction")
            .font(.system(size: 11, weight: .medium))
          Text(invertScrollDirection ? "Scroll down to grow" : "Scroll up to grow")
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
        }
        Spacer()
        Toggle("", isOn: $invertScrollDirection)
          .toggleStyle(.switch)
          .controlSize(.mini)
          .labelsHidden()
      }
      .padding(.top, 2)

      if errorToastVisible {
        errorToast
          .transition(.opacity.combined(with: .scale(scale: 0.98)))
      }
    }
    .padding(10)
    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
    )
    .onAppear { loadConfiguration() }
    .onReceive(NotificationCenter.default.publisher(for: .shortcutsDidChange)) { _ in
      loadConfiguration()
    }
  }

  private var keyboardRow: some View {
    LazyVGrid(columns: rowColumns, spacing: 0) {
      TriggerToggleButton(
        title: "Keyboard",
        icon: "keyboard",
        isOn: configuration.keyboardEnabled,
        canTurnOff: configuration.mouseEnabled,
        isFlashingError: keyboardTriggerErrorPulse,
        onToggle: setKeyboardEnabled
      )

      HStack(spacing: 4) {
        ShortcutRecorderView(shortcut: $configuration.keyboardShortcut)
          .frame(maxWidth: .infinity)
          .onChange(of: configuration.keyboardShortcut) { _ in saveConfiguration() }
          .disabled(!configuration.keyboardEnabled)

        Button {
          configuration.keyboardShortcut = nil
          saveConfiguration()
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .disabled(!configuration.keyboardEnabled)
      }
      .opacity(configuration.keyboardEnabled ? 1 : 0.25)
    }
  }

  private var mouseRow: some View {
    LazyVGrid(columns: rowColumns, spacing: 0) {
      TriggerToggleButton(
        title: "Mouse",
        icon: "computermouse",
        isOn: configuration.mouseEnabled,
        canTurnOff: configuration.keyboardEnabled,
        isFlashingError: mouseTriggerErrorPulse,
        onToggle: setMouseEnabled
      )

      LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 4) {
        ForEach([MouseButton.middle, .right], id: \.self) { button in
          let selected = configuration.mouseButton.buttons.contains(button)
          Button {
            toggleMouseButton(button)
          } label: {
            HStack(spacing: 4) {
              Image(systemName: button == .middle ? "circle.fill" : "capsule.righthalf.filled")
                .font(.system(size: 11, weight: selected ? .semibold : .regular))
              Text(button == .middle ? "Middle" : "Right")
                .font(.system(size: 9, weight: selected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(Capsule().fill(selected ? Color.teal.opacity(0.2) : Color.primary.opacity(0.05)))
            .clipShape(Capsule())
          }
          .buttonStyle(.plain)
          .foregroundStyle(selected ? .teal : .secondary)
          .accessibilityLabel("\(button.rawValue) mouse button")
          .accessibilityValue(selected ? "On" : "Off")
        }
      }
      .disabled(!configuration.mouseEnabled)
      .opacity(configuration.mouseEnabled ? 1 : 0.25)
    }
  }

  private var rowColumns: [GridItem] {
    [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 0)]
  }

  private var independentTriggersRow: some View {
    HStack(spacing: 8) {
      Image(systemName: "arrow.triangle.branch")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 1) {
        Text("Independent triggers")
          .font(.system(size: 11, weight: .medium))
        Text("Keyboard or mouse can activate scroll resize")
          .font(.system(size: 9))
          .foregroundStyle(.tertiary)
      }
      Spacer()
      Toggle("", isOn: Binding(
        get: { configuration.independentTriggers },
        set: { enabled in
          configuration.independentTriggers = enabled
          saveConfiguration()
        }
      ))
        .toggleStyle(.switch)
        .controlSize(.mini)
        .labelsHidden()
    }
  }

  private var keyboardClickRow: some View {
    LazyVGrid(columns: rowColumns, spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "cursorarrow.click")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
        Text("Keyboard click")
          .font(.system(size: 11, weight: .medium))
      }

      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 4),
        spacing: 3
      ) {
        ForEach([MouseButton.none, .left, .middle, .right], id: \.self) { button in
          let selected = configuration.keyboardMouseButton == button
          Button {
            configuration.keyboardMouseButton = button
            saveConfiguration()
          } label: {
            Text(keyboardClickTitle(button))
              .font(.system(size: 8, weight: selected ? .semibold : .regular))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 6)
              .background(Capsule().fill(selected ? Color.teal.opacity(0.2) : Color.primary.opacity(0.05)))
              .clipShape(Capsule())
          }
          .buttonStyle(.plain)
          .foregroundStyle(selected ? .teal : .secondary)
          .accessibilityLabel("\(keyboardClickTitle(button)) for keyboard shortcut")
          .accessibilityValue(selected ? "Selected" : "Not selected")
        }
      }
    }
  }

  private var errorToast: some View {
    HStack(spacing: 6) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 10, weight: .semibold))
      Text(errorToastMessage)
        .font(.system(size: 10, weight: .medium))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .foregroundStyle(.red)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  private func setKeyboardEnabled(_ enabled: Bool) {
    guard enabled || configuration.mouseEnabled else { return }
    configuration.keyboardEnabled = enabled
    if enabled && configuration.keyboardShortcut == nil {
      configuration.keyboardShortcut = KeyboardShortcut(keyCode: nil, modifierFlags: [.option])
    }
    saveConfiguration()
  }

  private func setMouseEnabled(_ enabled: Bool) {
    guard enabled || configuration.keyboardEnabled else { return }
    if enabled && configuration.mouseButton == .none {
      configuration.mouseButton = .middle
    }
    configuration.mouseEnabled = enabled
    if !enabled { configuration.mouseButton = .none }
    saveConfiguration()
  }

  private func toggleMouseButton(_ button: MouseButton) {
    var buttons = configuration.mouseButton.buttons
    if buttons.contains(button) { buttons.remove(button) } else { buttons.insert(button) }
    let next = MouseButton(buttons: buttons) ?? button
    guard next != .none || configuration.keyboardEnabled else { return }
    configuration.mouseButton = next
    configuration.mouseEnabled = next != .none
    saveConfiguration()
  }

  private func keyboardClickTitle(_ button: MouseButton) -> String {
    switch button {
    case .none: return "None"
    case .left: return "Left"
    case .middle: return "Middle"
    case .right: return "Right"
    case .both: return "L+R"
    case .middleRight: return "M+R"
    }
  }

  private func showTriggerError(_ message: String, on trigger: TriggerKind) {
    errorToastMessage = message
    withAnimation(.easeIn(duration: 0.08)) {
      errorToastVisible = true
      keyboardTriggerErrorPulse = trigger == .keyboard
      mouseTriggerErrorPulse = trigger == .mouse
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
      withAnimation(.easeOut(duration: 0.45)) {
        keyboardTriggerErrorPulse = false
        mouseTriggerErrorPulse = false
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
      withAnimation(.easeOut(duration: 0.2)) { errorToastVisible = false }
    }
  }

  private func saveConfiguration() {
    ShortcutsManager.shared.saveScrollResizeConfiguration(configuration)
    onShortcutChanged()
  }

  private func loadConfiguration() {
    configuration = ShortcutsManager.shared.loadScrollResizeConfiguration()
  }
}

#Preview {
  VStack {
    ShortcutView(type: .move)
    ShortcutView(type: .resize)
    ScrollResizeShortcutView()
  }.frame(width: MAIN_WINDOW_WIDTH).padding()
}
