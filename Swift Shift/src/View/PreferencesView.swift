import SwiftUI
import LaunchAtLogin

struct PreferenceToggle: View {
  @Binding var isOn: Bool
  let title: String
  let subtitle: String
  let icon: String

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: icon)
        .font(.system(size: 13))
        .foregroundStyle(.tint)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
          .font(.system(size: 12, weight: .medium))
        Text(subtitle)
          .font(.system(size: 10))
          .foregroundStyle(.tertiary)
          .lineLimit(1)
      }
      Spacer()
      Toggle("", isOn: $isOn)
        .toggleStyle(.switch)
        .controlSize(.mini)
        .labelsHidden()
    }
    .frame(minHeight: 32)
  }
}

struct PreferencesView: View {
  @AppStorage(PreferenceKey.showMenuBarIcon.rawValue) private var showMenuBarIcon = true
  @AppStorage(PreferenceKey.focusOnApp.rawValue) private var focusOnApp = true
  @AppStorage(PreferenceKey.useQuadrants.rawValue) private var useQuadrants = false
  @AppStorage(PreferenceKey.snapToWindows.rawValue) private var snapToWindows = true
  @AppStorage(PreferenceKey.tileAtScreenEdges.rawValue) private var tileAtScreenEdges = true
  @AppStorage(PreferenceKey.trackpadGesturesEnabled.rawValue) private var trackpadGesturesEnabled = false

  @AppStorage(PreferenceKey.sideButtonMode.rawValue) private var sideButtonMode = 0
  @State private var sideButtonDetectionStatus = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: "play.circle")
          .font(.system(size: 13))
          .foregroundStyle(.tint)
          .frame(width: 18)
        Text("Launch at login")
          .font(.system(size: 12, weight: .medium))
        Spacer()
        LaunchAtLogin.Toggle { EmptyView() }
          .toggleStyle(.switch)
          .controlSize(.mini)
          .labelsHidden()
      }
      .frame(minHeight: 32)

      PreferenceToggle(
        isOn: $showMenuBarIcon,
        title: "Show menu bar icon",
        subtitle: "Reopen app to re-enable",
        icon: "menubar.rectangle"
      )

      PreferenceToggle(
        isOn: $focusOnApp,
        title: "Focus on window",
        subtitle: "Target window gains focus",
        icon: "macwindow"
      )

      PreferenceToggle(
        isOn: $useQuadrants,
        title: "Use quadrants",
        subtitle: "Resize from nearest edge/corner",
        icon: "rectangle.split.2x2"
      )

      PreferenceToggle(
        isOn: $snapToWindows,
        title: "Snap to nearby windows",
        subtitle: "Add resistance near window edges",
        icon: "macwindow.on.rectangle"
      )

      PreferenceToggle(
        isOn: $tileAtScreenEdges,
        title: "Tile at screen edges",
        subtitle: "Preview and tile windows while moving",
        icon: "rectangle.split.2x1"
      )

      HStack {
        Image(systemName: "computermouse")
          .font(.system(size: 13))
          .foregroundStyle(.tint)
          .frame(width: 18)
        VStack(alignment: .leading, spacing: 1) {
          Text("Hold side button")
            .font(.system(size: 12, weight: .medium))
          Text("Left drag moves; right drag and scroll resize")
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
        }
        Spacer()
        Picker("Side button", selection: $sideButtonMode) {
          Text("Off").tag(0)
          Text("Logi Ctrl shortcut").tag(-1)
          Text("Mouse 4").tag(3)
          Text("Mouse 5").tag(4)
          Text("Mouse 6").tag(5)
          Text("Mouse 7").tag(6)
          if sideButtonMode > 6 { Text("Mouse \(sideButtonMode + 1)").tag(sideButtonMode) }
        }
        .labelsHidden()
        .frame(width: 145)
      }
      .onChange(of: sideButtonMode) { _ in
        SideButtonModeManager.shared.updateSubscription()
      }

      HStack {
        Button("Detect side button") {
          sideButtonDetectionStatus = "Press and release the side button now…"
          SideButtonModeManager.shared.beginDetection()
        }
        .controlSize(.small)
        if !sideButtonDetectionStatus.isEmpty {
          Text(sideButtonDetectionStatus)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: SideButtonModeManager.detectionNotification)) { note in
        sideButtonDetectionStatus = note.userInfo?["status"] as? String ?? ""
      }

      PreferenceToggle(
        isOn: $trackpadGesturesEnabled,
        title: "Three-finger trackpad gestures",
        subtitle: "Drag to move; force-click and hold to resize",
        icon: "hand.raised.fingers.spread"
      )
      .onChange(of: trackpadGesturesEnabled) { _ in
        TrackpadGestureManager.shared.updateEnabledState()
      }

    }
  }
}

#Preview {
  PreferencesView().padding().frame(width: 300)
}
