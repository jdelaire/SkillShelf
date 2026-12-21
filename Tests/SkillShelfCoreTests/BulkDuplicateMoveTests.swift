import Foundation
import Testing
@testable import SkillShelfCore

struct BulkDuplicateMoveTests {
    @Test func movesExternalAndLocalDuplicatesAndLinksEveryLocationBack() throws {
        let f = try Fixture(installed: [.claude, .codex, .cursor])
        defer { f.remove() }
        for name in ["one", "two"] {
            try f.skill("Developer/skills/" + name)
            for root in [".claude", ".cursor"] {
                try f.link(root + "/skills/" + name, to: "../../Developer/skills/" + name)
            }
        }
        try f.skill(".claude/skills/demo")
        try f.skill(".codex/skills/demo")
        try f.skill(".claude/skills/solo")
        try f.skill(".agents/skills/shared")
        try f.link(".claude/skills/shared", to: "../../.agents/skills/shared")

        let plan = OrganizePlanner.bulkDuplicates(in: f.snapshot(), layout: f.layout)
        #expect(Set(plan.moves.map(\.entry.folderName)) == ["demo", "one", "two"])
        #expect(plan.skipped.isEmpty)

        let outcome = try Mutator.preflightAndOrganize(plan, layout: f.layout)
        #expect(outcome.moved == 3)
        for name in ["one", "two"] {
            let destination = f.layout.path(".agents/skills/" + name)
            for path in ["Developer", ".claude", ".cursor"] {
                #expect(Paths.canonical(f.layout.path(path + "/skills/" + name)) == destination)
            }
        }
        for root in [".claude", ".codex"] {
            #expect(Paths.canonical(f.layout.path(root + "/skills/demo")) == f.layout.path(".agents/skills/demo"))
        }
        #expect(Paths.canonical(f.layout.path(".claude/skills/solo")) == f.layout.path(".claude/skills/solo"))
    }

    @Test func skipsMixedOwnersAndWaitsForVersionChoice() throws {
        let f = try Fixture(installed: [.claude, .codex])
        defer { f.remove() }
        try f.skill(".claude/skills/mix")
        try f.skill("Developer/skills/mix")
        try f.link(".codex/skills/mix", to: "../../Developer/skills/mix")
        try f.skill(".claude/skills/demo")
        try f.skill(".codex/skills/demo")
        try f.write(".codex/skills/demo/extra.md", "Another version")
        let snapshot = f.snapshot()

        let plan = OrganizePlanner.bulkDuplicates(in: snapshot, layout: f.layout)
        #expect(plan.moves.isEmpty)
        #expect(plan.skipped.map(\.entry.folderName) == ["mix"])
        #expect(plan.conflicts.map(\.name) == ["demo"])

        let winner = f.layout.path(".codex/skills/demo")
        let chosen = OrganizePlanner.bulkDuplicates(in: snapshot, layout: f.layout, resolutions: ["demo": winner])
        guard case .move(let source, _, let linkBack, let duplicates, _) = chosen.moves.first?.action else {
            Issue.record("expected move"); return
        }
        #expect(chosen.moves.count == 1)
        #expect(source.path == winner)
        #expect(linkBack)
        #expect(duplicates.map(\.replaceWithLink) == [true])
    }

    @Test func protectsExistingDestinationLinksAndDeselectedFolders() throws {
        let f = try Fixture(installed: [.claude, .codex])
        defer { f.remove() }
        try f.skill(".codex/skills/linked")
        try f.link(".agents/skills/linked", to: "../../.codex/skills/linked")
        for name in ["keep", "move"] {
            try f.skill(".claude/skills/" + name)
            try f.skill(".codex/skills/" + name)
        }
        let plan = OrganizePlanner.bulkDuplicates(in: f.snapshot(), layout: f.layout)
        #expect(plan.skipped.map(\.entry.folderName) == ["linked"])
        let selected = plan.excludingMoves(["keep"])
        #expect(selected.trashedDuplicateCount == 1)
        let result = try Mutator.preflightAndOrganize(selected, layout: f.layout)
        #expect(result.moved == 1)
        #expect(Paths.canonical(f.layout.path(".agents/skills/linked")) == f.layout.path(".codex/skills/linked"))
        for root in [".claude", ".codex"] {
            let keep = f.layout.path(root + "/skills/keep")
            #expect(Paths.canonical(keep) == keep)
            #expect(Paths.canonical(f.layout.path(root + "/skills/move")) == f.layout.path(".agents/skills/move"))
        }
    }
}
