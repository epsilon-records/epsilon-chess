import Foundation

public struct ImportedPGN: Sendable {
    public let headers: [String: String]
    public let game: GameRecord
    public let resultToken: String

    /// A legacy claim must be checked on the unfinished replay. If the
    /// archive's explanation could not be verified, keep just the score.
    public func finishArchivedDraw(in replay: inout GameRecord) throws {
        if resultToken == "1/2-1/2", replay.result == nil {
            try replay.recordScore(resultToken)
        }
    }
}

public enum PGNImportError: LocalizedError, Equatable {
    case emptyGame
    case malformedMovetext
    case invalidHeader(String)
    case conflictingAdjudication
    case invalidFEN
    case illegalMove(String)

    public var errorDescription: String? {
        switch self {
        case .emptyGame: return "Provide PGN text containing a game."
        case .malformedMovetext: return "Check the PGN comments, variations and game ending."
        case .invalidHeader: return "Check the PGN headers."
        case .conflictingAdjudication:
            return
                "The recorded adjudication conflicts with the position, score or archive. The original game was left unchanged."
        case .invalidFEN: return "The PGN starting position is invalid."
        case .illegalMove: return "The PGN contains an illegal or unrecognized move."
        }
    }
}

public extension Position {
    /// The native FEN reader defaults missing or unparseable clocks. User input
    /// must supply both counters within the native unsigned 16-bit range.
    init?(importFEN source: String) {
        let fields = source.split(whereSeparator: \.isWhitespace)
        guard fields.count == 6,
            fields.suffix(2).allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
            UInt16(fields[4]) != nil,
            let full = UInt16(fields[5]), full > 0
        else { return nil }
        self.init(fen: fields.joined(separator: " "))
    }
}

public enum PGNImporter {
    private static let scores = ["1-0", "0-1", "1/2-1/2", "*"]

    /// Read one main line. Tag pairs are only legal before movetext.
    public static func importGame(_ source: String) throws -> ImportedPGN {
        try parse(source, legacyNumbering: false, archivedResult: nil, archivedAdjudication: nil)
    }

    /// Only local library entries supply archival metadata. Unversioned
    /// records may predate FEN-aware numbering.
    public static func replayArchive(
        _ source: String, version: Int?, result: String,
        adjudication: String?
    ) throws -> ImportedPGN {
        try parse(source, legacyNumbering: version == nil, archivedResult: result, archivedAdjudication: adjudication)
    }

    private static func parse(
        _ source: String, legacyNumbering: Bool, archivedResult: String?,
        archivedAdjudication: String?
    ) throws -> ImportedPGN {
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
        let start: Position
        if let fen = headers["FEN"] {
            guard let position = Position(importFEN: fen) else { throw PGNImportError.invalidFEN }
            start = position
        } else {
            start = .start
        }

        let line = try MainLine(body, start: start, legacyArchive: legacyNumbering)
        let sanTokens = line.moves
        let resultToken = line.score ?? headers["Result"] ?? "*"
        guard scores.contains(resultToken), headers["Result"].map({ $0 == resultToken }) ?? true else {
            throw PGNImportError.invalidHeader("Result")
        }
        guard !sanTokens.isEmpty || line.score != nil || headers["FEN"] != nil else {
            throw PGNImportError.emptyGame
        }

        var game = GameRecord(start: start)
        for san in sanTokens {
            // The bridge already supplies canonical SAN for every legal move.
            // Keep the entire history in one record, including unclaimed draws.
            guard
                let move = game.current.legalMoves().first(where: {
                    normalizeSAN(game.current.san($0)) == normalizeSAN(san)
                }), game.play(move)
            else {
                throw PGNImportError.illegalMove(san)
            }
        }

        if let value = headers["EpsilonDrawClaim"] {
            guard resultToken == "1/2-1/2", headers["Result"].map({ $0 == resultToken }) ?? true,
                let claim = game.drawClaims.first(where: { $0.pgnValue == value }),
                game.claimDraw(claim)
            else {
                throw PGNImportError.invalidHeader("EpsilonDrawClaim")
            }
        }

        // The marker is optional, but when supplied the preceding legal move
        // must actually have captured en passant.
        for index in line.enPassant {
            guard let before = game.position(atPly: index),
                before.legalMoves().contains(where: { $0.isEnPassant && $0.uci == game.moves[index].uci })
            else {
                throw PGNImportError.malformedMovetext
            }
        }

        let explicit = headers["EpsilonAdjudication"]
        // Old match entries used one generic timeout label for either outcome.
        let legacy = archivedAdjudication.flatMap { kind -> String? in
            if kind == "timeForfeit", archivedResult == "Timeout", resultToken == "1/2-1/2" {
                return "timeoutWithInsufficientMaterial"
            }
            return GameResult.pgnAdjudications.contains(kind) ? kind : nil
        }
        if let explicit, let legacy, explicit != legacy {
            throw PGNImportError.conflictingAdjudication
        }
        // Old local games could end on a claimable position. Let the library
        // verify the stored reason before sealing the native game with a score.
        let pendingClaim =
            game.result == nil && resultToken == "1/2-1/2" && explicit == nil && legacy == nil
            && headers["EpsilonDrawClaim"] == nil
            && (archivedResult == "Draw by threefold repetition." || archivedResult == "Draw by the fifty-move rule.")
        if game.result == nil, resultToken != "*", !pendingClaim {
            let winner: PieceColor? = resultToken == "1-0" ? .white : resultToken == "0-1" ? .black : nil
            switch explicit ?? legacy {
            case "resignation":
                guard let winner else { throw PGNImportError.conflictingAdjudication }
                game.resign(winner.opposite)
            case "resignationWithInsufficientMaterial":
                // A draw token has no winner. Resignation can happen off turn.
                game.resign(game.current.hasMatingMaterial(.white) ? .white : .black)
            case "drawAgreed": game.agreeDraw()
            case "timeForfeit", "timeoutWithInsufficientMaterial":
                game.flagFell(winner?.opposite ?? game.current.sideToMove)
            case nil: try game.recordScore(resultToken)
            default: throw PGNImportError.invalidHeader("EpsilonAdjudication")
            }
        }
        let actual = pendingClaim ? resultToken : (game.result?.pgnScore ?? "*")
        if let expected = explicit ?? legacy, game.adjudication?.kind != expected || actual != resultToken {
            throw PGNImportError.conflictingAdjudication
        }
        if line.score != nil || headers["Result"] != nil {
            guard actual == resultToken else { throw PGNImportError.invalidHeader("Result") }
        }
        game.pgnAnnotations = line.annotations
        return ImportedPGN(headers: headers, game: game, resultToken: actual)
    }

    private static func normalizeSAN(_ san: String) -> String {
        var value = san
        while let last = value.last, "+#!?".contains(last) { value.removeLast() }
        return value
    }

    private struct MainLine {
        var moves: [String] = []
        var annotations: [Int: [String]] = [:]
        var score: String?
        var enPassant: Set<Int> = []
        private let initialPly: Int
        private let legacyArchive: Bool
        private var legacyNumbering = false
        private var expectsMove = false

        init(_ text: Substring, start: Position, legacyArchive: Bool) throws {
            self.legacyArchive = legacyArchive
            initialPly = (start.fullmoveNumber - 1) * 2 + (start.sideToMove == .black ? 1 : 0)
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
                    let glyph = UInt8(digits)
                else { throw PGNImportError.malformedMovetext }
                annotations[moves.count, default: []].append("$\(glyph)")
                return
            }
            if PGNImporter.scores.contains(raw) {
                guard !expectsMove else { throw PGNImportError.malformedMovetext }
                score = raw
                return
            }
            if raw == "e.p." || raw == "ep" {
                guard !moves.isEmpty, !expectsMove, enPassant.insert(moves.count - 1).inserted else {
                    throw PGNImportError.malformedMovetext
                }
                return
            }
            var token = raw[...]
            let number = token.prefix { $0.isASCII && $0.isNumber }
            if token.dropFirst(number.count).first == "." {
                guard !expectsMove, let n = Int(number), n > 0 else { throw PGNImportError.malformedMovetext }
                token = token.dropFirst(number.count)
                let dots = token.prefix { $0 == "." }.count
                // The old writer emitted 1. before the first move and
                // numbered each subsequent pair regardless of the FEN.
                if moves.isEmpty, legacyArchive, initialPly != 0, n == 1, dots == 1 {
                    legacyNumbering = true
                }
                if legacyNumbering {
                    guard moves.count.isMultiple(of: 2), n == moves.count / 2 + 1, dots == 1 else {
                        throw PGNImportError.malformedMovetext
                    }
                } else {
                    let ply = initialPly + moves.count
                    guard n == ply / 2 + 1, dots == (ply.isMultiple(of: 2) ? 1 : 3) else {
                        throw PGNImportError.malformedMovetext
                    }
                }
                token = token.dropFirst(dots)
                expectsMove = true
                if token.isEmpty { return }
            }
            if legacyNumbering, moves.count.isMultiple(of: 2), !expectsMove {
                throw PGNImportError.malformedMovetext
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
            if token.hasSuffix("e.p.") {
                token = token.dropLast(4)
                enPassant.insert(moves.count)
            }
            moves.append(
                String(token).replacingOccurrences(of: "0-0-0", with: "O-O-O")
                    .replacingOccurrences(of: "0-0", with: "O-O"))
            expectsMove = false
        }
    }
}
