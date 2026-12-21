import Foundation
import Testing
@testable import SkillShelfCore

@Suite struct DuplicateGroupTests {
    @Test func linkIsRemovableOnlyWhereEveryHarnessKeepsNativeAccess() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".agents/skills/foo")
        try fixture.link(".claude/skills/foo", to: "../../.agents/skills/foo")
        try fixture.link(".config/opencode/skills/foo", to: "../../../.agents/skills/foo")
        try fixture.skill(".agents/skills/solo")
        let snapshot = fixture.snapshot()

        let groups = snapshot.duplicateGroups(for: .opencode)

        #expect(groups.map(\.id) == ["foo"])
        let group = try #require(groups.first)
        #expect(group.entries.count == 3)
        #expect(group.sameTarget)
        #expect(group.organizeEntries(layout: fixture.layout).isEmpty)
        #expect(group.removableLinks.map(\.entryPath) == [fixture.layout.path(".config/opencode/skills/foo")])
    }

    @Test func linkWithDependentChainIsNotRemovable() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".agents/skills/foo")
        try fixture.link(".codex/skills/foo", to: "../../.agents/skills/foo")

        let free = try #require(fixture.snapshot().duplicateGroups(for: .codex).first)
        #expect(free.removableLinks.map(\.entryPath) == [fixture.layout.path(".codex/skills/foo")])

        try fixture.link(".grok/skills/foo", to: "../../.codex/skills/foo")
        let chained = try #require(fixture.snapshot().duplicateGroups(for: .codex).first)
        #expect(chained.removableLinks.isEmpty)
    }

    @Test func distinctFoldersCanOrganizeAndReviewKeyTracksMembership() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".claude/skills/foo")
        try fixture.skill(".codex/skills/foo")
        try fixture.write(".codex/skills/foo/extra.md", "changed")

        let first = try #require(fixture.snapshot().duplicateGroups(for: nil).first)
        #expect(first.id == "foo")
        #expect(first.scope == nil)
        #expect(!first.sameTarget)
        #expect(!first.organizeEntries(layout: fixture.layout).isEmpty)
        #expect(first.removableLinks.isEmpty)
        #expect(fixture.snapshot().duplicateGroups(for: nil).first?.reviewKey == first.reviewKey)

        try fixture.skill(".grok/skills/foo")
        let grown = try #require(fixture.snapshot().duplicateGroups(for: nil).first)
        #expect(grown.entries.count == 3)
        #expect(grown.reviewKey != first.reviewKey)
    }

    @Test func externalLinksOfferMoveAndIgnorePluginCopy() throws {
        let fixture = try Fixture(installed: [.claude, .codex, .cursor])
        defer { fixture.remove() }
        try fixture.skill("Developer/skills/app-resizability")
        for root in [".claude/skills", ".codex/skills", ".cursor/skills"] {
            try fixture.link(root + "/app-resizability", to: "../../Developer/skills/app-resizability")
        }
        try fixture.skill("plugins/xcode/skills/app-resizability")
        let ref = PluginRef(owner: .claude, id: "xcode-integration@apple", removable: true)
        let plugin = Root(path: fixture.layout.path("plugins/xcode/skills"), kind: .plugin, plugin: ref)
        let inputs = SkillScanner.Inputs(claudePluginRoots: [plugin])

        let group = try #require(fixture.snapshot(inputs).duplicateGroups(for: .claude).first)
        #expect(group.entries.count == 2)
        #expect(group.organizeEntries(layout: fixture.layout).map(\.entryPath) == [fixture.layout.path(".claude/skills/app-resizability")])

        try fixture.skill(".agents/skills/app-resizability")
        let collided = try #require(fixture.snapshot(inputs).duplicateGroups(for: .claude).first { $0.id == "app-resizability" })
        #expect(collided.organizeEntries(layout: fixture.layout).isEmpty)
    }

    @Test func singleUserCopyBesidePluginIsNotOffered() throws {
        let fixture = try Fixture(installed: [.claude])
        defer { fixture.remove() }
        try fixture.skill(".claude/skills/foo")
        try fixture.skill("plugins/x/skills/foo")
        let ref = PluginRef(owner: .claude, id: "x@y", removable: true)
        let plugin = Root(path: fixture.layout.path("plugins/x/skills"), kind: .plugin, plugin: ref)
        let group = try #require(fixture.snapshot(.init(claudePluginRoots: [plugin])).duplicateGroups(for: .claude).first)
        #expect(group.organizeEntries(layout: fixture.layout).isEmpty)
    }
}
