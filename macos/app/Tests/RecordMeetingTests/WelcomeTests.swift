import Foundation
import RecordMeetingCore

func runWelcomeTests() {
  func freshDefaults() -> UserDefaults {
    let name = "RMTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  do {
    section("WelcomePreferences: a new user sees the welcome window once")
    let defaults = freshDefaults()
    check(WelcomePreferences.decideAtLaunch(defaults, hasRecordings: false),
          "the first launch shows it")
    check(!WelcomePreferences.decideAtLaunch(defaults, hasRecordings: false),
          "the second launch does not")
  }

  do {
    section("WelcomePreferences: an existing user never sees it")
    // Someone with recordings has already found the menu bar icon. Upgrading
    // must not greet them as if they were new.
    let defaults = freshDefaults()
    check(!WelcomePreferences.decideAtLaunch(defaults, hasRecordings: true),
          "recordings on disk mean the user found the app")
    check(!WelcomePreferences.decideAtLaunch(defaults, hasRecordings: false),
          "and it stays off, even after every recording is deleted")
  }
}
