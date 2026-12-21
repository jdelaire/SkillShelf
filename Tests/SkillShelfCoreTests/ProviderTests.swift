import Foundation
import Testing
@testable import SkillShelfCore

@Suite struct ProviderTests {
    @Test func lockSourcesApplyOnlyToCanonicalAgentsSkills() throws {
        let f = try Fixture(installed: [.claude, .codex]); defer { f.remove() }
        try f.write(".agents/.skill-lock.json", """
        {"version": 3, "skills": {
          "asc-builds": {"source": "rorkai/app-store-connect-cli-skills"},
          "edge": {"source": "cloudflare/skills"},
          "find-skills": {"source": "vercel-labs/skills"}
        }}
        """)
        try f.skill(".agents/skills/asc-builds")
        try f.skill(".agents/skills/edge")
        try f.skill(".agents/skills/find-skills")
        try f.link(".claude/skills/linked", to: f.layout.path(".agents/skills/find-skills"))
        try f.skill(".codex/skills/edge")
        let snapshot = f.snapshot()
        #expect(f.entry(snapshot, ".agents/skills/asc-builds")?.provider == "App Store Connect CLI")
        #expect(f.entry(snapshot, ".agents/skills/edge")?.provider == "Cloudflare")
        #expect(f.entry(snapshot, ".agents/skills/find-skills")?.provider == "vercel-labs/skills")
        #expect(f.entry(snapshot, ".claude/skills/linked")?.provider == "vercel-labs/skills")
        #expect(f.entry(snapshot, ".codex/skills/edge")?.provider == nil)
    }

    @Test func fallbackRecognizesOnlyKnownSkills() throws {
        let f = try Fixture(installed: [.claude]); defer { f.remove() }
        try f.skill(".claude/skills/asc-release-flow")
        try f.skill(".claude/skills/wrangler")
        try f.skill(".claude/skills/nextjs-on-cloudflare")
        try f.skill(".claude/skills/sandbox-next")
        try f.write(".claude/skills/agents-sdk/SKILL.md", "---\nname: agents-sdk\ndescription: Build Cloudflare Agents SDK apps.\n---\n")
        let snapshot = f.snapshot()
        #expect(f.entry(snapshot, ".claude/skills/asc-release-flow")?.provider == "App Store Connect CLI")
        #expect(f.entry(snapshot, ".claude/skills/wrangler")?.provider == "Cloudflare")
        #expect(f.entry(snapshot, ".claude/skills/nextjs-on-cloudflare")?.provider == "Cloudflare")
        #expect(f.entry(snapshot, ".claude/skills/agents-sdk")?.provider == "Cloudflare")
        #expect(f.entry(snapshot, ".claude/skills/sandbox-next")?.provider == nil)
        #expect(ProviderResolver.fallback(name: "sandbox-next", description: "Build Cloudflare Sandbox apps.") == "Cloudflare")
        #expect(ProviderResolver.fallback(name: "agents-sdk", description: "Build agents.") == nil)
    }

    @Test func pluginIdentityWins() throws {
        let f = try Fixture(installed: [.claude]); defer { f.remove() }
        try f.skill("plugins/xcode/skills/asc-cli-usage")
        let ref = PluginRef(owner: .claude, id: "xcode-integration@apple", removable: true)
        let root = Root(path: f.layout.path("plugins/xcode/skills"), kind: .plugin, plugin: ref)
        let snapshot = f.snapshot(.init(claudePluginRoots: [root]))
        #expect(f.entry(snapshot, "plugins/xcode/skills/asc-cli-usage")?.provider == "xcode-integration")
    }
}
