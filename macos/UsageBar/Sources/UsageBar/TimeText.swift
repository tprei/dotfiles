import Foundation

enum TimeText {
    static func span(from start: Date, to end: Date) -> String {
        let minutes = max(1, Int((end.timeIntervalSince(start) / 60).rounded(.up)))
        let (days, hours) = (minutes / 1440, minutes % 1440 / 60)
        if days > 0 {
            return hours == 0 ? "\(days)d" : "\(days)d \(hours)h"
        }
        let rest = minutes % 60
        if hours > 0 {
            return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
        }
        return "\(rest)m"
    }

    static func moment(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let format: String
        if calendar.isDate(date, inSameDayAs: now) {
            format = "HH:mm"
        } else if abs(date.timeIntervalSince(now)) < 6 * 86400 {
            format = "EEE HH:mm"
        } else {
            format = "d MMM"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
