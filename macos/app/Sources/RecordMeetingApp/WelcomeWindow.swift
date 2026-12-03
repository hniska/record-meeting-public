import AppKit
import RecordMeetingCore
import SwiftUI

/// A small window that shows where RecordMeeting is: in the menu bar.
///
/// The app has no Dock icon and no main window (`LSUIElement`), so starting it
/// seems to do nothing, and new users think it failed. This window appears on
/// the first launch (`WelcomePreferences`), when the user opens the app again
/// while it runs (the usual reaction when nothing seems to happen), and from
/// Help › Where Is RecordMeeting?.
@MainActor
enum WelcomeWindow {
  private static var window: NSWindow?
  private static var observer: NSObjectProtocol?

  static func showIfFirstLaunch() {
    let hasRecordings = !MeetingLibrary.list(in: Constants.recordingsDirectory, max: 1).isEmpty
    if WelcomePreferences.decideAtLaunch(hasRecordings: hasRecordings) {
      show()
    }
  }

  static func show() {
    if let existing = window {
      existing.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }
    let host = NSHostingController(rootView: WelcomeView(
      hasNotch: (NSScreen.main?.safeAreaInsets.top ?? 0) > 0,
      onOpenRecordings: {
        AppState.shared?.openMeeting()
        window?.close()
      },
      onClose: { window?.close() }))
    // Sized here, not by SwiftUI; see `SettingsWindow`.
    host.sizingOptions = []
    let win = NSWindow(contentViewController: host)
    win.title = "Welcome to RecordMeeting"
    win.styleMask = [.titled, .closable]
    win.isReleasedWhenClosed = false
    win.setContentSize(NSSize(width: 520, height: 520))
    win.center()
    window = win
    observer = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: win, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        window = nil
        if let token = observer { NotificationCenter.default.removeObserver(token) }
        observer = nil
      }
    }
    // An accessory app is not activated by its launch, so without this the
    // window opens behind whatever the user is in, which defeats the purpose.
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}

private struct WelcomeView: View {
  let hasNotch: Bool
  let onOpenRecordings: () -> Void
  let onClose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("RecordMeeting is running")
        .font(.title2.weight(.semibold))
      Text("RecordMeeting has no window and no Dock icon. It lives in the menu bar, "
           + "at the top right of your screen. Click its icon to start a recording.")
        .fixedSize(horizontal: false, vertical: true)

      MenuBarPicture()

      Label {
        Text("Or press **⌃⌥⌘R** in any app to start and stop a recording.")
      } icon: {
        Image(systemName: "keyboard")
      }

      if hasNotch {
        Label {
          Text("Can’t see the icon? On a Mac with a camera notch, a full menu bar hides "
               + "icons behind the notch. Quit a menu bar app you do not need, or hold ⌘ "
               + "and drag icons to make room.")
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "exclamationmark.circle")
        }
        .foregroundColor(.secondary)
      }

      Text("To see this window again, open RecordMeeting again.")
        .font(.caption)
        .foregroundColor(.secondary)

      Spacer(minLength: 0)
      HStack {
        Spacer()
        Button("Open Recordings", action: onOpenRecordings)
        Button("Got It", action: onClose)
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

/// A drawing of the top right of the screen: a few menu bar icons, the
/// RecordMeeting icon marked, and the menu it opens. Drawn from the same
/// symbol as the real icon (`record.circle`, see `MenuBarLabel`), so the two
/// look alike.
private struct MenuBarPicture: View {
  var body: some View {
    VStack(alignment: .trailing, spacing: 0) {
      HStack(spacing: 14) {
        Image(systemName: "wifi")
        Image(systemName: "battery.75percent")
        Image(systemName: "record.circle")
          .font(.system(size: 15, weight: .semibold))
          .padding(5)
          .background(Circle().fill(Color.accentColor.opacity(0.25)))
          .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
          .accessibilityLabel("The RecordMeeting icon")
        Text("Fri 10:30")
          .monospacedDigit()
      }
      .font(.system(size: 13))
      .padding(.horizontal, 12)
      .padding(.vertical, 5)
      .frame(maxWidth: .infinity, alignment: .trailing)
      .background(Color.secondary.opacity(0.15))

      HStack(alignment: .top, spacing: 10) {
        Text("Click the marked icon\nto open this menu")
          .font(.callout.weight(.semibold))
          .foregroundColor(.accentColor)
          .multilineTextAlignment(.trailing)
          .fixedSize()
          .padding(.top, 6)
        VStack(alignment: .leading, spacing: 5) {
          menuRow("Start Recording", "⌃⌥⌘R", highlighted: true)
          menuRow("Recording Options", "›")
          Divider()
          menuRow("Open Recordings…", "")
          menuRow("Recent Meetings", "›")
          Divider()
          menuRow("Settings…", "⌘,")
        }
        .font(.system(size: 12))
        .padding(8)
        .frame(width: 220)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
      }
      .padding(.top, 4)
      .padding(.trailing, 40)
    }
    .padding(.bottom, 12)
    .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Picture of the menu bar. The RecordMeeting icon is a circle with a dot, "
                        + "near the clock. Clicking it opens a menu that starts with Start Recording.")
  }

  private func menuRow(_ title: String, _ trailing: String, highlighted: Bool = false) -> some View {
    HStack {
      Text(title)
      Spacer()
      Text(trailing).foregroundColor(highlighted ? .white.opacity(0.85) : .secondary)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .foregroundColor(highlighted ? .white : .primary)
    .background(RoundedRectangle(cornerRadius: 4).fill(highlighted ? Color.accentColor : .clear))
  }
}
