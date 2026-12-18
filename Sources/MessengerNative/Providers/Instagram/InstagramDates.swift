import Foundation

enum InstagramDates {
    static func inbox(_ milliseconds: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard milliseconds > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.dateFormat = "HH:mm"
        } else if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day,
                  days > 0 && days < 7 {
            formatter.dateFormat = "EEE"
        } else {
            formatter.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "dd/MM" : "dd/MM/yyyy"
        }
        return formatter.string(from: date)
    }

    static func message(_ milliseconds: Int64, previous: Int64?, now: Date = Date(), calendar: Calendar = .current) -> (time: String, section: String?) {
        guard milliseconds > 0 else { return ("", nil) }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: date)
        if let previous, previous > 0, milliseconds >= previous,
           milliseconds - previous < 20 * 60 * 1000,
           calendar.isDate(date, inSameDayAs: Date(timeIntervalSince1970: Double(previous) / 1000)) {
            return (time, nil)
        }
        if !calendar.isDate(date, inSameDayAs: now) {
            formatter.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now)
                ? "EEE, dd/MM HH:mm" : "dd/MM/yyyy HH:mm"
        }
        return (time, formatter.string(from: date))
    }
}
