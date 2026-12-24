import Foundation

/// A legal alternative line that branches from a ply in the exported main game.
/// Moves use UCI notation so the exporter can validate them and produce canonical SAN.
public struct PGNVariation: Sendable, Equatable {
    public let startingPly: Int
    public let moves: [String]
    /// Child alternatives branching from positions within this variation. Ply offsets are
    /// relative to this variation's starting position (0 is its first position).
    public let variations: [PGNVariation]

    public init(startingPly: Int, moves: [String], variations: [PGNVariation] = []) {
        self.startingPly = startingPly
        self.moves = moves
        self.variations = variations
    }
}

extension GameResult {
    var pgnScore: String {
        guard let winner else { return "1/2-1/2" }
        return winner == .white ? "1-0" : "0-1"
    }

    static let pgnAdjudications = [
        "resignation", "resignationWithInsufficientMaterial", "drawAgreed", "timeForfeit",
        "timeoutWithInsufficientMaterial",
    ]
}

public extension GameRecord {
    /// Export this game as a PGN tag section and movetext.
    func exportPGN(
        headers additionalHeaders: [String: String] = [:], commentsByPly: [Int: String] = [:],
        variations: [PGNVariation] = []
    ) -> String {
        let resultToken = result?.pgnScore ?? "*"

        var headers = [
            "Event": "Epsilon Chess game",
            "Site": "Epsilon Chess",
            "Date": Self.pgnDateFormatter.string(from: Date()),
            "Round": "-",
            "White": "White",
            "Black": "Black",
            "Result": resultToken,
        ]
        for (key, value) in additionalHeaders where !key.isEmpty {
            headers[key] = value
        }
        headers["EpsilonAdjudication"] = adjudication.flatMap {
            GameResult.pgnAdjudications.contains($0.kind) ? $0.kind : nil
        }
        headers["Result"] = resultToken
        headers["EpsilonDrawClaim"] = acceptedClaim?.pgnValue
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

        var tokens = pgnAnnotations[0] ?? []
        if let openingComment = commentsByPly[0], !openingComment.isEmpty {
            let tag = "{\(Self.escapePGNComment(openingComment))}"
            if !tokens.contains(tag) { tokens.append(tag) }
        }
        if sanMoves.isEmpty {
            for variation in variations where variation.startingPly == 0 {
                if let movetext = pgnMovetext(for: variation) {
                    tokens.append("(\(movetext))")
                }
            }
        }
        for (index, san) in sanMoves.enumerated() {
            if let number = pgnMoveNumber(atPly: index, lineStart: index == 0) {
                tokens.append(number)
            }
            tokens.append(san)
            tokens += pgnAnnotations[index + 1] ?? []
            for variation in variations
            where variation.startingPly == index
                || (variation.startingPly == sanMoves.count && index == sanMoves.count - 1)
            {
                if let movetext = pgnMovetext(for: variation) {
                    tokens.append("(\(movetext))")
                }
            }
            if let comment = commentsByPly[index + 1], !comment.isEmpty {
                let tag = "{\(Self.escapePGNComment(comment))}"
                if pgnAnnotations[index + 1]?.contains(tag) != true { tokens.append(tag) }
            }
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

    /// Forks retain the original start and the complete path to the branch.
    /// Count that path even after the native FEN counter saturates.
    private func pgnMoveNumber(atPly index: Int, lineStart: Bool) -> String? {
        let ply = index + (start.sideToMove == .black ? 1 : 0)
        let number = start.fullmoveNumber + ply / 2
        if ply.isMultiple(of: 2) { return "\(number)." }
        return lineStart ? "\(number)..." : nil
    }

    /// Replays an alternative from the exact branch point. Invalid or empty branches are omitted.
    private func pgnMovetext(for variation: PGNVariation) -> String? {
        guard variation.startingPly >= 0,
            variation.startingPly <= moves.count,
            !variation.moves.isEmpty,
            let branch = fork(atPly: variation.startingPly)
        else { return nil }
        return branch.pgnMovetext(moves: variation.moves, variations: variation.variations)
    }

    /// Renders a line and recursively renders child alternatives from their exact positions.
    private func pgnMovetext(moves line: [String], variations: [PGNVariation]) -> String? {
        guard !line.isEmpty else { return nil }
        guard var branch = fork(atPly: moves.count) else { return nil }
        var tokens: [String] = []
        for (offset, uci) in line.enumerated() {
            let branchPoint = branch.fork(atPly: branch.moves.count)
            guard let move = branch.current.legalMoves().first(where: { $0.uci == uci }) else {
                return nil
            }
            if let number = branch.pgnMoveNumber(atPly: branch.moves.count, lineStart: offset == 0) {
                tokens.append(number)
            }
            tokens.append(branch.current.san(move))
            guard branch.play(move) else { return nil }
            for child in variations
            where child.startingPly == offset || (child.startingPly == line.count && offset == line.count - 1) {
                let childRoot = child.startingPly == offset ? branchPoint : branch.fork(atPly: branch.moves.count)
                guard let childRoot,
                    let childText = childRoot.pgnMovetext(moves: child.moves, variations: child.variations)
                else { continue }
                tokens.append("(\(childText))")
            }
        }
        return tokens.joined(separator: " ")
    }

    private static var pgnDateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy.MM.dd"
        return formatter
    }

    private static func escapePGNComment(_ value: String) -> String {
        value.replacingOccurrences(of: "}", with: ")")
            .replacingOccurrences(of: "{", with: "(")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    private static func escapePGNHeader(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}
