import Foundation

public struct ImportedPGN: Sendable {
    public let headers: [String: String]
    public let game: GameRecord
    public let resultToken: String
}

public enum PGNImportError: LocalizedError, Equatable {
    case emptyGame
    case malformedMovetext
    case invalidHeader(String)
    case invalidFEN
    case illegalMove(String)

    public var errorDescription: String? {
        switch self {
        case .emptyGame: return "Provide PGN text containing a game."
        case .malformedMovetext: return "Check the PGN comments, variations and game ending."
        case .invalidHeader: return "Check the PGN headers."
        case .invalidFEN: return "The PGN starting position is invalid."
        case .illegalMove: return "The PGN contains an illegal or unrecognized move."
        }
    }
}

public enum PGNImporter {
    /// Parse a single PGN game. Comments, NAGs and nested variations are ignored;
    /// the main line, tag pairs and result are retained.
    public static func importGame(_ source: String) throws -> ImportedPGN {
        let headerPattern = #"(?m)^\s*\[([A-Za-z0-9_]+)\s+\"((?:\\.|[^\"])*)\"\]\s*$"#
        let regex = try NSRegularExpression(pattern: headerPattern)
        let nsSource = source as NSString
        var headers: [String: String] = [:]
        for match in regex.matches(in: source, range: NSRange(location: 0, length: nsSource.length)) {
            guard match.numberOfRanges == 3 else { continue }
            let key = nsSource.substring(with: match.range(at: 1))
            let raw = nsSource.substring(with: match.range(at: 2))
            headers[key] = raw.replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }

        var movetext = regex.stringByReplacingMatches(
            in: source, range: NSRange(location: 0, length: nsSource.length), withTemplate: " "
        )
        movetext = try removingCommentsAndVariations(from: movetext)
        let rawTokens = movetext.split(whereSeparator: \.isWhitespace).map(String.init)
        var sanTokens: [String] = []
        var resultToken = headers["Result"] ?? "*"

        var ended = false
        for raw in rawTokens {
            guard !ended else { throw PGNImportError.malformedMovetext }
            if raw.hasPrefix("$") { continue }
            if ["1-0", "0-1", "1/2-1/2", "*"].contains(raw) {
                resultToken = raw
                ended = true
                continue
            }
            if raw == "e.p." || raw == "ep" { continue }
            var token = raw
            while let dot = token.firstIndex(of: "."), token[..<dot].allSatisfy(\.isNumber) {
                token = String(token[token.index(after: dot)...])
            }
            if token.isEmpty || token == "..." { continue }
            token = token.replacingOccurrences(of: "0-0-0", with: "O-O-O")
                .replacingOccurrences(of: "0-0", with: "O-O")
            while let last = token.last, "+#!?".contains(last) { token.removeLast() }
            if !token.isEmpty { sanTokens.append(token) }
        }

        // Preserve zero-move exports (including custom setups), but never turn
        // a blank clipboard, lone move number or comment into a new game.
        guard !sanTokens.isEmpty || ended || headers["FEN"] != nil else {
            throw PGNImportError.emptyGame
        }

        let start: Position
        if let fen = headers["FEN"] {
            guard let position = Position(fen: fen) else { throw PGNImportError.invalidFEN }
            start = position
        } else {
            start = .start
        }

        var game = GameRecord(start: start)
        var uciMoves: [String] = []
        for san in sanTokens {
            let legalMoves = game.current.legalMoves()
            var matched: Move?
            for move in legalMoves {
                var candidate = GameRecord(start: start)
                var validPrefix = true
                for uci in uciMoves {
                    guard let prior = candidate.current.legalMoves().first(where: { $0.uci == uci }),
                          candidate.play(prior) else {
                        validPrefix = false
                        break
                    }
                }
                guard validPrefix, candidate.play(move), let generated = candidate.sanMoves.last,
                      normalizeSAN(generated) == normalizeSAN(san) else { continue }
                matched = move
                break
            }
            guard let move = matched, game.play(move) else {
                throw PGNImportError.illegalMove(san)
            }
            uciMoves.append(move.uci)
        }

        return ImportedPGN(headers: headers, game: game, resultToken: resultToken)
    }

    private static func normalizeSAN(_ san: String) -> String {
        var value = san
        while let last = value.last, "+#!?".contains(last) { value.removeLast() }
        return value.replacingOccurrences(of: "e.p.", with: "")
    }

    private static func removingCommentsAndVariations(from source: String) throws -> String {
        var output = ""
        var braceDepth = 0
        var variationDepth = 0
        var inLineComment = false
        for character in source {
            if character.isNewline { inLineComment = false }
            if inLineComment { continue }
            if braceDepth > 0 {
                if character == "{" { braceDepth += 1 }
                if character == "}" { braceDepth -= 1 }
                continue
            }
            if character == "}" { throw PGNImportError.malformedMovetext }
            if character == "{" { output.append(" "); braceDepth = 1; continue }
            if character == ";" { inLineComment = true; continue }
            if character == "(" { output.append(" "); variationDepth += 1; continue }
            if character == ")" {
                guard variationDepth > 0 else { throw PGNImportError.malformedMovetext }
                variationDepth -= 1
                continue
            }
            if variationDepth == 0 { output.append(character) }
        }
        guard braceDepth == 0, variationDepth == 0 else { throw PGNImportError.malformedMovetext }
        return output
    }
}
