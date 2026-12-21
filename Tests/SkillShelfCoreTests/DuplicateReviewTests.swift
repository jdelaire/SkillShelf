import Foundation
import Testing
@testable import SkillShelf
@testable import SkillShelfCore

@MainActor
struct DuplicateReviewTests {
    @Test func sameTargetPathsStayQuietButRemainManageable() throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.skill(".agents/skills/demo")
        try f.link(".codex/skills/demo", to: "../../.agents/skills/demo")
        let model = AppModel(layout: f.layout)
        model.snapshot = f.snapshot()
        model.sidebar = .harness(.codex)
        #expect(model.warnings.isEmpty)
        let group = try #require(model.duplicateGroups.first)
        #expect(group.sameTarget)
        #expect(model.duplicateGroups.count == 1)
        #expect(model.rows.count == 2)
    }

    @Test func distinctCopyOrBrokenLinkWarns() throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.skill(".agents/skills/demo")
        try f.link(".codex/skills/demo", to: "../../.agents/skills/demo")
        let model = AppModel(layout: f.layout)
        model.sidebar = .harness(.codex)
        model.snapshot = f.snapshot()
        #expect(model.warnings.isEmpty)
        try FileManager.default.removeItem(atPath: f.layout.path(".codex/skills/demo"))
        try f.skill(".codex/skills/demo")
        model.snapshot = f.snapshot()
        #expect(model.warnings.isEmpty)
        try f.write(".codex/skills/demo/extra.md", "Another version")
        model.snapshot = f.snapshot()
        #expect(model.warnings.count == 1)
        try FileManager.default.removeItem(atPath: f.layout.path(".codex/skills/demo"))
        try f.link(".codex/skills/demo", to: "../../missing")
        model.snapshot = f.snapshot()
        let broken = try #require(model.warnings.first)
        #expect(!broken.sameTarget)
    }

    @Test func pluginCopyWarnsOnlyWhenContentDiffers() throws {
        let f = try Fixture(installed: [.claude])
        defer { f.remove() }
        try f.skill("Developer/skills/demo")
        try f.link(".claude/skills/demo", to: "../../Developer/skills/demo")
        let model = AppModel(layout: f.layout)
        model.sidebar = .harness(.claude)
        model.snapshot = f.snapshot()
        #expect(model.warnings.isEmpty)
        try f.write("plugins/x/skills/demo/SKILL.md", "---\ndescription: About demo\nname: demo\n---\nBody\n")
        let ref = PluginRef(owner: .claude, id: "x@y", removable: true)
        let plugin = Root(path: f.layout.path("plugins/x/skills"), kind: .plugin, plugin: ref)
        model.snapshot = f.snapshot(.init(claudePluginRoots: [plugin]))
        #expect(model.warnings.isEmpty)
        #expect(model.duplicateGroups.first?.matchingContent == true)
        try f.write("plugins/x/skills/demo/SKILL.md", "---\ndescription: About demo\nname: demo\n---\nNewer body\n")
        model.snapshot = f.snapshot(.init(claudePluginRoots: [plugin]))
        let group = try #require(model.warnings.first)
        #expect(group.isConflict)
    }

    @Test func manualReviewIsReversibleAndScopedToExactLocations() throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.skill(".agents/skills/demo")
        try f.skill(".codex/skills/demo")
        try f.write(".codex/skills/demo/extra.md", "Another version")
        let model = AppModel(layout: f.layout)
        model.snapshot = f.snapshot()
        model.sidebar = .harness(.codex)
        let group = try #require(model.warnings.first)
        #expect(!group.sameTarget)
        model.setReviewed([group], reviewed: true)
        defer { model.setReviewed([group], reviewed: false) }
        #expect(model.warnings.isEmpty)
        #expect(model.reviewedEntryIDs == Set(group.entries.map(\.id)))
        let reopened = AppModel(layout: f.layout)
        reopened.sidebar = .harness(.codex)
        reopened.snapshot = f.snapshot()
        #expect(reopened.warnings.isEmpty)
        try f.write(".codex/skills/demo/extra.md", "Edited in place")
        reopened.snapshot = f.snapshot()
        #expect(reopened.warnings.count == 1)
        try f.write(".codex/skills/demo/extra.md", "Another version")
        reopened.snapshot = f.snapshot()
        #expect(reopened.warnings.isEmpty)
        try FileManager.default.removeItem(atPath: f.layout.path(".codex/skills/demo"))
        try f.skill("Developer/skills/demo")
        try f.write("Developer/skills/demo/extra.md", "Third version")
        try f.link(".codex/skills/demo", to: "../../Developer/skills/demo")
        reopened.snapshot = f.snapshot()
        #expect(reopened.warnings.count == 1)
        model.setReviewed([group], reviewed: false)
        #expect(model.warnings == [group])
    }

    @Test func brokenLinkIsNotAConfirmedSharedFolder() throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.skill(".agents/skills/demo")
        try f.link(".codex/skills/demo", to: "../../missing")
        let group = try #require(f.snapshot().duplicateGroups(for: .codex).first)
        #expect(!group.sameTarget)
        #expect(group.removableLinks.isEmpty)
        #expect(group.organizeEntries(layout: f.layout).isEmpty)
    }
}
