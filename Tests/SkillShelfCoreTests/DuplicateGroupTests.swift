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
        #expect(!group.canOrganize)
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
        #expect(first.canOrganize)
        #expect(first.removableLinks.isEmpty)
        #expect(fixture.snapshot().duplicateGroups(for: nil).first?.reviewKey == first.reviewKey)

        try fixture.skill(".grok/skills/foo")
        let grown = try #require(fixture.snapshot().duplicateGroups(for: nil).first)
        #expect(grown.entries.count == 3)
        #expect(grown.reviewKey != first.reviewKey)
    }
}
