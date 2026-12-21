import XCTest
@testable import GameBox

final class StorageTests: XCTestCase {
    func testImportCopiesSeparateProjects() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let original = root.appendingPathComponent("source")
        let base = root.appendingPathComponent("library")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try Data("<h1>one</h1>".utf8).write(to: original.appendingPathComponent("index.html"))
        try Data("console.log('local')".utf8).write(to: original.appendingPathComponent("game.js"))
        let storage = ProjectStorage(base: base)
        let a = try storage.importProject(from: original)
        let b = try storage.importProject(from: original)
        XCTAssertNotEqual(a.id,b.id)
        XCTAssertEqual(try storage.list().count,2)
        XCTAssertNotEqual(storage.content(a.id), storage.content(b.id))
        let privateFile = storage.content(a.id).appendingPathComponent("game.js")
        try fm.removeItem(at: original)
        XCTAssertTrue(fm.fileExists(atPath: privateFile.path))
        try storage.remove(a)
        XCTAssertEqual(try storage.list().map(\.id), [b.id])
    }

    func testRejectSymlinkAndCleanPartialImport() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source"), base = root.appendingPathComponent("library")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let html = source.appendingPathComponent("index.html")
        try Data("<h1>one</h1>".utf8).write(to: html)
        try fm.createSymbolicLink(at: source.appendingPathComponent("alias"), withDestinationURL: html)
        let storage = ProjectStorage(base: base)
        XCTAssertThrowsError(try storage.importProject(from: source))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: base.path).isEmpty)
    }
}
