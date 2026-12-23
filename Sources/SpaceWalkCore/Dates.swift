import Foundation

/// Dates the user mentioned, worked out in code. Small models get weekday arithmetic wrong.
public struct DateMention: Equatable, Sendable {
    public var phrase: String
    public var iso: String
    /// The other date it could mean. Not nil = ask before using it.
    public var alternative: String?
}

public enum Dates {
    static let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    public static func iso(_ d: Date, _ cal: Calendar = .current) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public static func mentions(in text: String, today: Date = Date(), calendar cal: Calendar = .current) -> [DateMention] {
        let s = text.lowercased()
        let start = cal.startOfDay(for: today)
        func plus(_ n: Int) -> String { iso(cal.date(byAdding: .day, value: n, to: start)!, cal) }
        let wd = cal.component(.weekday, from: start) - 1  // 0 = Sunday
        var found: [(Int, DateMention)] = []
        let pattern = #"\b(?:(day after tomorrow)|(today|tonight)|(tomorrow)|in ([0-9]{1,2}|a|one|two|three|four|five|six|seven) (day|week)s?|(?:(this|next|coming)\s+)?(sunday|monday|tuesday|wednesday|thursday|friday|saturday)|(?:the\s+)?([0-9]{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(january|february|march|april|may|june|july|august|september|october|november|december)|(january|february|march|april|may|june|july|august|september|october|november|december)\s+(?:the\s+)?([0-9]{1,2})(?:st|nd|rd|th)?|([0-9]{4}-[0-9]{2}-[0-9]{2})|([0-9]{1,2})/([0-9]{1,2}))\b"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            var phrase = ns.substring(with: m.range)
            var year: Int?
            if g(8) != nil || g(10) != nil {
                let tail = ns.substring(from: NSMaxRange(m.range))
                if let range = tail.range(of: #"^,?\s+[0-9]{4}\b"#, options: .regularExpression) {
                    phrase += tail[range]
                    year = Int(tail[range].suffix(4))
                }
            }
            var out: DateMention?
            func monthDay(_ mo: Int, _ d: Int) -> String? {
                let first = year ?? cal.component(.year, from: start)
                for y in first...(first + (year == nil ? 8 : 0)) {
                    let c = DateComponents(year: y, month: mo, day: d)
                    if let date = cal.date(from: c), cal.dateComponents([.year,.month,.day], from: date) == c,
                       year != nil || date >= start { return iso(date, cal) }
                }
                return nil
            }
            if g(1) != nil { out = .init(phrase: phrase, iso: plus(2)) }
            else if g(2) != nil { out = .init(phrase: phrase, iso: plus(0)) }
            else if g(3) != nil { out = .init(phrase: phrase, iso: plus(1)) }
            else if let n = g(4), let unit = g(5) {
                let v = Int(n) ?? ["a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7][n] ?? 1
                out = .init(phrase: phrase, iso: plus(v * (unit == "week" ? 7 : 1)))
            } else if let day = g(7), let i = days.firstIndex(of: day) {
                let ahead = (i - wd + 7) % 7
                if g(6) == "next" {
                    // "Next Friday" said on a Tuesday: people mean either one.
                    let week = (7 - ((wd + 6) % 7))          // days until next Monday
                    let inNextWeek = week + (i + 6) % 7
                    let coming = ahead == 0 ? 7 : ahead
                    out = .init(phrase: phrase, iso: plus(inNextWeek), alternative: coming == inNextWeek ? nil : plus(coming))
                } else if ahead == 0 {
                    out = .init(phrase: phrase, iso: plus(0), alternative: g(6) == "this" ? nil : plus(7))
                } else { out = .init(phrase: phrase, iso: plus(ahead)) }
            } else if let d = g(8), let mo = g(9), let v = monthDay(months.firstIndex(of: mo)! + 1, Int(d)!) { out = .init(phrase: phrase, iso: v) }
            else if let mo = g(10), let d = g(11), let v = monthDay(months.firstIndex(of: mo)! + 1, Int(d)!) { out = .init(phrase: phrase, iso: v) }
            else if let i = g(12) {
                let parts = i.split(separator: "-").compactMap { Int($0) }
                if parts.count == 3 {
                    year = parts[0]
                    if monthDay(parts[1], parts[2]) == i { out = .init(phrase: phrase, iso: i) }
                }
            }
            else if let a = g(13), let b = g(14), let x = Int(a), let y = Int(b) {
                let us = Locale.current.identifier.hasSuffix("US")
                let first = us ? monthDay(x, y) : monthDay(y, x), second = us ? monthDay(y, x) : monthDay(x, y)
                if let f = first ?? second { out = .init(phrase: phrase, iso: f, alternative: first != nil && second != nil && first != second ? second : nil) }
            }
            if let out { found.append((m.range.location, out)) }
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The date in force: the last one said ("Friday, actually Saturday" is Saturday).
    public static func current(in text: String, today: Date = Date(), calendar: Calendar = .current) -> DateMention? {
        mentions(in: text, today: today, calendar: calendar).last
    }

    static let isoRx = try! NSRegularExpression(pattern: #"\b[0-9]{4}-[0-9]{2}-[0-9]{2}\b"#)
    public static func isoDates(in s: String) -> [String] {
        let ns = s as NSString
        return isoRx.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
}
