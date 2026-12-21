import Foundation
import Testing
@testable import SkillShelf
@testable import SkillShelfCore

@MainActor
struct SharedMoveReviewTests {
    @Test func differentVersionsRequireExplicitChoiceAndLinkBack() throws {
        let f = try Fixture(installed: [.claude, .codex])
        defer { f.remove() }
        try f.skill(".claude/skills/demo")
        try f.skill(".codex/skills/demo")
        try f.write(".codex/skills/demo/extra.md", "Another version")
        let model = AppModel(layout: f.layout)
        model.snapshot = f.snapshot()
        model.sidebar = .shareable
        model.pendingComparison = try #require(model.warnings.first?.reviewKey)
        model.compareDuplicates()
        let initial = try #require(model.organizeRequest)
        #expect(initial.plan.moves.isEmpty)
        #expect(initial.plan.conflicts.count == 1)
        let winner = f.layout.path(".codex/skills/demo")
        model.setOrganizeResolution(name: "demo", path: winner)
        let plan = try #require(model.organizeRequest?.plan)
        guard case .move(let source, let destination, let linkBack, let duplicates, _) = plan.moves.first?.action else {
            Issue.record("Expected one shared move")
            return
        }
        #expect(source.path == winner)
        #expect(destination == f.layout.path(".agents/skills/demo"))
        #expect(linkBack)
        #expect(duplicates.map(\.replaceWithLink) == [true])
        model.setOrganizeResolution(name: "demo", path: nil)
        #expect(model.organizeRequest?.plan.moves.isEmpty == true)
    }

    @Test func linkedSourceCanMoveAndKeepsAllPreviousPathsWorking() throws {
        let f = try Fixture(installed: [.claude, .codex, .cursor])
        defer { f.remove() }
        try f.skill("Developer/skills/demo")
        let roots = [".claude", ".codex", ".cursor"]
        for root in roots {
            try f.link(root + "/skills/demo", to: "../../Developer/skills/demo")
        }
        let model = AppModel(layout: f.layout)
        model.snapshot = f.snapshot()
        model.sidebar = .harness(.cursor)
        #expect(model.warnings.isEmpty)
        let group = try #require(model.duplicateGroups.first)
        #expect(group.sameTarget)
        model.pendingComparison = group.reviewKey
        model.compareDuplicates()
        let plan = try #require(model.organizeRequest?.plan)
        #expect(plan.trashedDuplicateCount == 0)
        let outcome = try Mutator.preflightAndOrganize(plan, layout: f.layout)
        #expect(outcome.moved == 1)
        let destination = f.layout.path(".agents/skills/demo")
        #expect(Paths.canonical(destination) == destination)
        for root in roots + ["Developer"] {
            #expect(Paths.canonical(f.layout.path(root + "/skills/demo")) == destination)
        }
        model.snapshot = f.snapshot()
        #expect(model.warnings.isEmpty)
        #expect(model.duplicateGroups.first?.organizeEntries(layout: f.layout).isEmpty == true)
    }
}
