import Foundation
import SwiftUI
import WebKit

struct GameProject: Codable, Identifiable, Equatable {
    let id: UUID
    let title: String
    let entry: [String]
    let imported: Date
}

struct ProjectStorage {
    let base: URL
    let fm = FileManager.default

    static func defaultStorage() throws -> Self {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        var root = support.appendingPathComponent("GameBoxProjects", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return Self(base: root)
    }

    func directory(_ id: UUID) -> URL { base.appendingPathComponent(id.uuidString, isDirectory: true) }
    func content(_ id: UUID) -> URL { directory(id).appendingPathComponent("content", isDirectory: true) }

    func list() throws -> [GameProject] {
        try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            .compactMap { folder in
                guard let id = UUID(uuidString: folder.lastPathComponent),
                      let attrs = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      attrs.isDirectory == true, attrs.isSymbolicLink != true,
                      let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
                      let project = try? JSONDecoder().decode(GameProject.self, from: data),
                      project.id == id,
                      let policyURL = try? GameSecurityPolicy(gameID: id).url(for: project.entry),
                      (try? GameSecurityPolicy(gameID: id).resolve(policyURL, in: content(id))) != nil else { return nil }
                return project
            }
            .sorted { $0.imported > $1.imported }
    }

    func importProject(from source: URL, titleOverride: String? = nil) throws -> GameProject {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<GameProject, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { coordinated in
            result = Result { try copyProject(coordinated, titleOverride: titleOverride) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw GameBoxError.invalidFolder }
        return try result.get()
    }

    private func copyProject(_ source: URL, titleOverride: String?) throws -> GameProject {
        let id = UUID()
        let folder = directory(id)
        let dest = content(id)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        do {
            var count = 0, bytes: Int64 = 0
            let attrs = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard attrs.isSymbolicLink != true else { throw GameBoxError.denied("Symbolic links cannot be imported.") }
            let entry: [String]
            if attrs.isDirectory == true {
                try copyDirectory(source, to: dest, depth: 0, count: &count, bytes: &bytes)
                let names = try fm.contentsOfDirectory(atPath: dest.path).sorted()
                guard let name = names.first(where: { $0.lowercased() == "index.html" }) ??
                      names.first(where: { $0.lowercased() == "index.htm" }) else { throw GameBoxError.missingEntry }
                entry = [name]
            } else if attrs.isRegularFile == true, ["html", "htm"].contains(source.pathExtension.lowercased()) {
                try copyFile(source, to: dest.appendingPathComponent("index.html"), count: &count, bytes: &bytes)
                entry = ["index.html"]
            } else { throw GameBoxError.invalidFolder }
            let policy = GameSecurityPolicy(gameID: id)
            let url = try policy.resolve(policy.url(for: entry), in: dest)
            _ = try policy.protectedHTML(Data(contentsOf: url))
            let title = titleOverride ?? (attrs.isDirectory == true ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent)
            let project = GameProject(id: id, title: String(title.prefix(100)), entry: entry, imported: Date())
            try JSONEncoder().encode(project).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
            return project
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    private func copyDirectory(_ source: URL, to dest: URL, depth: Int,
                               count: inout Int, bytes: inout Int64) throws {
        guard depth < GameSecurityPolicy.maxDepth else { throw GameBoxError.denied("Project is nested too deeply.") }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) {
            let name = child.lastPathComponent
            guard GameSecurityPolicy.validComponent(name) else { throw GameBoxError.denied("Invalid filename.") }
            let attrs = try child.resourceValues(forKeys: keys)
            guard attrs.isSymbolicLink != true else { throw GameBoxError.denied("Project contains a symbolic link.") }
            let target = dest.appendingPathComponent(name)
            if attrs.isDirectory == true {
                try countEntry(&count)
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
                try copyDirectory(child, to: target, depth: depth + 1, count: &count, bytes: &bytes)
            } else if attrs.isRegularFile == true {
                try copyFile(child, to: target, count: &count, bytes: &bytes)
            } else { throw GameBoxError.denied("Only regular files and folders can be imported.") }
        }
    }

    private func countEntry(_ count: inout Int) throws {
        count += 1
        guard count <= GameSecurityPolicy.maxEntries else { throw GameBoxError.denied("Too many project files.") }
    }

    private func copyFile(_ source: URL, to dest: URL, count: inout Int, bytes: inout Int64) throws {
        try countEntry(&count)
        let attrs = try fm.attributesOfItem(atPath: source.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber,
              size.int64Value >= 0, size.int64Value <= Int64(GameSecurityPolicy.maxFileBytes) else {
            throw GameBoxError.denied("Each project resource must be a regular file of at most 64 MiB.")
        }
        bytes += size.int64Value
        guard bytes <= Int64(GameSecurityPolicy.maxProjectBytes) else { throw GameBoxError.denied("Project exceeds 256 MiB.") }
        // Copy by value; never intentionally preserve source aliases, links or metadata.
        let data = try Data(contentsOf: source)
        guard data.count == size.intValue else { throw GameBoxError.denied("File changed during import. Try again.") }
        try data.write(to: dest, options: .atomic)
    }

    func remove(_ project: GameProject) throws { try fm.removeItem(at: directory(project.id)) }
}

@MainActor
final class GameLibrary: ObservableObject {
    @Published private(set) var projects: [GameProject] = []
    @Published private(set) var busy = false
    @Published var message: String?
    private var storage: ProjectStorage?

    init() {
        do {
            let store = try ProjectStorage.defaultStorage()
            storage = store
            projects = try store.list()
        } catch { message = error.localizedDescription }
    }

    func root(for project: GameProject) -> URL? { storage?.content(project.id) }

    func importURL(_ url: URL, title: String? = nil) {
        guard let storage, !busy else { return }
        busy = true
        let scoped = url.startAccessingSecurityScopedResource()
        Task {
            defer {
                busy = false
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                // Copy in the background, retaining picker access until finished.
                let project = try await Task.detached(priority: .userInitiated) {
                    try storage.importProject(from: url, titleOverride: title)
                }.value
                projects.insert(project, at: 0)
            } catch { message = error.localizedDescription }
        }
    }

    func delete(_ project: GameProject) {
        guard let storage, !busy else { return }
        do {
            try storage.remove(project)
            projects.removeAll { $0.id == project.id }
            WKWebsiteDataStore.remove(forIdentifier: project.id) { [weak self] error in
                if let error {
                    Task { @MainActor in self?.message = "Project removed, but saved game data could not be removed: \(error.localizedDescription)" }
                }
            }
        } catch { message = error.localizedDescription }
    }

    func installDemo() {
        guard let url = Bundle.main.url(forResource: "Demo", withExtension: nil) else {
            message = "Bundled demo was not found."; return
        }
        importURL(url, title: String(localized: "Orbit Tap"))
    }

    func installDiagnostic() {
        guard let url = Bundle.main.url(forResource: "LocalHTML-Diagnostic", withExtension: "html") else {
            message = "Bundled diagnostic was not found."; return
        }
        importURL(url, title: "Parent Network Diagnostic")
    }

    func installSecurityDiagnostic() {
        guard let url = Bundle.main.url(forResource: "GameBox-Security-Diagnostic", withExtension: "html") else {
            message = "Bundled security diagnostic was not found."; return
        }
        importURL(url, title: "Extended Security Diagnostic")
    }
}
