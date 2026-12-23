#if os(macOS)
import XCTest
@testable import EpsilonChessApp

final class StockfishInstallTests: XCTestCase {
    private let fixtureHash = "f16d05ec6b29248d2c61adb1e9263f78e4f7bace1b955014a2d17872cfe4064d"

    private func withFixture(_ check: (ManagedStockfish) throws -> Void) throws {
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        try check(ManagedStockfish(directory: root, hash: fixtureHash))
    }

    private var files: FileManager { .default }

    func testMissingEngineUnderRedirectedParentIsBlockedBeforeStaging() throws {
        for redirectApp in [true, false] {
            try withFixture { fixture in
                let outside = fixture.directory.appending(path: "outside")
                let app = fixture.directory.appending(path: "app")
                let engines = app.appending(path: "Engines")
                try files.createDirectory(at: outside, withIntermediateDirectories: false)
                if !redirectApp { try files.createDirectory(at: app, withIntermediateDirectories: false) }
                try files.createSymbolicLink(at: redirectApp ? app : engines, withDestinationURL: outside)
                let sentinel = outside.appending(path: "keep")
                try Data("keep".utf8).write(to: sentinel)
                let managed = ManagedStockfish(directory: engines, hash: fixtureHash)
                if case .blocked = managed.state() {} else { XCTFail("Offered install through a redirected parent") }
                XCTAssertThrowsError(
                    try managed.install { output in
                        XCTFail("Staging began outside the installation")
                        try output.write(contentsOf: Data("fixture".utf8))
                    })
                XCTAssertEqual(try files.contentsOfDirectory(atPath: outside.path), ["keep"])
                XCTAssertEqual(try Data(contentsOf: sentinel), Data("keep".utf8))
            }
        }
    }

    func testFirstInstallCreatesMissingDirectoriesAndNeverOverwrites() throws {
        try withFixture { fixture in
            let root = fixture.directory.appending(path: "app/Engines")
            let managed = ManagedStockfish(directory: root, hash: fixtureHash)
            XCTAssertEqual(managed.state(), .missing)
            XCTAssertFalse(files.fileExists(atPath: root.path))
            XCTAssertThrowsError(try managed.install { try $0.write(contentsOf: Data("invalid".utf8)) })
            XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), [])
            try managed.install { output in
                // Match tar's Process.standardOutput path using known fixture bytes.
                let writer = Process()
                writer.executableURL = URL(fileURLWithPath: "/usr/bin/printf")
                writer.arguments = ["fixture"]
                writer.standardOutput = output
                try writer.run()
                writer.waitUntilExit()
                XCTAssertEqual(writer.terminationStatus, 0)
            }
            XCTAssertEqual(managed.state(), .installed)
            XCTAssertTrue(files.isExecutableFile(atPath: managed.file.path))
            XCTAssertThrowsError(try managed.install { try $0.write(contentsOf: Data("fixture".utf8)) })
            XCTAssertEqual(try Data(contentsOf: managed.file), Data("fixture".utf8))
            XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), ["stockfish-19"])
            try managed.uninstall()
        }
    }

    func testPublicationCannotReplaceLateDestination() throws {
        try withFixture { managed in
            XCTAssertThrowsError(
                try managed.install { output in
                    try output.write(contentsOf: Data("fixture".utf8))
                    try Data("keep".utf8).write(to: managed.file)
                })
            XCTAssertEqual(try Data(contentsOf: managed.file), Data("keep".utf8))
            XCTAssertEqual(try files.contentsOfDirectory(atPath: managed.directory.path), ["stockfish-19"])
        }
    }

    func testRedirectDuringExtractionCannotPublishOrLeaveStagingFiles() throws {
        try withFixture { fixture in
            let root = fixture.directory.appending(path: "app/Engines")
            let moved = fixture.directory.appending(path: "moved")
            let outside = fixture.directory.appending(path: "outside")
            try files.createDirectory(at: outside, withIntermediateDirectories: false)
            let managed = ManagedStockfish(directory: root, hash: fixtureHash)
            XCTAssertThrowsError(
                try managed.install { output in
                    try files.moveItem(at: root, to: moved)
                    try files.createSymbolicLink(at: root, withDestinationURL: outside)
                    try output.write(contentsOf: Data("fixture".utf8))
                })
            XCTAssertEqual(try files.contentsOfDirectory(atPath: outside.path), [])
            XCTAssertEqual(try files.contentsOfDirectory(atPath: moved.path), [])
        }
    }

    func testUninstallRejectsDirectoryWithoutRemovingContents() throws {
        try withFixture { managed in
            try files.createDirectory(at: managed.file, withIntermediateDirectories: false)
            let sentinel = managed.file.appending(path: "keep")
            try Data("keep".utf8).write(to: sentinel)
            XCTAssertThrowsError(try managed.uninstall())
            XCTAssertEqual(try Data(contentsOf: sentinel), Data("keep".utf8))
        }
    }

    func testUninstallRejectsUnrelatedRegularFile() throws {
        try withFixture { managed in
            try Data("unrelated".utf8).write(to: managed.file)
            XCTAssertThrowsError(try managed.uninstall())
            XCTAssertEqual(try Data(contentsOf: managed.file), Data("unrelated".utf8))
        }
    }

    func testUninstallRejectsSymlinkEvenToMatchingBytes() throws {
        try withFixture { managed in
            let target = managed.directory.appending(path: "keep")
            try Data("fixture".utf8).write(to: target)
            try files.createSymbolicLink(at: managed.file, withDestinationURL: target)
            XCTAssertThrowsError(try managed.uninstall())
            XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: managed.file.path), target.path)
            XCTAssertEqual(try Data(contentsOf: target), Data("fixture".utf8))
        }
    }

    func testUninstallRejectsHardLinkedFileAndRedirectedDirectory() throws {
        try withFixture { managed in
            let target = managed.directory.appending(path: "keep")
            try Data("fixture".utf8).write(to: target)
            try files.linkItem(at: target, to: managed.file)
            XCTAssertThrowsError(try managed.uninstall())
            XCTAssertTrue(files.fileExists(atPath: managed.file.path))
            try files.removeItem(at: managed.file)
            try Data("fixture".utf8).write(to: managed.file)
            let alias = managed.directory.appending(path: "redirect")
            try files.createSymbolicLink(at: alias, withDestinationURL: managed.directory)
            let redirected = ManagedStockfish(directory: alias, hash: fixtureHash)
            XCTAssertThrowsError(try redirected.uninstall())
            let nested = managed.directory.appending(path: "Engines")
            try files.createDirectory(at: nested, withIntermediateDirectories: false)
            let nestedFile = nested.appending(path: managed.file.lastPathComponent)
            try Data("fixture".utf8).write(to: nestedFile)
            let parentAlias = ManagedStockfish(directory: alias.appending(path: "Engines"), hash: fixtureHash)
            XCTAssertThrowsError(try parentAlias.uninstall())
            XCTAssertEqual(try Data(contentsOf: nestedFile), Data("fixture".utf8))
            XCTAssertEqual(try Data(contentsOf: managed.file), Data("fixture".utf8))
        }
    }

    func testUninstallRemovesOnlyVerifiedFile() throws {
        try withFixture { managed in
            try Data("fixture".utf8).write(to: managed.file)
            XCTAssertEqual(managed.state(), .installed)
            try managed.uninstall()
            XCTAssertEqual(managed.state(), .missing)
            XCTAssertFalse(files.fileExists(atPath: managed.file.path))
        }
    }

    @MainActor
    func testTournamentRejectsReplacedManagedExecutableInEverySlot() throws {
        try withFixture { managed in
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let root = managed.directory
            let controller = EngineTournamentController(defaults: defaults, bundle: root, root: root, managed: managed)
            let other = root.appending(path: "tool")
            let alias = root.appending(path: "alias")
            let pgn = root.appending(path: "out.pgn")
            for file in [managed.file, other] {
                try Data("fixture".utf8).write(to: file)
                try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            }
            try files.createSymbolicLink(at: alias, withDestinationURL: managed.file)
            for tool in TournamentTool.allCases { controller[tool] = other.path }
            for tool in TournamentTool.allCases {
                for selection in [managed.file, alias] {
                    controller[tool] = selection.path
                    try Data("fixture".utf8).write(to: managed.file)
                    XCTAssertNotNil(controller.launchConfiguration(pgn: pgn))
                    try Data("changed".utf8).write(to: managed.file)
                    XCTAssertTrue(controller.toolsReady)
                    XCTAssertNil(controller.launchConfiguration(pgn: pgn))
                    XCTAssertTrue(controller.error?.contains("checksum") == true)
                }
                controller[tool] = other.path
            }
        }
    }

    func testInvalidArchiveCannotPublishOrReplaceAnEngine() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: Stockfish.binary.lastPathComponent)
        try Data("invalid".utf8).write(to: file)
        XCTAssertThrowsError(try Stockfish.install(file, into: root)) {
            XCTAssertTrue($0.localizedDescription.contains("checksum"))
        }
        XCTAssertThrowsError(try Stockfish.verify(file, hash: Stockfish.binaryHash))
        XCTAssertEqual(try Data(contentsOf: file), Data("invalid".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)
    }
}
#endif
