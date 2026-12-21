import Testing
@testable import SkillShelf
@testable import SkillShelfCore

@MainActor
struct DuplicateFilterTests {
    @Test func reviewFocusDistinguishesConflictsCopiesAndLinks() throws {
        let f = try Fixture(installed: [.codex])
        defer { f.remove() }
        for name in ["copies", "conflict", "links"] {
            try f.skill(".agents/skills/" + name)
        }
        try f.skill(".codex/skills/copies")
        try f.skill(".codex/skills/conflict")
        try f.write(".codex/skills/conflict/reference.md", "Different")
        try f.link(".codex/skills/links", to: "../../.agents/skills/links")
        let model = AppModel(layout: f.layout)
        model.sidebar = .harness(.codex)
        model.snapshot = f.snapshot()
        model.reviewDuplicates()
        #expect(model.focusedDuplicate == "conflict")
        #expect(model.warningEntryIDs == Set(model.rows.filter { $0.entry.folderName == "conflict" }.map(\.id)))
        #expect(!model.showSharedFolders && !model.showMatchingCopies)
        model.reviewDuplicates(for: try #require(f.entry(model.snapshot, ".codex/skills/copies")))
        #expect(model.showMatchingCopies && !model.showSharedFolders)
        #expect(model.focusedDuplicate == "copies")
        model.reviewDuplicates(for: try #require(f.entry(model.snapshot, ".codex/skills/links")))
        #expect(model.showSharedFolders && !model.showMatchingCopies)
        #expect(model.focusedDuplicate == "links")
        try f.write(".agents/skills/conflict/reference.md", "Different")
        model.snapshot = f.snapshot()
        model.reviewDuplicates()
        #expect(model.warningEntryIDs.isEmpty)
        #expect(model.showMatchingCopies)
        #expect(model.reviewedEntryIDs.isEmpty)
    }
}
