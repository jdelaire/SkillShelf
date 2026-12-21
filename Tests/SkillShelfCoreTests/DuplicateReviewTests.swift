import Foundation
import Testing
@testable import SkillShelf
@testable import SkillShelfCore

@MainActor
struct DuplicateReviewTests {
    @Test func reviewIsReversibleAndScopedToExactLocations() throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.skill(".agents/skills/demo")
        try f.link(".codex/skills/demo", to: "../../.agents/skills/demo")
        let model = AppModel(layout: f.layout)
        model.snapshot = f.snapshot()
        model.sidebar = .harness(.codex)
        let group = try #require(model.warnings.first)
        model.setReviewed([group], reviewed: true)
        defer { model.setReviewed([group], reviewed: false) }
        #expect(model.warnings.isEmpty)
        #expect(model.rows.count == 2)
        #expect(model.reviewedEntryIDs == Set(group.entries.map(\.id)))
        let reopened = AppModel(layout: f.layout)
        reopened.sidebar = .harness(.codex)
        reopened.snapshot = f.snapshot()
        #expect(reopened.warnings.isEmpty)
        reopened.sidebar = .harness(.cursor)
        #expect(reopened.warnings.count == 1)
        reopened.sidebar = .harness(.codex)
        try FileManager.default.removeItem(atPath: f.layout.path(".codex/skills/demo"))
        try f.skill(".codex/skills/demo")
        reopened.snapshot = f.snapshot()
        #expect(reopened.warnings.count == 1)
        #expect(reopened.reviewedEntryIDs.isEmpty)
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
