import Foundation
import Testing
@testable import SkillShelfCore

@Suite struct DeletePlannerTests {
    func options(_ result: DeletePlanner.Result) -> [DeleteOption] {
        if case .options(let options) = result { return options }
        return []
    }

    @Test func externalSourceIsNeverTrashed() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill("Developer/stack/skills/council")
        try fixture.link(".claude/skills/council", to: "../../Developer/stack/skills/council")
        try fixture.link(".codex/skills/council", to: "../../Developer/stack/skills/council")
        let snapshot = fixture.snapshot()
        let link = try #require(fixture.entry(snapshot, ".claude/skills/council"))

        let planned = options(DeletePlanner.plan(for: link, in: snapshot, layout: fixture.layout))

        #expect(planned.map(\.title) == ["Remove this link", "Remove all links"])
        let source = fixture.layout.path("Developer/stack/skills/council")
        #expect(planned.allSatisfy { !$0.affectedPaths.contains(source) })
        #expect(planned.last?.affectedPaths.count == 2)
    }

    @Test func folderInUserRootTakesItsLinksAndLockEntry() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".agents/skills/epsilon")
        try fixture.link(".claude/skills/epsilon", to: "../../.agents/skills/epsilon")
        let snapshot = fixture.snapshot()
        let link = try #require(fixture.entry(snapshot, ".claude/skills/epsilon"))

        let everywhere = try #require(options(DeletePlanner.plan(for: link, in: snapshot, layout: fixture.layout))
            .first { $0.title == "Delete everywhere" })

        guard case .trash(let items, let lockKey) = everywhere.action else { Issue.record("expected trash"); return }
        #expect(Set(items.map(\.path)) == [fixture.layout.path(".agents/skills/epsilon"), fixture.layout.path(".claude/skills/epsilon")])
        #expect(lockKey == "epsilon")
    }

    @Test func linkToProtectedTargetOnlyRemovesLink() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".grok/bundled/skills/zeta")
        try fixture.link(".grok/skills/zeta", to: "../bundled/skills/zeta")
        let snapshot = fixture.snapshot()

        let link = try #require(fixture.entry(snapshot, ".grok/skills/zeta"))
        let bundled = try #require(fixture.entry(snapshot, ".grok/bundled/skills/zeta"))

        #expect(options(DeletePlanner.plan(for: link, in: snapshot, layout: fixture.layout)).map(\.title) == ["Remove this link"])
        guard case .blocked = DeletePlanner.plan(for: bundled, in: snapshot, layout: fixture.layout) else {
            Issue.record("built-in skill must be blocked"); return
        }
    }
}

@Suite struct PushPlannerTests {
    func steps(_ result: PushPlanner.Result) -> [PushStep] {
        if case .steps(let steps) = result { return steps }
        return []
    }

    @Test func linksOnlyWhereNeededAndReusesSharedRoots() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill("Developer/stack/skills/council")
        try fixture.link(".codex/skills/council", to: "../../Developer/stack/skills/council")
        let snapshot = fixture.snapshot()
        let entry = try #require(fixture.entry(snapshot, ".codex/skills/council"))

        let planned = steps(PushPlanner.plan(for: entry, in: snapshot, layout: fixture.layout))
        let outcomes = Dictionary(uniqueKeysWithValues: planned.map { ($0.harness, $0.outcome) })

        #expect(outcomes[.claude] == .link(path: fixture.layout.claudeSkills + "/council", destination: "../../Developer/stack/skills/council"))
        guard case .present = outcomes[.codex] else { Issue.record("codex already has it"); return }
        guard case .link = outcomes[.cursor] else { Issue.record("cursor ignores third-party roots for push"); return }
        guard case .present = outcomes[.opencode] else { Issue.record("opencode reads the new claude link"); return }
        guard case .present = outcomes[.grok] else { Issue.record("grok reads the new claude link"); return }
    }

    @Test func differentSkillWithSameNameIsAConflict() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".codex/skills/eta")
        try fixture.skill(".claude/skills/eta")
        let snapshot = fixture.snapshot()
        let entry = try #require(fixture.entry(snapshot, ".codex/skills/eta"))

        let planned = steps(PushPlanner.plan(for: entry, in: snapshot, layout: fixture.layout))

        guard case .conflict = planned.first(where: { $0.harness == .claude })?.outcome else {
            Issue.record("claude has a different eta"); return
        }
    }

    @Test func protectedSkillCannotBePushed() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill(".codex/skills/.system/theta")
        try fixture.link(".agents/skills/theta", to: "../../.codex/skills/.system/theta")
        let snapshot = fixture.snapshot()
        let entry = try #require(fixture.entry(snapshot, ".agents/skills/theta"))

        guard case .blocked = PushPlanner.plan(for: entry, in: snapshot, layout: fixture.layout) else {
            Issue.record("protected target must be blocked"); return
        }
    }
}

@Suite struct OrganizePlannerTests {
    @Test func movesNonGenericFoldersRetargetsLinksAndRespectsRedundantLinkOption() throws {
        let fixture = try Fixture(installed: [.claude, .codex, .cursor])
        defer { fixture.remove() }
        try fixture.skill(".claude/skills/alpha")
        try fixture.skill(".codex/skills/beta")
        try fixture.link(".cursor/skills/beta", to: "../../.codex/skills/beta")
        try fixture.skill(".agents/skills/already")
        try fixture.skill("Developer/skills/external")
        try fixture.link(".claude/skills/external", to: "../../Developer/skills/external")
        try fixture.skill(".cursor/skills-cursor/builtin")

        let snapshot = fixture.snapshot()
        let keepPlan = OrganizePlanner.plan(in: snapshot, layout: fixture.layout, keepRedundantLinks: true)
        #expect(keepPlan.alreadyOrganizedCount == 1)
        #expect(keepPlan.externalCount == 1)
        #expect(keepPlan.moves.map(\.entry.folderName) == ["alpha", "beta"])
        for item in keepPlan.moves {
            guard case .move(_, _, let replaceWithLink, _, _) = item.action else { Issue.record("expected move"); return }
            #expect(replaceWithLink)
        }

        let cleanPlan = OrganizePlanner.plan(in: snapshot, layout: fixture.layout, keepRedundantLinks: false)
        let cleanAlpha = try #require(cleanPlan.moves.first { $0.entry.folderName == "alpha" })
        let cleanBeta = try #require(cleanPlan.moves.first { $0.entry.folderName == "beta" })
        if case .move(_, _, let alphaLink, _, _) = cleanAlpha.action { #expect(alphaLink) }
        if case .move(_, _, let betaLink, _, let retarget) = cleanBeta.action {
            #expect(!betaLink)
            #expect(retarget.map(\.path) == [fixture.layout.path(".cursor/skills/beta")])
        }

        let outcome = try Mutator.preflightAndOrganize(keepPlan, layout: fixture.layout)
        #expect(outcome == OrganizeOutcome(moved: 2, trashedDuplicates: 0, linked: 2, retargeted: 1))
        #expect(Paths.canonical(fixture.layout.path(".claude/skills/alpha")) == fixture.layout.path(".agents/skills/alpha"))
        #expect(Paths.canonical(fixture.layout.path(".codex/skills/beta")) == fixture.layout.path(".agents/skills/beta"))
        #expect(Paths.canonical(fixture.layout.path(".cursor/skills/beta")) == fixture.layout.path(".agents/skills/beta"))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: fixture.layout.path(".cursor/skills/beta"))) == "../../.agents/skills/beta")
        #expect(FileManager.default.fileExists(atPath: fixture.layout.path("Developer/skills/external/SKILL.md")))
    }

    @Test func resolvesIdenticalAndDivergedConflictsPreferringNewestAndRespectingOverrides() throws {
        let fixture = try Fixture(installed: [.claude, .codex, .cursor])
        defer { fixture.remove() }
        try fixture.skill(".codex/skills/same")
        try fixture.skill(".cursor/skills/same")
        try fixture.link(".claude/skills/same", to: "../../.codex/skills/same")

        try fixture.write(".agents/skills/diverged/SKILL.md", "---\nname: diverged\n---\nold version\n")
        try fixture.write(".claude/skills/diverged/SKILL.md", "---\nname: diverged\n---\nnew version\n")
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newDate = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: fixture.layout.path(".agents/skills/diverged/SKILL.md"))
        try FileManager.default.setAttributes([.modificationDate: newDate], ofItemAtPath: fixture.layout.path(".claude/skills/diverged/SKILL.md"))

        try fixture.write(".agents/skills/not-a-skill", "plain file")
        try fixture.skill(".claude/skills/not-a-skill")

        let snapshot = fixture.snapshot()
        let plan = OrganizePlanner.plan(in: snapshot, layout: fixture.layout, keepRedundantLinks: true)

        let sameConflict = try #require(plan.conflicts.first { $0.name == "same" })
        #expect(sameConflict.allIdentical)
        let divergedConflict = try #require(plan.conflicts.first { $0.name == "diverged" })
        #expect(!divergedConflict.allIdentical)
        #expect(plan.selectedResolutions["diverged"] == fixture.layout.path(".claude/skills/diverged"))
        #expect(plan.skipped.map(\.entry.folderName) == ["not-a-skill"])

        let skipDiverged = OrganizePlanner.plan(in: snapshot, layout: fixture.layout, keepRedundantLinks: true, resolutions: ["diverged": nil])
        #expect(skipDiverged.selectedResolutions["diverged"] == nil)
        #expect(skipDiverged.moves.map(\.entry.folderName) == ["same"])

        let outcome = try Mutator.preflightAndOrganize(plan, layout: fixture.layout)
        #expect(outcome == OrganizeOutcome(moved: 2, trashedDuplicates: 2, linked: 3, retargeted: 1))
        let keptText = try String(contentsOfFile: fixture.layout.path(".agents/skills/diverged/SKILL.md"), encoding: .utf8)
        #expect(keptText.contains("new version"))
        #expect(Paths.canonical(fixture.layout.path(".claude/skills/diverged")) == fixture.layout.path(".agents/skills/diverged"))
        #expect(Paths.canonical(fixture.layout.path(".claude/skills/same")) == fixture.layout.path(".agents/skills/same"))
        #expect(Paths.canonical(fixture.layout.path(".codex/skills/same")) == fixture.layout.path(".agents/skills/same"))
        #expect(Paths.canonical(fixture.layout.path(".cursor/skills/same")) == fixture.layout.path(".agents/skills/same"))
    }

    @Test func preflightsAtomicallyWhenDestinationAppears() throws {
        let fixture = try Fixture(installed: [.claude, .codex])
        defer { fixture.remove() }
        try fixture.skill(".claude/skills/solo")
        let snapshot = fixture.snapshot()
        let plan = OrganizePlanner.plan(in: snapshot, layout: fixture.layout, keepRedundantLinks: true)
        try fixture.skill(".agents/skills/solo")

        #expect(throws: MutationError.self) {
            _ = try Mutator.preflightAndOrganize(plan, layout: fixture.layout)
        }
        #expect(FileManager.default.fileExists(atPath: fixture.layout.path(".claude/skills/solo/SKILL.md")))
    }

    @Test func batchPushLinksMultipleSkillsAndFlagsCrossSelectionConflict() throws {
        let fixture = try Fixture(installed: [.claude, .codex])
        defer { fixture.remove() }
        try fixture.skill(".claude/skills/alpha")
        try fixture.skill(".claude/skills/beta")
        try fixture.skill(".codex/skills/clash")
        try fixture.skill(".claude/skills/clash")
        let snapshot = fixture.snapshot()
        let entries = [
            try #require(snapshot.entries.first { $0.entryPath == fixture.layout.path(".claude/skills/alpha") }),
            try #require(snapshot.entries.first { $0.entryPath == fixture.layout.path(".claude/skills/beta") }),
            try #require(snapshot.entries.first { $0.entryPath == fixture.layout.path(".codex/skills/clash") }),
            try #require(snapshot.entries.first { $0.entryPath == fixture.layout.path(".claude/skills/clash") }),
        ]

        let plan = PushPlanner.batchPlan(for: entries, in: snapshot, layout: fixture.layout)
        #expect(plan.eligibleCount == 2)
        #expect(plan.linkCount == 2)
        #expect(plan.conflictCount == 2)

        let created = try Mutator.preflightAndLink(plan.allSteps)
        #expect(created == 2)
        #expect(Paths.canonical(fixture.layout.path(".agents/skills/alpha")) == fixture.layout.path(".claude/skills/alpha"))
        #expect(Paths.canonical(fixture.layout.path(".agents/skills/beta")) == fixture.layout.path(".claude/skills/beta"))
    }

    @Test func batchDeleteDeduplicatesOverlappingFolderAndLinkAndSkipsLocked() async throws {
        let fixture = try Fixture(installed: [.claude, .codex])
        defer { fixture.remove() }
        try fixture.skill(".agents/skills/alpha")
        try fixture.link(".claude/skills/alpha", to: "../../.agents/skills/alpha")
        try fixture.skill(".claude/skills/beta")
        try fixture.skill(".codex/skills/.system/builtin")
        let snapshot = fixture.snapshot()
        let alphaFolder = try #require(snapshot.entries.first { $0.entryPath == fixture.layout.path(".agents/skills/alpha") })
        let alphaLink = try #require(snapshot.entries.first { $0.entryPath == fixture.layout.path(".claude/skills/alpha") })
        let betaFolder = try #require(snapshot.entries.first { $0.entryPath == fixture.layout.path(".claude/skills/beta") })
        let builtIn = try #require(snapshot.entries.first { $0.folderName == "builtin" })

        let plan = DeletePlanner.batchPlan(for: [alphaFolder, alphaLink, betaFolder, builtIn], in: snapshot, layout: fixture.layout)
        #expect(plan.blocked.map(\.entry.id) == [builtIn.id])
        let option = try #require(plan.options.first)
        #expect(Set(option.items.map(\.path)) == [
            fixture.layout.path(".agents/skills/alpha"),
            fixture.layout.path(".claude/skills/alpha"),
            fixture.layout.path(".claude/skills/beta"),
        ])

        let mutator = Mutator(layout: fixture.layout, runner: StubRunner(output: ""))
        try await mutator.perform(option)
        #expect(!FileManager.default.fileExists(atPath: fixture.layout.path(".agents/skills/alpha")))
        #expect(!FileManager.default.fileExists(atPath: fixture.layout.path(".claude/skills/beta")))
        #expect(FileManager.default.fileExists(atPath: fixture.layout.path(".codex/skills/.system/builtin/SKILL.md")))
    }

    @Test func explicitExternalMoveLinksBackAndRetargetsWithoutTrashing() throws {
        let fixture = try Fixture(installed: [.claude, .codex, .cursor])
        defer { fixture.remove() }
        try fixture.skill("Developer/skills/ext")
        let links = [".claude/skills/ext", ".codex/skills/ext", ".cursor/skills/ext"]
        for link in links { try fixture.link(link, to: "../../Developer/skills/ext") }
        let snapshot = fixture.snapshot()
        let selected = [try #require(fixture.entry(snapshot, ".claude/skills/ext"))]
        let source = fixture.layout.path("Developer/skills/ext")
        let destination = fixture.layout.path(".agents/skills/ext")

        let regular = OrganizePlanner.plan(in: snapshot, layout: fixture.layout, entries: selected, keepRedundantLinks: true)
        #expect(regular.moves.isEmpty)
        #expect(regular.externalCount == 1)
        #expect(OrganizePlanner.plan(in: snapshot, layout: fixture.layout, allowExternalMove: true).moves.isEmpty)

        let plan = OrganizePlanner.plan(
            in: snapshot, layout: fixture.layout, entries: selected, keepRedundantLinks: false, allowExternalMove: true
        )
        let item = try #require(plan.moves.first)
        #expect(plan.moves.count == 1)
        #expect(plan.externalCount == 0)
        guard case .move(let from, let to, let linkBack, let trash, let retarget) = item.action else {
            Issue.record("expected move"); return
        }
        #expect(from.path == source)
        #expect(to == destination)
        #expect(linkBack)
        #expect(trash.isEmpty)
        #expect(Set(retarget.map(\.path)) == Set(links.map(fixture.layout.path)))

        let outcome = try Mutator.preflightAndOrganize(plan, layout: fixture.layout)
        #expect(outcome == OrganizeOutcome(moved: 1, trashedDuplicates: 0, linked: 1, retargeted: 3))
        #expect(FileManager.default.fileExists(atPath: destination + "/SKILL.md"))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: source)) != nil)
        for path in [source] + links.map(fixture.layout.path) {
            #expect(Paths.canonical(path) == destination)
        }
    }

    @Test func externalMoveReplacesAgentsLinkToSameSource() throws {
        let fixture = try Fixture(installed: [.claude, .codex])
        defer { fixture.remove() }
        try fixture.skill("Developer/skills/ext")
        try fixture.link(".agents/skills/ext", to: "../../Developer/skills/ext")
        try fixture.link(".claude/skills/ext", to: "../../Developer/skills/ext")
        let snapshot = fixture.snapshot()
        let selected = [try #require(fixture.entry(snapshot, ".claude/skills/ext"))]
        let destination = fixture.layout.path(".agents/skills/ext")

        let plan = OrganizePlanner.plan(
            in: snapshot, layout: fixture.layout, entries: selected, keepRedundantLinks: true, allowExternalMove: true
        )
        let item = try #require(plan.moves.first)
        guard case .move(_, _, _, let trash, let retarget) = item.action else { Issue.record("expected move"); return }
        #expect(trash.map(\.expectation.path) == [destination])
        #expect(retarget.map(\.path) == [fixture.layout.path(".claude/skills/ext")])

        let outcome = try Mutator.preflightAndOrganize(plan, layout: fixture.layout)
        #expect(outcome == OrganizeOutcome(moved: 1, trashedDuplicates: 1, linked: 1, retargeted: 1))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: destination)) == nil)
        #expect(FileManager.default.fileExists(atPath: destination + "/SKILL.md"))
        #expect(Paths.canonical(fixture.layout.path("Developer/skills/ext")) == destination)
    }
}
