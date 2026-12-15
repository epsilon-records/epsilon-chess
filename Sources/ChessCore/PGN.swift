import Foundation

public extension GameRecord {
    /// Export this game as a PGN tag section and movetext.
    func exportPGN(headers additionalHeaders: [String: String] = [:]) -> String {
        let resultToken: String
        if result == nil { resultToken = "*" }
        else if result?.winner == .white { resultToken = "1-0" }
        else if result?.winner == .black { resultToken = "0-1" }
        else { resultToken = "1/2-1/2" }

        var headers = [
            "Event": "Epsilon Chess game",
            "Site": "Epsilon Chess",
            "Date": Self.pgnDateFormatter.string(from: Date()),
            "Round": "-",
            "White": "White",
            "Black": "Black",
            "Result": resultToken
        ]
        for (key, value) in additionalHeaders where !key.isEmpty {
            headers[key] = value
        }
        headers["Result"] = resultToken
        if start.fen != Position.startFEN {
            headers["SetUp"] = "1"
            headers["FEN"] = start.fen
        } else {
            headers.removeValue(forKey: "SetUp")
            headers.removeValue(forKey: "FEN")
        }

        let tags = headers.keys.sorted().map { key in
            "[\(key) \"\(Self.escapePGNHeader(headers[key] ?? ""))\"]"
        }.joined(separator: "\n")

        var tokens: [String] = []
        for (index, san) in sanMoves.enumerated() {
            if index.isMultiple(of: 2) { tokens.append("\(index / 2 + 1).") }
            tokens.append(san)
        }
        tokens.append(resultToken)

        var lines: [String] = []
        var line = ""
        for token in tokens {
            let candidate = line.isEmpty ? token : "\(line) \(token)"
            if candidate.count > 80, !line.isEmpty {
                lines.append(line)
                line = token
            } else {
                line = candidate
            }
        }
        if !line.isEmpty { lines.append(line) }
        return tags + "\n\n" + lines.joined(separator: "\n") + "\n"
    }

    private static var pgnDateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy.MM.dd"
        return formatter
    }

    private static func escapePGNHeader(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}
