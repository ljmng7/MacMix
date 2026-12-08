import Foundation

/// UTF-8 lines readable in Quick Look/TextEdit, with lossless quoted field values.
/// Tabs delimit columns; JSON string escaping keeps tabs/newlines inside values
/// from becoming extra records. The event envelope remains recoverable for support.
nonisolated enum DiagnosticLogText {
    static func encode(_ event: DiagnosticEvent) -> String {
        var columns = [timestamp(event.timestamp),
            "[\(event.level.uppercased())]", "\(event.category)/\(event.event)",
            "session=\(event.session)", "uptime_ns=\(event.uptimeNanoseconds)", "schema=\(event.schema)"]
        columns += event.fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(jsonQuoted(value))"
        }
        return columns.joined(separator: "\t") + "\n"
    }

    private static func jsonQuoted(_ value: String) -> String {
        var result = "\""
        result.reserveCapacity(value.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: result += "\\\""
            case 0x5C: result += "\\\\"
            case 0x08: result += "\\b"
            case 0x0C: result += "\\f"
            case 0x0A: result += "\\n"
            case 0x0D: result += "\\r"
            case 0x09: result += "\\t"
            case 0x00..<0x20:
                let hex = String(scalar.value, radix: 16, uppercase: false)
                result += "\\u" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        result.append("\"")
        return result
    }

    static func decode(_ data: Data) -> DiagnosticEvent? {
        guard let line = String(data: data, encoding: .utf8) else { return nil }
        let columns = line.components(separatedBy: "\t")
        guard columns.count >= 6,
              let timestamp = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(columns[0]))
                ?? (try? Date.ISO8601FormatStyle().parse(columns[0])),
              columns[1].hasPrefix("["), columns[1].hasSuffix("]"),
              columns[3].hasPrefix("session="), columns[4].hasPrefix("uptime_ns="),
              let uptime = UInt64(columns[4].dropFirst("uptime_ns=".count)),
              columns[5] == "schema=1" else { return nil }
        let name = columns[2].split(separator: "/", maxSplits: 1)
        guard name.count == 2 else { return nil }
        let decoder = JSONDecoder()
        var fields: [String: String] = [:]
        for column in columns.dropFirst(6) {
            guard let delimiter = column.firstIndex(of: "="), delimiter != column.startIndex,
                  let value = try? decoder.decode(String.self, from: Data(column[column.index(after: delimiter)...].utf8)) else { return nil }
            fields[String(column[..<delimiter])] = value
        }
        return DiagnosticEvent(timestamp: timestamp, uptimeNanoseconds: uptime,
            session: String(columns[3].dropFirst("session=".count)), category: String(name[0]), event: String(name[1]),
            level: String(columns[1].dropFirst().dropLast()).lowercased(), fields: fields)
    }

    /// Local wall-clock time with its UTC offset, matching the daily file names
    /// while staying unambiguous across time zones. Older "Z" records still decode.
    static func timestamp(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: timeZone))
    }

    static func day(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static let recordingPrefix = "MacMix-Diagnostic-"

    /// Daily event logs (and legacy JSONL); saved diagnostic recordings share the
    /// folder but are self-contained reports, never re-read as event sources.
    static func isEventLog(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if url.pathExtension == "jsonl" { return true }
        return url.pathExtension == "log" && name.hasPrefix("MacMix-") && !name.hasPrefix(recordingPrefix)
    }

    static func isRecording(_ url: URL) -> Bool {
        url.pathExtension == "log" && url.lastPathComponent.hasPrefix(recordingPrefix)
    }

    static func recordingFileName(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let stamp = String(
            format: "%04d-%02d-%02d-%02d%02d%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
        return recordingPrefix + stamp + ".log"
    }

    static func fileName(day: String, part: Int) -> String {
        part == 1 ? "MacMix-\(day).log" : "MacMix-\(day)-\(String(format: "%02d", part)).log"
    }
}
