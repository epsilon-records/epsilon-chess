#if os(macOS)
import Foundation
import XCTest
@testable import EpsilonChessApp

final class TournamentToolsTests: XCTestCase {
    private let files = FileManager.default
    private let suite = UUID().uuidString
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private var root: URL {
        files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(suite)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        if files.fileExists(atPath: root.path) { try files.removeItem(at: root) }
    }

    @discardableResult
    private func install(_ relative: String, mode: Int = 0o755) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: url)
        try files.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }

    private func find(_ tool: TournamentTool) -> String {
        tool.selection(defaults: defaults, bundle: root.appendingPathComponent("Chess.app"), root: root)
    }

    @MainActor
    func testCuteChessReceivesLiteralExecutablePaths() {
        let match = EngineTournamentController(defaults: defaults, bundle: root)
        let pgn = root.appendingPathComponent("Match Results/game.pgn")
        for engine in ["/bin/epsilon-engine", "/Applications/Epsilon Chess.app/Contents/MacOS/epsilon-engine"] {
            for opponent in ["/usr/local/bin/stockfish", "/Custom Engines/Stockfish 17"] {
                match[.epsilon] = engine
                match[.opponent] = opponent
                let args = match.tournamentArguments(pgn: pgn)
                XCTAssertEqual(Array(args.prefix(8)), [
                    "-engine", "name=Epsilon", "cmd=\(engine)", "proto=uci",
                    "-engine", "name=Opponent", "cmd=\(opponent)", "proto=uci"
                ])
                XCTAssertTrue(args.contains(pgn.path))
            }
        }
    }

    func testFinderLocationsAndInvalidOverrides() throws {
        XCTAssertEqual(find(.opponent), "")
        let invalid = try install("usr/local/bin/stockfish", mode: 0o644)
        defaults.set(invalid.path, forKey: "match.opponentPath")
        let fish = try install("opt/homebrew/bin/stockfish")
        let cli = try install("usr/local/bin/cutechess-cli")
        XCTAssertEqual(find(.opponent), fish.path)
        XCTAssertNil(defaults.string(forKey: "match.opponentPath"))
        XCTAssertEqual(find(.cuteChess), cli.path)
        try files.removeItem(at: cli)
        let appCLI = try install("Applications/Cute Chess.app/Contents/MacOS/cutechess-cli")
        XCTAssertEqual(find(.cuteChess), appCLI.path)
        XCTAssertFalse(TournamentTool.executable(root.path))
        XCTAssertFalse(TournamentTool.executable("stockfish"))
    }

    func testHomebrewLinksStayInsidePrefix() throws {
        let target = try install("opt/homebrew/Cellar/stockfish/17/bin/stockfish")
        let link = root.appendingPathComponent("opt/homebrew/bin/stockfish")
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertEqual(find(.opponent), link.path)
        try files.removeItem(at: link)
        let outside = try install("Downloads/stockfish")
        try files.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertEqual(find(.opponent), "")
    }

    func testBundleRelocationAndExplicitSelections() throws {
        let helper = "Contents/MacOS/epsilon-engine"
        let first = try install("Chess.app/" + helper)
        XCTAssertEqual(find(.epsilon), first.path)
        XCTAssertNil(defaults.string(forKey: "match.epsilonPath"))
        let moved = root.appendingPathComponent("New Location.app")
        try files.moveItem(at: root.appendingPathComponent("Chess.app"), to: moved)
        defaults.set(first.path, forKey: "match.epsilonPath")
        XCTAssertEqual(TournamentTool.epsilon.selection(defaults: defaults, bundle: moved),
                       moved.appendingPathComponent(helper).path)
        XCTAssertNil(defaults.string(forKey: "match.epsilonPath"))
        let custom = try install("My Tools/Custom UCI")
        try install("usr/local/bin/stockfish")
        for tool in TournamentTool.allCases {
            defaults.set(custom.path, forKey: tool.key)
            XCTAssertEqual(find(tool), custom.path)
        }
    }
}
#endif
