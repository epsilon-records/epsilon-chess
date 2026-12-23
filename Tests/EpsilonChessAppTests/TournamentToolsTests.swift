#if os(macOS)
import Darwin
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
        tool.selection(defaults: defaults, bundle: root.appendingPathComponent("Chess.app"), root: root)?.path ?? ""
    }

    private func resolvedPath(_ file: URL) throws -> String {
        let resolved = try XCTUnwrap(realpath(file.path, nil))
        defer { free(resolved) }
        return String(cString: resolved)
    }

    func testDirectoryAliasIsPinnedAtDiscovery() throws {
        let helper = "Contents/MacOS/epsilon-engine"
        let engine = try install("Original/Chess.app/" + helper)
        try install("Replacement/Chess.app/" + helper)
        let alias = root.appendingPathComponent("Current", isDirectory: true)
        try files.createSymbolicLink(atPath: alias.path, withDestinationPath: "Original")
        let bundle = alias.appendingPathComponent("Chess.app", isDirectory: true)
        let selection = try XCTUnwrap(TournamentTool.epsilon.selection(defaults: defaults, bundle: bundle))
        XCTAssertEqual(selection.path, bundle.appendingPathComponent(helper).path)
        XCTAssertEqual(selection.launchPath, try resolvedPath(engine))

        try files.removeItem(atPath: alias.path)
        try files.createSymbolicLink(atPath: alias.path, withDestinationPath: "Replacement")
        XCTAssertNil(selection.launchPath)
    }

    func testRedirectedHomebrewPrefixIsRejected() throws {
        try install("opt/homebrew-other/bin/stockfish")
        let prefix = root.appendingPathComponent("opt/homebrew", isDirectory: true)
        try files.createSymbolicLink(atPath: prefix.path, withDestinationPath: "homebrew-other")
        XCTAssertTrue(files.isExecutableFile(atPath: prefix.appendingPathComponent("bin/stockfish").path))
        XCTAssertEqual(find(.opponent), "")
    }

    @MainActor
    func testAutomaticLinksAreRevalidatedBeforeStart() throws {
        let bundle = root.appendingPathComponent("Epsilon Chess.app")
        let fixtures: [(TournamentTool, String, String)] = [
            (.epsilon, "Epsilon Chess.app/Contents/MacOS/epsilon-engine", "Epsilon Chess.app/Contents/Real Engine"),
            (.opponent, "opt/homebrew/bin/stockfish", "opt/homebrew/Cellar/Stockfish 17"),
            (.cuteChess, "usr/local/bin/cutechess-cli", "usr/local/Cellar/Cute Chess"),
        ]
        for (_, alias, target) in fixtures {
            let link = root.appendingPathComponent(alias)
            try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: link, withDestinationURL: install(target))
        }
        let match = EngineTournamentController(defaults: defaults, bundle: bundle, root: root)
        let pgn = root.appendingPathComponent("game.pgn")
        let outside = try install("Downloads/Other Tool")
        for (tool, alias, target) in fixtures {
            let link = root.appendingPathComponent(alias)
            let executable = root.appendingPathComponent(target)
            let resolved = try resolvedPath(executable)
            XCTAssertEqual(match[tool], link.path)
            let launch = try XCTUnwrap(match.launchConfiguration(pgn: pgn))
            if tool == .cuteChess {
                XCTAssertEqual(launch.executable.path, resolved)
            } else {
                XCTAssertTrue(launch.arguments.contains("cmd=\(resolved)"))
            }

            try files.removeItem(at: link)
            try files.createSymbolicLink(at: link, withDestinationURL: outside)
            XCTAssertTrue(files.isExecutableFile(atPath: link.path))
            XCTAssertFalse(match.toolsReady)
            XCTAssertNil(match.launchConfiguration(pgn: pgn))
            match.start()
            XCTAssertNotNil(match.error)
            XCTAssertNil(match.lastPGN)
            XCTAssertFalse(match.isRunning)

            // An explicit choice is allowed outside discovery roots. Auto restores containment.
            match[tool] = outside.path
            XCTAssertEqual(match.launchPath(tool), outside.path)
            XCTAssertTrue(match.toolsReady)
            try files.removeItem(at: link)
            try files.createSymbolicLink(at: link, withDestinationURL: executable)
            match.automatic(tool)
            XCTAssertEqual(match.launchPath(tool), resolved)
        }
    }

    @MainActor
    func testCuteChessReceivesLiteralExecutablePaths() throws {
        let match = EngineTournamentController(defaults: defaults, bundle: root, root: root)
        let pgn = root.appendingPathComponent("Match Results/game.pgn")
        match[.cuteChess] = try install("Custom CLI/cutechess-cli").path
        let engines = try [
            install("bin/epsilon-engine").path,
            install("Epsilon Chess.app/Contents/MacOS/epsilon-engine").path,
        ]
        let opponents = try [install("usr/local/bin/stockfish").path, install("Custom Engines/Stockfish 17").path]
        for engine in engines {
            for opponent in opponents {
                match[.epsilon] = engine
                match[.opponent] = opponent
                let args = try XCTUnwrap(match.launchConfiguration(pgn: pgn)).arguments
                XCTAssertEqual(
                    Array(args.prefix(8)),
                    [
                        "-engine", "name=Epsilon", "cmd=\(engine)", "proto=uci",
                        "-engine", "name=Opponent", "cmd=\(opponent)", "proto=uci",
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
        XCTAssertNil(TournamentSelection(manual: root.path).launchPath)
        XCTAssertNil(TournamentSelection(manual: "stockfish").launchPath)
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
        XCTAssertEqual(
            TournamentTool.epsilon.selection(defaults: defaults, bundle: moved)?.path,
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
