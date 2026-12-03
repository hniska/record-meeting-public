import Foundation
import RecordMeetingCore

func runAppVersionTests() {
  do {
    section("AppVersion: the text that says what is installed")
    check(
      AppVersion.display(info: ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "212"])
        == "Version 0.1.0 (212)",
      "the version and the build number are both shown")
    check(
      AppVersion.display(info: ["CFBundleShortVersionString": "0.1.0"]) == "Version 0.1.0",
      "a missing build number is left out")
    check(
      AppVersion.display(info: ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": " "])
        == "Version 0.1.0",
      "an empty build number is left out")
    check(AppVersion.display(info: nil) == "Development build", "no bundle: swift run")
    check(
      AppVersion.display(info: ["CFBundleVersion": "212"]) == "Development build",
      "a build number alone is not a version")
  }
}
