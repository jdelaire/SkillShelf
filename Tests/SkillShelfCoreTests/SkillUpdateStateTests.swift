import Foundation
import SkillShelfCore
import Testing
@testable import SkillShelf

@MainActor
@Suite struct SkillUpdateStateTests {
    @Test func offlineCheckKeepsVerifiedResultsOnlyForSameSourceUntilRecovery() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func row(_ status: SkillUpdateStatus, source: String = "a/repo") -> SkillUpdate {
            SkillUpdate(id: "/skill", name: "skill", source: source, status: status, detail: status.rawValue,
                        url: nil, installedRevision: status == .unavailable ? nil : "1", latestRevision: "2")
        }

        let state = SkillUpdateState(defaults: defaults)
        state.record([row(.updateAvailable)])
        state.record([row(.unavailable)])
        let restored = SkillUpdateState(defaults: defaults)
        #expect(restored.availableCount == 1)
        #expect(restored.failures["/skill"] == "unavailable")
        restored.record([row(.current)])
        #expect(restored.failures.isEmpty)
        #expect(restored.availableCount == 0)
        restored.record([row(.unavailable, source: "b/repo")])
        #expect(restored.rows.first?.status == .unavailable)
        restored.record([])
        #expect(restored.rows.isEmpty)
    }
}
