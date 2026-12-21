import Foundation
import Testing
@testable import SkillShelfCore

@Suite struct PluginUpdateCheckTests {
    func installed(_ fixture: Fixture, _ plugins: [String: (path: String, version: String, command: String?)]) throws {
        var object: [String: Any] = [:]
        for (id, value) in plugins {
            var install: [String: Any] = ["scope": "user", "installPath": value.path, "version": value.version]
            if let command = value.command { install["sourceCommand"] = command }
            object[id] = [install]
        }
        let data = try JSONSerialization.data(withJSONObject: ["version": 2, "plugins": object])
        try fixture.write(".claude/plugins/installed_plugins.json", String(decoding: data, as: UTF8.self))
    }

    func catalog(_ fixture: Fixture, _ name: String, _ plugins: [[String: Any]]) throws {
        let data = try JSONSerialization.data(withJSONObject: ["name": name, "plugins": plugins])
        try fixture.write(".claude/plugins/marketplaces/\(name)/.claude-plugin/marketplace.json", String(decoding: data, as: UTF8.self))
    }

    func pluginRow(_ fixture: Fixture, id: String, skill: String) throws -> (SkillUpdate, Snapshot) {
        let path = try #require(Paths.canonical(fixture.layout.path(skill)))
        let entry = SkillEntry(
            root: Root(path: (path as NSString).deletingLastPathComponent, kind: .plugin),
            folderName: (path as NSString).lastPathComponent,
            entryPath: path,
            linkDestination: nil,
            resolvedPath: path,
            name: "s",
            description: "",
            protection: .plugin(PluginRef(owner: .claude, id: id, removable: true))
        )
        let row = SkillUpdate(
            id: path, name: "s", source: nil, status: .managed, detail: "Managed",
            url: nil, installedRevision: nil, latestRevision: nil
        )
        return (row, Snapshot(generation: 1, entries: [entry], harnessRoots: [:], notes: []))
    }

    @Test func xcodePluginComparesInstalledCopyWithCurrentExport() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".claude/plugins/cache/official/xcode/1.0/skills/build")
        try fixture.skill("Export/27C47/claude/skills/build")
        try installed(fixture, ["xcode@claude-plugins-official": (fixture.layout.path(".claude/plugins/cache/official/xcode/1.0"), "1.0", nil)])
        try catalog(fixture, "claude-plugins-official", [
            ["name": "xcode", "source": ["source": "command", "command": PluginUpdateCheck.xcodeCommand]],
        ])
        let (row, snapshot) = try pluginRow(fixture, id: "xcode@claude-plugins-official", skill: ".claude/plugins/cache/official/xcode/1.0/skills/build")
        let export = fixture.layout.path("Export/27C47/claude")

        let same = await PluginUpdateCheck.enrich([row], snapshot: snapshot, layout: fixture.layout) { export }
        #expect(same.map(\.status) == [.current])
        #expect(same.first?.latestRevision == "27C47")

        try fixture.write("Export/27C47/claude/skills/build/SKILL.md", "---\nname: build\ndescription: New\n---\nBody\n")
        let changed = await PluginUpdateCheck.enrich([row], snapshot: snapshot, layout: fixture.layout) { export }
        #expect(changed.map(\.status) == [.different])

        let missing = await PluginUpdateCheck.enrich([row], snapshot: snapshot, layout: fixture.layout) { nil }
        #expect(missing.map(\.status) == [.unavailable])
    }

    @Test func xcodeExportIsNotQueriedWithoutTrustedCommandSource() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".claude/plugins/cache/official/xcode/1.0/skills/build")
        try installed(fixture, ["xcode@claude-plugins-official": (fixture.layout.path(".claude/plugins/cache/official/xcode/1.0"), "1.0", "sh evil.sh")])
        try catalog(fixture, "claude-plugins-official", [["name": "xcode", "source": ["source": "command", "command": "sh evil.sh"]]])
        let (row, snapshot) = try pluginRow(fixture, id: "xcode@claude-plugins-official", skill: ".claude/plugins/cache/official/xcode/1.0/skills/build")

        let result = await PluginUpdateCheck.enrich([row], snapshot: snapshot, layout: fixture.layout) {
            Issue.record("export queried")
            return nil
        }
        #expect(result.map(\.status) == [.managed])
    }

    @Test func marketplaceNumericVersionsDecideStatus() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".claude/plugins/cache/market/tool/1.2.0/skills/a")
        try installed(fixture, ["tool@market": (fixture.layout.path(".claude/plugins/cache/market/tool/1.2.0"), "1.2.0", nil)])
        let (row, snapshot) = try pluginRow(fixture, id: "tool@market", skill: ".claude/plugins/cache/market/tool/1.2.0/skills/a")

        try catalog(fixture, "market", [["name": "tool", "version": "1.10.0"]])
        let newer = await PluginUpdateCheck.enrich([row], snapshot: snapshot, layout: fixture.layout) { nil }
        #expect(newer.map(\.status) == [.updateAvailable])
        #expect(newer.first?.latestRevision == "1.10.0")

        try catalog(fixture, "market", [["name": "tool", "version": "1.2"]])
        let same = await PluginUpdateCheck.enrich([row], snapshot: snapshot, layout: fixture.layout) { nil }
        #expect(same.map(\.status) == [.current])

        try catalog(fixture, "market", [["name": "tool", "version": "2.0.0-beta"]])
        let unparsed = await PluginUpdateCheck.enrich([row], snapshot: snapshot, layout: fixture.layout) { nil }
        #expect(unparsed == [row])
    }
}
