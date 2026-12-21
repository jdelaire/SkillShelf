import Darwin
import Foundation

public struct SkillBackup: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let folder: String
    public let date: Date
    public let path: String
    public let previousRevision: String
    public let installedRevision: String
}

public struct SkillInstallError: LocalizedError, Sendable, Equatable {
    public let message: String

    init(_ message: String) { self.message = message }

    public var errorDescription: String? { message }
}

public actor SkillInstaller {
    typealias Stager = @Sendable (String, String, String, URL) async throws -> String
    typealias LockWriter = @Sendable (Data, URL) throws -> Void

    private struct Installed {
        let lock: URL
        let entry: [String: Any]
        let directory: String
    }

    private struct Manifest {
        let backup: SkillBackup
        let updated: [String: Any]
        let entry: [String: Any]
    }

    let layout: Layout
    private let stage: Stager
    private let writeLock: LockWriter
    private let now: @Sendable () -> Date
    private var busy: Set<String> = []

    public init(layout: Layout) {
        let batch = SkillDownload.Batch()
        self.init(layout: layout, stage: { repo, directory, revision, destination in
            try await batch.stage(repo: repo, directory: directory, revision: revision, destination: destination)
        })
    }

    init(
        layout: Layout,
        stage: @escaping Stager,
        writeLock: @escaping LockWriter = { try $0.write(to: $1, options: .atomic) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.layout = layout
        self.stage = stage
        self.writeLock = writeLock
        self.now = now
    }

    var backupsRoot: String { layout.path("Library/Application Support/SkillShelf/Skill Backups") }

    public nonisolated static func eligible(_ row: SkillUpdate, layout: Layout) -> Bool {
        folder(for: row, layout: layout) != nil
    }

    static func folder(for row: SkillUpdate, layout: Layout) -> String? {
        guard row.status == .updateAvailable,
              let source = row.source, SkillUpdateChecker.isRepo(source),
              let installed = row.installedRevision, SkillUpdateChecker.isSHA(installed),
              let latest = row.latestRevision, SkillUpdateChecker.isSHA(latest),
              installed.lowercased() != latest.lowercased(),
              Paths.canonical(layout.agentsSkills) == layout.agentsSkills
        else { return nil }
        let folder = (row.id as NSString).lastPathComponent
        guard SkillUpdateChecker.isSafeComponent(folder),
              row.id == layout.agentsSkills + "/" + folder,
              isPlainDirectory(row.id)
        else { return nil }
        return folder
    }

    public func install(_ row: SkillUpdate) async throws {
        guard let folder = Self.folder(for: row, layout: layout),
              let source = row.source,
              let installed = row.installedRevision?.lowercased(),
              let latest = row.latestRevision?.lowercased()
        else { throw SkillInstallError("This skill cannot be updated automatically.") }
        guard busy.insert(folder).inserted else { throw SkillInstallError("This skill is already being changed.") }
        defer { busy.remove(folder) }

        let live = layout.agentsSkills + "/" + folder
        let original = try verifyInstalled(folder: folder, repo: source, revision: installed)
        if let url = row.url, url != SkillUpdateChecker.webURL(repo: source, directory: original.directory) {
            throw SkillInstallError("The source directory changed. Check for updates again.")
        }
        let work = try makeWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let staged = work.appendingPathComponent(folder)

        let commit = try await stage(source, original.directory, latest, staged)
        guard SkillUpdateChecker.isSHA(commit) else { throw SkillInstallError("The download did not report a valid revision.") }
        try validateTree(staged.path, revision: latest)

        let current = try verifyInstalled(folder: folder, repo: source, revision: installed)
        guard NSDictionary(dictionary: current.entry).isEqual(to: original.entry) else {
            throw SkillInstallError("The installation record changed during the download.")
        }
        var updated = current.entry
        updated["skillFolderHash"] = latest
        updated["commit"] = commit
        updated["updatedAt"] = Self.timestamp(now())

        let backup = try createBackup(
            folder: folder, name: row.name, live: live, previous: installed, installed: latest, entry: current.entry, updated: updated
        )
        do {
            _ = try verifyInstalled(folder: folder, repo: source, revision: installed)
            try swap(live: live, replacement: staged.path, folder: folder, lock: current.lock, expected: current.entry, replacing: updated)
        } catch {
            if (error as? SkillInstallError)?.message != Self.undoFailed {
                try? FileManager.default.removeItem(atPath: backup)
            }
            throw error
        }
    }

    static let undoFailed = "Updating failed and the previous folder could not be put back. Restore it from Skill Backups."

    public func backups() -> [SkillBackup] {
        manifests().map(\.backup).sorted { $0.date > $1.date }
    }

    public func rollback(_ backup: SkillBackup) throws {
        guard let manifest = manifest(at: backup.path), manifest.backup == backup else {
            throw SkillInstallError("This backup could not be read.")
        }
        let folder = manifest.backup.folder
        guard busy.insert(folder).inserted else { throw SkillInstallError("This skill is already being changed.") }
        defer { busy.remove(folder) }

        let newest = manifests().filter { $0.backup.folder == folder }.max { $0.backup.date < $1.backup.date }
        guard newest?.backup.path == manifest.backup.path else {
            throw SkillInstallError("Only the most recent backup of a skill can be restored.")
        }
        guard Paths.canonical(layout.agentsSkills) == layout.agentsSkills else {
            throw SkillInstallError("The skills folder is a link.")
        }
        let live = layout.agentsSkills + "/" + folder
        guard Self.isPlainDirectory(live) else { throw SkillInstallError("The installed skill folder is missing or a link.") }
        let (lock, entry) = try readEntry(folder: folder)
        guard NSDictionary(dictionary: entry).isEqual(to: manifest.updated) else {
            throw SkillInstallError("The installation record changed after this backup was made.")
        }
        guard !Self.containsGit(live), GitTree.hash(directory: live) == manifest.backup.installedRevision else {
            throw SkillInstallError("The skill has local changes.")
        }

        let saved = manifest.backup.path + "/skill"
        try validateTree(saved, revision: manifest.backup.previousRevision)
        let work = try makeWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let staged = work.appendingPathComponent(folder).path
        try FileManager.default.copyItem(atPath: saved, toPath: staged)
        try validateTree(staged, revision: manifest.backup.previousRevision)

        _ = try verifyInstalled(folder: folder, repo: entry["source"] as? String ?? "", revision: backup.installedRevision)
        try swap(live: live, replacement: staged, folder: folder, lock: lock, expected: entry, replacing: manifest.entry)
        try? FileManager.default.removeItem(atPath: manifest.backup.path)
    }

    private func verifyInstalled(folder: String, repo: String, revision: String) throws -> Installed {
        guard Paths.canonical(layout.agentsSkills) == layout.agentsSkills else {
            throw SkillInstallError("The skills folder is a link.")
        }
        let live = layout.agentsSkills + "/" + folder
        guard Self.isPlainDirectory(live) else { throw SkillInstallError("The installed skill folder is missing or a link.") }
        let (lock, entry) = try readEntry(folder: folder)
        guard entry["sourceType"] as? String == "github",
              entry["source"] as? String == repo,
              let skillPath = entry["skillPath"] as? String,
              let directory = SkillUpdateChecker.skillDirectory(skillPath),
              (entry["skillFolderHash"] as? String)?.lowercased() == revision
        else { throw SkillInstallError("The skill's installation record changed.") }
        guard Self.isRegularFile(live + "/SKILL.md") else { throw SkillInstallError("SKILL.md is missing or linked.") }
        guard !Self.containsGit(live) else { throw SkillInstallError("The skill folder contains a Git repository.") }
        guard GitTree.hash(directory: live) == revision else { throw SkillInstallError("The skill has local changes.") }
        return Installed(lock: lock, entry: entry, directory: directory)
    }

    private func readEntry(folder: String) throws -> (URL, [String: Any]) {
        guard let path = Paths.canonical(layout.agentsLock), path == layout.agentsLock, Self.isRegularFile(path),
              let data = FileManager.default.contents(atPath: path),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let skills = root["skills"] as? [String: Any],
              let entry = skills[folder] as? [String: Any]
        else { throw SkillInstallError("The skill has no installation record.") }
        return (URL(fileURLWithPath: path), entry)
    }

    private func validateTree(_ path: String, revision: String) throws {
        guard Self.isPlainDirectory(path),
              Self.isRegularFile(path + "/SKILL.md"),
              !Self.containsGit(path),
              GitTree.hash(directory: path) == revision
        else { throw SkillInstallError("The files do not match the expected version.") }
    }

    private func swap(
        live: String, replacement: String, folder: String, lock: URL,
        expected: [String: Any], replacing entry: [String: Any]
    ) throws {
        guard renamex_np(replacement, live, UInt32(RENAME_SWAP)) == 0 else {
            throw SkillInstallError("Could not replace the skill folder: \(String(cString: strerror(errno))).")
        }
        do {
            guard let data = FileManager.default.contents(atPath: lock.path),
                  var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var skills = root["skills"] as? [String: Any],
                  let current = skills[folder] as? [String: Any],
                  NSDictionary(dictionary: current).isEqual(to: expected)
            else { throw SkillInstallError("The installation record changed while updating.") }
            skills[folder] = entry
            root["skills"] = skills
            var output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            output.append(0x0A)
            try writeLock(output, lock)
        } catch {
            guard renamex_np(replacement, live, UInt32(RENAME_SWAP)) == 0 else {
                throw SkillInstallError(Self.undoFailed)
            }
            throw error
        }
    }

    private func createBackup(folder: String, name: String, live: String, previous: String, installed: String, entry: [String: Any], updated: [String: Any]) throws -> String {
        let date = now()
        let directory = backupsRoot + "/" + folder + "/" + "\(Int64(date.timeIntervalSince1970 * 1000))-\(UUID().uuidString)"
        let files = FileManager.default
        try files.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try files.copyItem(atPath: live, toPath: directory + "/skill")
            guard GitTree.hash(directory: directory + "/skill") == previous else {
                throw SkillInstallError("The backup does not match the installed skill.")
            }
            let manifest: [String: Any] = [
                "version": 1, "name": name, "folder": folder, "date": date.timeIntervalSince1970,
                "previousRevision": previous, "installedRevision": installed, "lockEntry": entry, "updatedEntry": updated,
            ]
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: directory + "/manifest.json"), options: .atomic)
        } catch {
            try? files.removeItem(atPath: directory)
            throw error
        }
        return directory
    }

    private func manifests() -> [Manifest] {
        let files = FileManager.default
        guard let folders = try? files.contentsOfDirectory(atPath: backupsRoot) else { return [] }
        return folders.flatMap { folder -> [Manifest] in
            let parent = backupsRoot + "/" + folder
            guard let items = try? files.contentsOfDirectory(atPath: parent) else { return [] }
            return items.compactMap { manifest(at: parent + "/" + $0) }
        }
    }

    private func manifest(at path: String) -> Manifest? {
        guard let root = Paths.canonical(backupsRoot), Paths.canonical(path) == path,
              Self.isPlainDirectory(path),
              let data = FileManager.default.contents(atPath: path + "/manifest.json"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["version"] as? Int == 1,
              let name = json["name"] as? String,
              let folder = json["folder"] as? String, SkillUpdateChecker.isSafeComponent(folder),
              (path as NSString).deletingLastPathComponent == root + "/" + folder,
              let seconds = json["date"] as? Double,
              let previous = json["previousRevision"] as? String, SkillUpdateChecker.isSHA(previous),
              let installed = json["installedRevision"] as? String, SkillUpdateChecker.isSHA(installed),
              let entry = json["lockEntry"] as? [String: Any],
              let updated = json["updatedEntry"] as? [String: Any],
              (entry["skillFolderHash"] as? String)?.lowercased() == previous,
              updated["skillFolderHash"] as? String == installed,
              ["source", "sourceType", "skillPath"].allSatisfy({ entry[$0] as? String == updated[$0] as? String })
        else { return nil }
        let backup = SkillBackup(
            id: path, name: name, folder: folder, date: Date(timeIntervalSince1970: seconds), path: path,
            previousRevision: previous.lowercased(), installedRevision: installed.lowercased()
        )
        return Manifest(backup: backup, updated: updated, entry: entry)
    }

    private func makeWorkDirectory() throws -> URL {
        let url = URL(fileURLWithPath: layout.path(".agents/.skillshelf-\(UUID().uuidString)"))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func isPlainDirectory(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    static func containsGit(_ path: String) -> Bool {
        guard let items = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil) else { return true }
        for case let url as URL in items where url.lastPathComponent == ".git" { return true }
        return false
    }
}
