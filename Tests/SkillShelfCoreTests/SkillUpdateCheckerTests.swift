import Foundation
import Testing
@testable import SkillShelfCore

private let upstreamSHA = String(repeating: "a", count: 40)
private let baselineSHA = String(repeating: "b", count: 40)

@Suite struct SkillUpdateCheckerTests {
    @Test func gitTreeHashMatchesGitObjectIdentity() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = fixture.layout.path("demo")
        try fixture.write("demo/SKILL.md", "---\nname: demo\n---\nBody\n")
        try fixture.write("demo/scripts/run.sh", "echo hi\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder + "/scripts/run.sh")
        try FileManager.default.createDirectory(atPath: folder + "/empty", withIntermediateDirectories: true)
        try fixture.write("demo/.DS_Store", "junk")
        try FileManager.default.createSymbolicLink(atPath: folder + "/alias.md", withDestinationPath: "SKILL.md")

        #expect(GitTree.hash(directory: folder) == "5e6411432a96c664186d0106a656f8c894f76956")
    }

    @Test func lockedSkillsDistinguishBaselineStatuses() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for name in ["same", "stale", "edited", "both"] { try fixture.skill(".agents/skills/\(name)") }
        let same = try #require(GitTree.hash(directory: fixture.layout.path(".agents/skills/same")))
        let stale = try #require(GitTree.hash(directory: fixture.layout.path(".agents/skills/stale")))
        try writeLock(fixture, [
            "same": baselineSHA, "stale": stale, "edited": baselineSHA, "both": baselineSHA,
        ])
        let trees = ["skills/same": same, "skills/stale": upstreamSHA, "skills/edited": baselineSHA, "skills/both": upstreamSHA]

        let statuses = try await statuses(fixture, fetch: { _ in .success(tree(trees)) })

        #expect(statuses == ["same": .current, "stale": .updateAvailable, "edited": .modified, "both": .conflict])
    }

    @Test func fallbacksWithoutBaselineReportDifferentAndUnknown() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".agents/skills/wrangler")
        try fixture.skill(".claude/skills/asc-cli-usage")
        try fixture.skill(".claude/skills/homemade")
        try fixture.skill(".claude/skills/agents-sdk")
        let local = try #require(GitTree.hash(directory: fixture.layout.path(".claude/skills/asc-cli-usage")))
        let requested = Requested()

        let statuses = try await statuses(fixture, fetch: { repo in
            await requested.add(repo)
            return .success(tree(["skills/wrangler": upstreamSHA, "skills/asc-cli-usage": local]))
        })

        #expect(statuses == ["wrangler": .different, "asc-cli-usage": .current, "homemade": .unknown, "agents-sdk": .unknown])
        #expect(await requested.repos == [SkillUpdateChecker.cloudflareRepo, SkillUpdateChecker.ascRepo])
    }

    @Test func symlinkedCopiesAreCheckedOnceAndFetchedOncePerRepo() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".agents/skills/one")
        try fixture.skill(".agents/skills/two")
        try fixture.link(".claude/skills/one", to: "../../.agents/skills/one")
        try writeLock(fixture, ["one": baselineSHA, "two": baselineSHA])
        let requested = Requested()
        let snapshot = fixture.snapshot()

        let updates = await SkillUpdateChecker.check(snapshot: snapshot, layout: fixture.layout) { repo in
            await requested.add(repo)
            return .success(tree(["skills/one": baselineSHA, "skills/two": baselineSHA]))
        }

        #expect(updates.map(\.name).sorted() == ["one", "two"])
        #expect(updates.allSatisfy { $0.id.hasPrefix(fixture.layout.agentsSkills) })
        #expect(await requested.repos == ["owner/repo"])
    }

    @Test func lockOnlyAppliesToAgentsSkills() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".claude/skills/one")
        try writeLock(fixture, ["one": baselineSHA])

        let statuses = try await statuses(fixture, fetch: { _ in .success(tree([:])) })

        #expect(statuses == ["one": .unknown])
    }

    @Test func failuresAndMissingUpstreamAreUnavailable() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".agents/skills/gone")
        try fixture.skill(".agents/skills/wrangler")
        try writeLock(fixture, ["gone": baselineSHA])

        let statuses = try await statuses(fixture, fetch: { repo in
            repo == "owner/repo" ? .success(tree([:])) : .failure(.rateLimited)
        })

        #expect(statuses == ["gone": .unavailable, "wrangler": .unavailable])
    }

    @Test func managedEntriesSkipNetwork() async throws {
        let root = Root(path: "/plugins", kind: .plugin, plugin: PluginRef(owner: .claude, id: "p", removable: false))
        let entry = SkillEntry(
            root: root, folderName: "wrangler", entryPath: "/plugins/wrangler", linkDestination: nil,
            resolvedPath: "/plugins/wrangler", name: "wrangler", description: "",
            protection: .plugin(root.plugin!)
        )
        let snapshot = Snapshot(generation: 1, entries: [entry], harnessRoots: [:], notes: [])
        let requested = Requested()

        let updates = await SkillUpdateChecker.check(snapshot: snapshot, layout: Layout(home: "/nonexistent")) { repo in
            await requested.add(repo)
            return .failure(.notFound)
        }

        #expect(updates.map(\.status) == [.managed])
        #expect(await requested.repos.isEmpty)
    }

    @Test func lockRejectsUnsafeSourcesAndPaths() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let valid: [String: Any] = [
            "source": "owner/repo", "sourceType": "github",
            "skillPath": "skills/ok/SKILL.md", "skillFolderHash": baselineSHA,
        ]
        var badRepo = valid
        badRepo["source"] = "https://evil.example/x"
        var badPath = valid
        badPath["skillPath"] = "../etc/SKILL.md"
        var badHash = valid
        badHash["skillFolderHash"] = "abc"
        var notGitHub = valid
        notGitHub["sourceType"] = "url"
        let data = try JSONSerialization.data(withJSONObject: ["skills": [
            "ok": valid, "repo": badRepo, "path": badPath, "hash": badHash, "kind": notGitHub,
        ]])
        try fixture.write(".agents/.skill-lock.json", String(decoding: data, as: UTF8.self))

        let lock = SkillUpdateChecker.readLock(fixture.layout.agentsLock)

        #expect(Array(lock.keys) == ["ok"])
        #expect(lock["ok"]?.directory == "skills/ok")
    }

    private func statuses(_ fixture: Fixture, fetch: @escaping SkillUpdateChecker.Fetcher) async throws -> [String: SkillUpdateStatus] {
        let updates = await SkillUpdateChecker.check(snapshot: fixture.snapshot(), layout: fixture.layout, fetch: fetch)
        return Dictionary(uniqueKeysWithValues: updates.map { ($0.name, $0.status) })
    }

    private func writeLock(_ fixture: Fixture, _ hashes: [String: String]) throws {
        var skills: [String: Any] = [:]
        for (name, hash) in hashes {
            skills[name] = [
                "source": "owner/repo", "sourceType": "github",
                "skillPath": "skills/\(name)/SKILL.md", "skillFolderHash": hash,
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: ["version": 3, "skills": skills])
        try fixture.write(".agents/.skill-lock.json", String(decoding: data, as: UTF8.self))
    }
}

private func tree(_ trees: [String: String]) -> SkillUpdateChecker.RepoTree {
    SkillUpdateChecker.RepoTree(rootSHA: String(repeating: "c", count: 40), trees: trees, truncated: false)
}

private actor Requested {
    var repos: [String] = []
    func add(_ repo: String) { repos.append(repo); repos.sort() }
}
