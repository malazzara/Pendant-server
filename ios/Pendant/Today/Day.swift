import Foundation

/// What the pointer on the day ring is on.
enum DaySelection: Equatable {
    /// Whatever is coming up first.
    case next
    case item(String)
    /// A clock time with nothing set.
    case time(Date)
}

/// The big number at the top of Today, and where its pointer sits on the ring.
struct DayFocus: Equatable {
    var label: String
    var big: String
    var unit = ""
    var sub: String
    var degrees: Double
    var itemID: String?

    var spoken: String { "\(label), \(big) \(unit), \(sub)" }
}

/// The next 12 hours as a circle: now at the top, 30° an hour.
enum Day {
    static func degrees(to date: Date, now: Date) -> Double {
        max(0, date.timeIntervalSince(now) / 120)
    }

    static func date(at degrees: Double, now: Date) -> Date {
        now.addingTimeInterval(degrees * 120)
    }

    /// What fits on the ring. Something ringing right now stays for a few minutes.
    static func items(_ alarms: [Alarm], now: Date) -> [Alarm] {
        alarms.filter { $0.date > now.addingTimeInterval(-300) && degrees(to: $0.date, now: now) < 360 }
            .sorted { $0.at < $1.at }
    }

    static func focus(_ selection: DaySelection, alarms: [Alarm], now: Date) -> DayFocus {
        switch selection {
        case .item(let id):
            if let alarm = items(alarms, now: now).first(where: { $0.id == id }) { return focus(on: alarm, now: now) }
        case .time(let date):
            if date > now {
                let (big, unit) = clock(date)
                return DayFocus(label: "Nothing set", big: big, unit: unit, sub: until(date, now: now),
                                degrees: degrees(to: date, now: now))
            }
        case .next:
            break
        }
        let next = items(alarms, now: now).first ?? alarms.filter { $0.date > now }.min { $0.at < $1.at }
        if let next { return focus(on: next, now: now) }
        let (big, unit) = clock(now)
        return DayFocus(label: "Nothing coming up", big: big, unit: unit, sub: "Hold the orb to ask for anything", degrees: 0)
    }

    private static func focus(on alarm: Alarm, now: Date) -> DayFocus {
        let at = degrees(to: alarm.date, now: now)
        // Tomorrow's first thing isn't on the ring, so the pointer waits at Now.
        let place = at < 360 ? at : 0
        if alarm.date <= now {
            return DayFocus(label: alarm.label, big: "Now", sub: "Ringing on your pendant", degrees: 0, itemID: alarm.id)
        }
        if alarm.isTimer {
            return DayFocus(label: alarm.label, big: countdown(to: alarm.date, now: now), sub: "Rings on your pendant",
                            degrees: place, itemID: alarm.id)
        }
        let (big, unit) = clock(alarm.date)
        return DayFocus(label: alarm.label, big: big, unit: unit,
                        sub: at < 360 ? until(alarm.date, now: now) : day(alarm.date, now: now),
                        degrees: place, itemID: alarm.id)
    }

    /// "9:12", or "1:04:30" past an hour.
    static func countdown(to date: Date, now: Date) -> String {
        let left = Duration.seconds(max(0, date.timeIntervalSince(now).rounded(.up)))
        return left >= .seconds(3600)
            ? left.formatted(.time(pattern: .hourMinuteSecond))
            : left.formatted(.time(pattern: .minuteSecond))
    }

    /// The digits and, on a 12-hour clock, AM or PM apart so it can be set smaller.
    static func clock(_ date: Date) -> (big: String, unit: String) {
        let big = date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
        let full = date.formatted(date: .omitted, time: .shortened)
        return (big, String(full.filter { $0.isLetter }))
    }

    static func until(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int((date.timeIntervalSince(now) / 60).rounded()))
        guard minutes > 0 else { return "in less than a minute" }
        let h = minutes / 60, m = minutes % 60
        return "in " + [h > 0 ? "\(h) hr" : nil, m > 0 ? "\(m) min" : nil].compactMap { $0 }.joined(separator: " ")
    }

    private static func day(_ date: Date, now: Date) -> String {
        dayName(date, now: now) ?? until(date, now: now)
    }

    /// "Tomorrow" or "Friday, Dec 12"; nil for today.
    static func dayName(_ date: Date, now: Date) -> String? {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return nil }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }
}
