import Foundation

public enum RecordingName {
  /// Parses "meeting_yyyyMMdd_HHmmss" (any extension already stripped) into a
  /// display string relative to `now`: "Today 14:12", "Yesterday 09:30",
  /// else "5 Jul 14:12" (day month HH:mm, no year) for the current year,
  /// else "5 Jul 2025 14:12". Returns nil if the stem doesn't match the pattern.
  public static func display(stem: String, now: Date, calendar: Calendar) -> String? {
    guard stem.hasPrefix("meeting_") else { return nil }
    let stamp = String(stem.dropFirst("meeting_".count))

    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = calendar.timeZone
    parser.dateFormat = "yyyyMMdd_HHmmss"
    guard stamp.count == "yyyyMMdd_HHmmss".count, let date = parser.date(from: stamp) else {
      return nil
    }

    let timeFormatter = DateFormatter()
    timeFormatter.locale = Locale(identifier: "en_US_POSIX")
    timeFormatter.timeZone = calendar.timeZone
    timeFormatter.dateFormat = "HH:mm"
    let time = timeFormatter.string(from: date)

    if calendar.isDate(date, inSameDayAs: now) {
      return "Today \(time)"
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(date, inSameDayAs: yesterday) {
      return "Yesterday \(time)"
    }

    let dayMonthFormatter = DateFormatter()
    dayMonthFormatter.locale = Locale(identifier: "en_US_POSIX")
    dayMonthFormatter.timeZone = calendar.timeZone
    dayMonthFormatter.dateFormat = "d MMM"
    let dayMonth = dayMonthFormatter.string(from: date)

    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    if sameYear {
      return "\(dayMonth) \(time)"
    }

    let year = calendar.component(.year, from: date)
    return "\(dayMonth) \(year) \(time)"
  }

  /// One parser for many names, because a `DateFormatter` is slow to create.
  static func stampParser(calendar: Calendar) -> DateFormatter {
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = calendar.timeZone
    parser.dateFormat = "yyyyMMdd_HHmmss"
    return parser
  }

  /// The date in a "meeting_yyyyMMdd_HHmmss" name, or nil for another name.
  static func date(stem: String, parser: DateFormatter) -> Date? {
    guard stem.hasPrefix("meeting_") else { return nil }
    let stamp = String(stem.dropFirst("meeting_".count))
    guard stamp.count == "yyyyMMdd_HHmmss".count else { return nil }
    return parser.date(from: stamp)
  }
}
