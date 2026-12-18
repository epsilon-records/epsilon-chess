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

public extension Position {
    /// The native FEN reader defaults missing or unparseable clocks. User input
    /// must supply both counters and leave room for the engine to advance them.
    init?(importFEN source: String) {
        let fields = source.split(whereSeparator: \.isWhitespace)
        guard fields.count == 6,
              fields.suffix(2).allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let half = UInt16(fields[4]), half < UInt16.max,
              let full = UInt16(fields[5]), full > 0, full < UInt16.max else { return nil }
        self.init(fen: fields.joined(separator: " "))
    }
}

public enum PGNImporter {
    private static let scores = ["1-0", "0-1", "1/2-1/2", "*"]

    /// Read one main line. Tag pairs are only legal before movetext.
    public static func importGame(_ source: String, archivedAdjudication: String? = nil) throws -> ImportedPGN {
        let regex = try NSRegularExpression(pattern: #"^\[([A-Za-z0-9_]+)\s+\"((?:\\.|[^\"])*)\"\]$"#)
        var headers: [String: String] = [:]
        var body = source[...]
        while let first = body.first {
            if first.isWhitespace || first == "\u{feff}" { body.removeFirst(); continue }
            guard first == "[" else { break }
            let line = String(body.prefix { !$0.isNewline }).trimmingCharacters(in: .whitespaces)
            let ns = line as NSString
            guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
                throw PGNImportError.invalidHeader(line)
            }
            let key = ns.substring(with: match.range(at: 1))
            guard headers[key] == nil else { throw PGNImportError.invalidHeader(key) }
            headers[key] = ns.substring(with: match.range(at: 2))
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
            body = body.drop(while: { !$0.isNewline })
        }
        let line = try MainLine(body)
        let sanTokens = line.moves
        let resultToken = line.score ?? headers["Result"] ?? "*"
        guard scores.contains(resultToken), headers["Result"].map({ $0 == resultToken }) ?? true else {
            throw PGNImportError.invalidHeader("Result")
        }
        guard !sanTokens.isEmpty || line.score != nil || headers["FEN"] != nil else {
            throw PGNImportError.emptyGame
        }

        let start: Position
        if let fen = headers["FEN"] {
            guard let position = Position(importFEN: fen) else { throw PGNImportError.invalidFEN }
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

        let explicit = headers["EpsilonAdjudication"]
        let legacy = archivedAdjudication.flatMap { GameResult.pgnAdjudications.contains($0) ? $0 : nil }
        if game.result == nil, resultToken != "*" {
            let winner: PieceColor? = resultToken == "1-0" ? .white : resultToken == "0-1" ? .black : nil
            switch explicit ?? legacy {
            case "resignation":
                guard let winner else { throw PGNImportError.invalidHeader("Result") }
                game.resign(winner.opposite)
            case "drawAgreed": game.agreeDraw()
            case "timeForfeit", "timeoutWithInsufficientMaterial":
                game.flagFell(winner?.opposite ?? game.current.sideToMove)
            case nil: game.recordScore(winner: winner)
            default: throw PGNImportError.invalidHeader("EpsilonAdjudication")
            }
        }
        if let explicit, !GameResult.pgnAdjudications.contains(explicit) || game.adjudication?.kind != explicit {
            throw PGNImportError.invalidHeader("EpsilonAdjudication")
        }
        let actual = game.result?.pgnScore ?? "*"
        if line.score != nil || headers["Result"] != nil {
            guard actual == resultToken else { throw PGNImportError.invalidHeader("Result") }
        }
        game.pgnAnnotations = line.annotations
        return ImportedPGN(headers: headers, game: game, resultToken: actual)
    }

    private static func normalizeSAN(_ san: String) -> String {
        var value = san
        while let last = value.last, "+#!?".contains(last) { value.removeLast() }
        return value.replacingOccurrences(of: "e.p.", with: "")
    }

    private struct MainLine {
        var moves: [String] = []
        var annotations: [Int: [String]] = [:]
        var score: String?
        private var expectsMove = false

        init(_ text: Substring) throws {
            var rest = text
            var depth = 0
            while let first = rest.popFirst() {
                if first.isWhitespace { continue }
                if first == "{" || first == ";" {
                    let comment = rest.prefix { first == "{" ? $0 != "}" : !$0.isNewline }
                    rest = rest.dropFirst(comment.count)
                    if first == "{" && rest.popFirst() != "}" { throw PGNImportError.malformedMovetext }
                    if depth == 0 {
                        let safe = comment.replacingOccurrences(of: "{", with: "(")
                            .replacingOccurrences(of: "}", with: ")")
                        annotations[moves.count, default: []].append("{\(safe)}")
                    }
                    continue
                }
                guard score == nil else { throw PGNImportError.malformedMovetext }
                if first == "(" { depth += 1; continue }
                if first == ")" {
                    guard depth > 0 else { throw PGNImportError.malformedMovetext }
                    depth -= 1
                    continue
                }
                if depth > 0 { continue }
                let tail = rest.prefix { !$0.isWhitespace && !"{}();$".contains($0) }
                rest = rest.dropFirst(tail.count)
                try consume(String(first) + String(tail))
            }
            guard depth == 0, !expectsMove else { throw PGNImportError.malformedMovetext }
        }

        private mutating func consume(_ raw: String) throws {
            if raw.first == "$" {
                let digits = raw.dropFirst()
                guard !moves.isEmpty, !expectsMove, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                      UInt8(digits) != nil else { throw PGNImportError.malformedMovetext }
                annotations[moves.count, default: []].append(raw)
                return
            }
            if PGNImporter.scores.contains(raw) {
                guard !expectsMove else { throw PGNImportError.malformedMovetext }
                score = raw
                return
            }
            if raw == "e.p." || raw == "ep" {
                guard !moves.isEmpty, !expectsMove else { throw PGNImportError.malformedMovetext }
                return
            }
            var token = raw[...]
            let number = token.prefix { $0.isASCII && $0.isNumber }
            if token.dropFirst(number.count).first == "." {
                guard !expectsMove, let n = Int(number), n > 0 else { throw PGNImportError.malformedMovetext }
                token = token.dropFirst(number.count)
                let dots = token.prefix { $0 == "." }.count
                guard dots == 1 || dots == 3 else { throw PGNImportError.malformedMovetext }
                token = token.dropFirst(dots)
                expectsMove = true
                if token.isEmpty { return }
            }
            let glyph = String(token.reversed().prefix { "!?".contains($0) }.reversed())
            if !glyph.isEmpty {
                guard let index = ["!", "?", "!!", "??", "!?", "?!"].firstIndex(of: glyph) else {
                    throw PGNImportError.malformedMovetext
                }
                token = token.dropLast(glyph.count)
                if token.isEmpty && (moves.isEmpty || expectsMove) { throw PGNImportError.malformedMovetext }
                annotations[moves.count + (token.isEmpty ? 0 : 1), default: []].append("$\(index + 1)")
                if token.isEmpty { return }
            }
            moves.append(String(token).replacingOccurrences(of: "0-0-0", with: "O-O-O")
                .replacingOccurrences(of: "0-0", with: "O-O"))
            expectsMove = false
        }
    }
}
