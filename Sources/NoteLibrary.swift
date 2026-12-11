import Foundation

/// One note on disk, as shown in the notes list.
struct NoteInfo: Equatable {
    let url: URL
    let title: String
    let modified: Date
}

/// The notes folder: every .md file in it is a note. Pure Foundation, so the tests can use it.
enum NoteLibrary {
    /// Notes in `dir`, most recently modified first.
    static func list(in dir: URL) -> [NoteInfo] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles]) else { return [] }
        return urls
            .filter { $0.pathExtension.lowercased() == "md" }
            .compactMap { url -> NoteInfo? in
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard values?.isRegularFile ?? true else { return nil }
                return NoteInfo(url: url, title: title(of: head(of: url)),
                                modified: values?.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.modified > $1.modified }
    }

    /// The first few KB of a file, enough for its title.
    private static func head(of url: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: 4096)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// First non-empty line, without its Markdown markers.
    static func title(of text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") && !isRule($0) } ?? ""
        var t = line
        for prefix in [#"^#{1,6}\s+"#, #"^>\s?"#, #"^[-*+]\s+\[[ xX]\]\s+"#, #"^([-*+]|\d+[.)])\s+"#] {
            t = t.replacingOccurrences(of: prefix, with: "", options: .regularExpression)
        }
        t = t.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(\*\*|__|~~|`|\*)"#, with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return "Empty note" }
        return t.count > 80 ? String(t.prefix(79)) + "…" : t
    }

    private static func isRule(_ s: String) -> Bool {
        s.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil
    }

    /// A file name for a new note: "2026-12-10 21.04.md", or "… 2.md" if that one exists.
    static func newFileName(date: Date, existing: Set<String>) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        let base = f.string(from: date)
        var name = base + ".md"
        var n = 2
        while existing.contains(name) {
            name = "\(base) \(n).md"
            n += 1
        }
        return name
    }

    /// "just now", "5 min ago", "today 14:02", "yesterday", "Mon 9:15", "Dec 3", "Dec 3, 2025".
    static func relativeDate(_ d: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let secs = now.timeIntervalSince(d)
        if secs < 60 { return "just now" }
        if secs < 3600 { return "\(Int(secs / 60)) min ago" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.timeZone = calendar.timeZone
        if calendar.isDate(d, inSameDayAs: now) { f.dateFormat = "'today' H:mm"; return f.string(from: d) }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) {
            return "yesterday"
        }
        if secs < 6 * 86400 { f.dateFormat = "EEE H:mm"; return f.string(from: d) }
        let sameYear = calendar.component(.year, from: d) == calendar.component(.year, from: now)
        f.dateFormat = sameYear ? "MMM d" : "MMM d, yyyy"
        return f.string(from: d)
    }
}
