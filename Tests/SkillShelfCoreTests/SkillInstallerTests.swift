import Foundation
import Testing
@testable import SkillShelfCore

private let commitSHA = String(repeating: "d", count: 40)

@Suite struct SkillInstallerTests {
    @Test func installUpdatesFolderAndLockThenRollbackRestoresBoth() async throws {
        let setup = try Setup()
        defer { setup.fixture.remove() }
        let original = try setup.lockJSON()
        let installer = SkillInstaller(layout: setup.layout, stage: setup.stager())

        try await installer.install(setup.row(from: setup.v0, to: setup.v1))

        #expect(GitTree.hash(directory: setup.live) == setup.v1)
        #expect(try String(contentsOfFile: setup.fixture.layout.path(".claude/skills/demo/SKILL.md"), encoding: .utf8).contains("Version 1"))
        let lock = try setup.lockJSON()
        let entry = try #require((lock["skills"] as? [String: Any])?["demo"] as? [String: Any])
        #expect(entry["skillFolderHash"] as? String == setup.v1)
        #expect(entry["sourceUrl"] as? String == "https://github.com/owner/repo.git")
        #expect(lock["version"] as? Int == 3)
        #expect(entry["commit"] as? String == commitSHA)
        let other = try #require((lock["skills"] as? [String: Any])?["other"] as? NSDictionary)
        let before = try #require((original["skills"] as? [String: Any])?["other"] as? NSDictionary)
        #expect(other == before)
        let backups = await installer.backups()
        #expect(backups.count == 1)
        #expect(backups.first?.previousRevision == setup.v0)
        #expect(backups.first?.installedRevision == setup.v1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: setup.layout.path(".agents")).allSatisfy { !$0.hasPrefix(".skillshelf-") })

        try await installer.rollback(try #require(backups.first))

        #expect(GitTree.hash(directory: setup.live) == setup.v0)
        #expect(NSDictionary(dictionary: try setup.lockJSON()).isEqual(to: original))
        #expect(await installer.backups().isEmpty)
    }

    @Test func eligibilityRequiresDirectCanonicalAgentsFolder() throws {
        let setup = try Setup()
        defer { setup.fixture.remove() }
        try setup.fixture.link(".agents/skills/linked", to: "demo")
        let row = setup.row(from: setup.v0, to: setup.v1)

        #expect(SkillInstaller.eligible(row, layout: setup.layout))
        #expect(!SkillInstaller.eligible(setup.row(from: setup.v0, to: setup.v1, id: setup.layout.path(".agents/skills/linked")), layout: setup.layout))
        #expect(!SkillInstaller.eligible(setup.row(from: setup.v0, to: setup.v1, id: setup.layout.path(".claude/skills/demo")), layout: setup.layout))
        #expect(!SkillInstaller.eligible(setup.row(from: setup.v0, to: setup.v1, status: .conflict), layout: setup.layout))
    }

    @Test func refusesLocalEditsAndEmbeddedGitWithoutDownloading() async throws {
        let setup = try Setup()
        defer { setup.fixture.remove() }
        let calls = Counter()
        let installer = SkillInstaller(layout: setup.layout, stage: setup.stager(calls))
        let row = setup.row(from: setup.v0, to: setup.v1)

        try setup.fixture.write(".agents/skills/demo/notes.md", "mine")
        await #expect(throws: SkillInstallError.self) { try await installer.install(row) }
        try FileManager.default.removeItem(atPath: setup.live + "/notes.md")
        try FileManager.default.createDirectory(atPath: setup.live + "/.git", withIntermediateDirectories: true)
        await #expect(throws: SkillInstallError.self) { try await installer.install(row) }

        #expect(await calls.value == 0)
        #expect(await installer.backups().isEmpty)
    }

    @Test func rejectsStagedTreeThatDiffersFromAdvertisedRevision() async throws {
        let setup = try Setup()
        defer { setup.fixture.remove() }
        let installer = SkillInstaller(layout: setup.layout, stage: setup.stager(serving: setup.v2Folder))

        await #expect(throws: SkillInstallError.self) { try await installer.install(setup.row(from: setup.v0, to: setup.v1)) }

        #expect(GitTree.hash(directory: setup.live) == setup.v0)
        #expect(await installer.backups().isEmpty)
    }

    @Test func rejectsLocalChangeMadeDuringDownload() async throws {
        let setup = try Setup()
        defer { setup.fixture.remove() }
        let live = setup.live
        let base = setup.stager()
        let installer = SkillInstaller(layout: setup.layout, stage: { repo, directory, revision, destination in
            try "edited".write(toFile: live + "/notes.md", atomically: true, encoding: .utf8)
            return try await base(repo, directory, revision, destination)
        })

        await #expect(throws: SkillInstallError.self) { try await installer.install(setup.row(from: setup.v0, to: setup.v1)) }

        #expect(FileManager.default.fileExists(atPath: live + "/notes.md"))
        #expect(!FileManager.default.fileExists(atPath: live + "/v1.md"))
        #expect(await installer.backups().isEmpty)
    }

    @Test func lockWriteFailureRestoresPreviousFolder() async throws {
        let setup = try Setup()
        defer { setup.fixture.remove() }
        let original = try setup.lockJSON()
        let installer = SkillInstaller(
            layout: setup.layout, stage: setup.stager(),
            writeLock: { _, _ in throw CocoaError(.fileWriteNoPermission) }
        )

        await #expect(throws: CocoaError.self) { try await installer.install(setup.row(from: setup.v0, to: setup.v1)) }

        #expect(GitTree.hash(directory: setup.live) == setup.v0)
        #expect(NSDictionary(dictionary: try setup.lockJSON()).isEqual(to: original))
        #expect(await installer.backups().isEmpty)
    }

    @Test func rollbackPreservesExternalChangesToTheInstallationRecord() async throws {
        let setup = try Setup()
        defer { setup.fixture.remove() }
        let installer = SkillInstaller(layout: setup.layout, stage: setup.stager())
        try await installer.install(setup.row(from: setup.v0, to: setup.v1))
        let backups = await installer.backups()
        let backup = try #require(backups.first)
        var lock = try setup.lockJSON()
        var skills = try #require(lock["skills"] as? [String: [String: Any]])
        skills["demo"]?["commit"] = String(repeating: "a", count: 40)
        lock["skills"] = skills
        let data = try JSONSerialization.data(withJSONObject: lock)
        try data.write(to: URL(fileURLWithPath: setup.layout.agentsLock))
        await #expect(throws: SkillInstallError.self) { try await installer.rollback(backup) }
        #expect(GitTree.hash(directory: setup.live) == setup.v1)
        #expect(await installer.backups() == backups)
        #expect(NSDictionary(dictionary: try setup.lockJSON()).isEqual(to: lock))
    }

    @Test func rollbackOnlyAcceptsLatestBackupOfUnchangedSkill() async throws {
        let setup = try Setup()
        defer { setup.fixture.remove() }
        let installer = SkillInstaller(layout: setup.layout, stage: setup.stager())
        try await installer.install(setup.row(from: setup.v0, to: setup.v1))
        try await installer.install(setup.row(from: setup.v1, to: setup.v2))
        let backups = await installer.backups()
        #expect(backups.map(\.installedRevision) == [setup.v2, setup.v1])

        await #expect(throws: SkillInstallError.self) { try await installer.rollback(backups[1]) }
        try setup.fixture.write(".agents/skills/demo/notes.md", "mine")
        await #expect(throws: SkillInstallError.self) { try await installer.rollback(backups[0]) }
        try FileManager.default.removeItem(atPath: setup.live + "/notes.md")

        try await installer.rollback(backups[0])
        #expect(GitTree.hash(directory: setup.live) == setup.v1)
        try await installer.rollback(backups[1])
        #expect(GitTree.hash(directory: setup.live) == setup.v0)
    }
}

private actor Counter {
    var value = 0
    func increment() { value += 1 }
}

private struct Setup {
    let fixture: Fixture
    let v0: String
    let v1: String
    let v2: String
    let v1Folder: String
    let v2Folder: String

    var layout: Layout { fixture.layout }
    var live: String { layout.agentsSkills + "/demo" }

    init() throws {
        fixture = try Fixture()
        try fixture.skill(".agents/skills/demo")
        try fixture.link(".claude/skills/demo", to: "../../.agents/skills/demo")
        v0 = try #require(GitTree.hash(directory: fixture.layout.agentsSkills + "/demo"))
        try fixture.write("upstream/v1/SKILL.md", "---\nname: demo\ndescription: About demo\n---\nVersion 1\n")
        try fixture.write("upstream/v1/v1.md", "one")
        try fixture.write("upstream/v2/SKILL.md", "---\nname: demo\ndescription: About demo\n---\nVersion 2\n")
        v1Folder = fixture.layout.path("upstream/v1")
        v2Folder = fixture.layout.path("upstream/v2")
        v1 = try #require(GitTree.hash(directory: v1Folder))
        v2 = try #require(GitTree.hash(directory: v2Folder))
        let skills: [String: Any] = [
            "demo": [
                "source": "owner/repo", "sourceType": "github", "sourceUrl": "https://github.com/owner/repo.git",
                "skillPath": "skills/demo/SKILL.md", "skillFolderHash": v0, "installedAt": "2026-01-01T00:00:00.000Z",
            ],
            "other": ["source": "else/where", "sourceType": "github", "skillPath": "x/SKILL.md", "skillFolderHash": v0],
        ]
        let data = try JSONSerialization.data(withJSONObject: ["version": 3, "skills": skills, "dismissed": ["a": true]])
        try fixture.write(".agents/.skill-lock.json", String(decoding: data, as: UTF8.self))
    }

    func row(from installed: String, to latest: String, id: String? = nil, status: SkillUpdateStatus = .updateAvailable) -> SkillUpdate {
        SkillUpdate(
            id: id ?? live, name: "demo", source: "owner/repo", status: status, detail: "",
            url: nil, installedRevision: installed, latestRevision: latest
        )
    }

    func stager(_ counter: Counter? = nil, serving fixed: String? = nil) -> SkillInstaller.Stager {
        let folders = [v1: v1Folder, v2: v2Folder]
        return { repo, directory, revision, destination in
            await counter?.increment()
            #expect(repo == "owner/repo")
            #expect(directory == "skills/demo")
            guard let source = fixed ?? folders[revision] else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.copyItem(atPath: source, toPath: destination.path)
            return commitSHA
        }
    }

    func lockJSON() throws -> [String: Any] {
        let data = try Data(contentsOf: URL(fileURLWithPath: layout.agentsLock))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
