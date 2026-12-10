import Darwin
import Foundation
import Synchronization
import Testing
@testable import SkillShelfCore

struct PromptCaptureTests {
    @Test func claudeAdapterBuildsPlaceholderLaunch() throws {
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        let launch = adapter.launch("http://127.0.0.1:9", "S")
        #expect(launch.arguments == ["-p", "--no-session-persistence", "S"])
        #expect(launch.environment["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:9")
        #expect(launch.environment["ANTHROPIC_API_KEY"] == "skillshelf-placeholder")
    }

    @Test func codexAdapterRedirectsResponsesWithWebSocketsDisabled() throws {
        let adapter = try #require(CaptureAdapters.adapter(for: .codex))
        let launch = adapter.launch("http://127.0.0.1:9", "S")
        #expect(launch.arguments.suffix(4) == ["exec", "--ephemeral", "--skip-git-repo-check", "S"])
        #expect(launch.arguments.contains("model_provider=skillshelf"))
        #expect(launch.arguments.contains("model_providers.skillshelf.base_url=\"http://127.0.0.1:9/v1\""))
        #expect(launch.arguments.contains("model_providers.skillshelf.wire_api=\"responses\""))
        #expect(launch.arguments.contains("model_providers.skillshelf.env_key=\"SKILLSHELF_API_KEY\""))
        #expect(launch.arguments.contains("model_providers.skillshelf.supports_websockets=false"))
        #expect(launch.environment["SKILLSHELF_API_KEY"] == "skillshelf-placeholder")
    }

    @Test func opencodeAdapterSelectsPlaceholderProvider() throws {
        let adapter = try #require(CaptureAdapters.adapter(for: .opencode))
        let launch = adapter.launch("http://127.0.0.1:9", "S")
        #expect(launch.arguments == ["run", "S"])
        #expect(launch.environment["OPENCODE_DB"] == ":memory:")
        let text = try #require(launch.environment["OPENCODE_CONFIG_CONTENT"])
        let config = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let providers = try #require(config["provider"] as? [String: Any])
        let provider = try #require(providers["skillshelf"] as? [String: Any])
        let options = try #require(provider["options"] as? [String: String])
        #expect(options["baseURL"] == "http://127.0.0.1:9/v1")
        #expect(options["apiKey"] == "skillshelf-placeholder")
        #expect((config["model"] as? String)?.hasPrefix("skillshelf/") == true)
    }

    @Test func grokAdapterPreparesIsolatedHomeAndRoutesToLoopback() throws {
        let f = try Fixture(); defer { f.remove() }
        let adapter = try #require(CaptureAdapters.adapter(for: .grok))
        #expect(adapter.minimumTools == 2)
        #expect(adapter.getResponses["/v1/models"] != nil)
        let prepared = try adapter.prepare(f.home, "http://127.0.0.1:9")
        let grokHome = try #require(prepared["GROK_HOME"])
        let config = try String(contentsOfFile: grokHome + "/config.toml", encoding: .utf8)
        #expect(config.contains("base_url = \"http://127.0.0.1:9/v1\""))
        #expect(config.contains("api_key = \"skillshelf-placeholder\""))
        let launch = adapter.launch("http://127.0.0.1:9", "S")
        #expect(launch.arguments == ["-p", "--no-auto-update", "-m", "skillshelf-capture", "S"])
        #expect(launch.environment["GROK_MODELS_BASE_URL"] == "http://127.0.0.1:9/v1")
        #expect(launch.environment["XAI_API_KEY"] == "skillshelf-placeholder")
    }

    @Test func museAdapterSuppliesPlaceholderOverStdinAndModelsStub() throws {
        let adapter = try #require(CaptureAdapters.adapter(for: .muse))
        #expect(adapter.getResponses["/muse-code/models"] != nil)
        #expect(adapter.stdin("http://127.0.0.1:9", "S") == "skillshelf-placeholder\n")
        let launch = adapter.launch("http://127.0.0.1:9", "S")
        #expect(launch.arguments == [
            "exec", "--base-url", "http://127.0.0.1:9", "--api-key-stdin", "--no-session-log", "--model", "muse-wonder-1.0", "S"
        ])
    }

    @Test func unavailableAdaptersExplainWhy() {
        #expect(CaptureAdapters.adapter(for: .cursor) == nil)
        #expect(CaptureAdapters.unavailableReason(for: .cursor) == "Prompt is assembled on Cursor's servers")
        #expect(CaptureAdapters.adapter(for: .antigravity) == nil)
        #expect(CaptureAdapters.unavailableReason(for: .antigravity) == "Prompt is assembled on Antigravity's servers")
        for harness in [HarnessID.claude, .codex, .opencode, .grok, .muse] {
            #expect(CaptureAdapters.adapter(for: harness) != nil)
            #expect(CaptureAdapters.unavailableReason(for: harness) == nil)
        }
    }

    @Test func claudeCleanupSelectsOnlyUniqueCaptureProjectPaths() throws {
        let fixture = try Fixture(installed: [])
        defer { fixture.remove() }
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        let id = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let cwd = "/tmp/skillshelf-capture-11111111-1111-1111-1111-111111111111"
        let workingDirectory = try CaptureWorkingDirectory(path: cwd, id: id)
        #expect(adapter.cleanupPaths(fixture.home, workingDirectory, "SKILLSHELF_CAPTURE_TEST") == [
            fixture.home + "/.claude/projects/-tmp-skillshelf-capture-11111111-1111-1111-1111-111111111111"
        ])
        for unrelated in ["/Users/person/project", "/tmp/skillshelf-capture-not-a-uuid", "/", "relative",
                          "/tmp/skillshelf-capture-22222222-2222-2222-2222-222222222222"] {
            #expect(throws: POSIXError(.EINVAL)) { try CaptureWorkingDirectory(path: unrelated, id: id) }
        }
    }

    @Test(arguments: [HarnessID.codex, .opencode])
    func nativePersistenceAdaptersNeverSelectSharedHistoryForCleanup(harness: HarnessID) throws {
        let fixture = try Fixture(installed: [])
        defer { fixture.remove() }
        try fixture.write(".codex/sessions/existing.jsonl", "SKILLSHELF_CAPTURE_TEST")
        try fixture.write(".local/share/opencode/opencode.db", "SKILLSHELF_CAPTURE_TEST")
        let adapter = try #require(CaptureAdapters.adapter(for: harness))
        let workingDirectory = try CaptureWorkingDirectory(
            path: "/tmp/skillshelf-capture-11111111-1111-1111-1111-111111111111",
            id: #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        )
        #expect(adapter.cleanupPaths(
            fixture.home, workingDirectory, "SKILLSHELF_CAPTURE_TEST"
        ).isEmpty)
    }

    @Test(arguments: ["project", "skillshelf-capture-22222222-2222-2222-2222-222222222222"])
    func captureWorkingDirectoryRejectsCanonicalPathForAnotherRun(targetName: String) throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let id = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let target = dir.path + "/" + targetName
        let cwd = dir.path + "/skillshelf-capture-11111111-1111-1111-1111-111111111111"
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: cwd, withDestinationPath: target)
        #expect(throws: POSIXError(.EINVAL)) { try CaptureWorkingDirectory(path: cwd, id: id) }
    }

    @Test func mcpFailureLinesBecomeNotes() {
        #expect(DiagnosticNotes.mcpFailures("MCP server \"github\" failed to connect\nok\n[mcp] linear: error: ECONNREFUSED") == [
            "MCP server github failed", "MCP server linear failed"
        ])
        #expect(DiagnosticNotes.mcpFailures("mcp server 'a.b-c' unable to start\nMCP server “remote” could not connect\nMCP server ok connected\nordinary error") == [
            "MCP server a.b-c failed", "MCP server remote failed"
        ])
    }

    @Test func mcpTransportFailuresNameEndpointInsteadOfLoggerModule() {
        let diagnostics = #"2026-10-30T23:25:47.761500Z ERROR rmcp::transport::worker: worker quit with fatal: Transport channel closed, when Client(HttpRequest(HttpRequest("http/request failed: error sending request for url (https://user:placeholder@example.test/mcp?key=placeholder)")))"#
        #expect(DiagnosticNotes.mcpFailures(diagnostics) == ["MCP server example.test failed"])
        #expect(DiagnosticNotes.mcpFailures("ERROR rmcp::transport::worker: worker quit with fatal: Transport channel closed").isEmpty)
        #expect(DiagnosticNotes.mcpFailures("rmcp::transport::worker: connected to https://example.test/mcp").isEmpty)
    }

    @Test func captureStopsOnSentinelRequestAndCleansUp() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = try script(dir, """
        echo 'MCP server "remote" failed to connect' >&2
        echo '[mcp] local: error: unavailable'
        /usr/bin/curl --noproxy '*' -s -X POST "$BASE/v1/messages" -d "{\\"tools\\":[{\\"name\\":\\"a\\"}],\\"messages\\":[{\\"role\\":\\"user\\",\\"content\\":\\"$1\\"}]}"
        sleep 60
        """)
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher)
        let start = ContinuousClock.now
        let path = try await capture.run(adapter(), version: "1.0")
        let elapsed = ContinuousClock.now - start
        let record = try CaptureRecord.load(path)
        let diagnostics = requestDiagnostics(record, launcher: launcher)
        #expect(elapsed < .seconds(10), diagnostics)
        #expect(record.requests.count == 1, diagnostics)
        #expect(record.notes.contains("MCP server remote failed"), diagnostics)
        #expect(record.notes.contains("MCP server local failed"), diagnostics)
        #expect(record.notes.contains("Placeholder auth: account-specific text may differ"), diagnostics)
        let sentinel = try #require(record.notes.first { $0.hasPrefix("sentinel: ") }, diagnostics)
        #expect(sentinel.hasPrefix("sentinel: SKILLSHELF_CAPTURE_"), diagnostics)
        #expect(CaptureParser.mainRequest(record.requests, sentinel: String(sentinel.dropFirst(10))) == .found(0), diagnostics)
        #expect(!(try String(contentsOfFile: path, encoding: .utf8)).localizedCaseInsensitiveContains("user-agent"), diagnostics)
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600, diagnostics)
        #expect(try FileManager.default.attributesOfItem(atPath: dir.path + "/captures/claude")[.posixPermissions] as? Int == 0o700, diagnostics)
        try expectCleanup(dir, launcher: launcher, diagnostics: diagnostics)
    }

    @Test(arguments: ["found", "noRequest", "cancelled"])
    func claudeSessionCleanupWaitsForProcessExit(outcome: String) async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        try FileManager.default.createDirectory(atPath: dir.path + "/.claude/projects/unrelated", withIntermediateDirectories: true)
        let script = try script(dir, """
        for sentinel in "$@"; do :; done
        project=$(/bin/pwd -P | /usr/bin/sed 's/[^a-zA-Z0-9]/-/g')
        artifact="$HOME/.claude/projects/$project"
        /bin/mkdir -p "$artifact"
        echo "$sentinel" > "$artifact/session.jsonl"
        trap 'echo stopped > "$artifact/late.jsonl"; exit 0' TERM
        echo ready > "$HOME/ready"
        if [ "$OUTCOME" = found ]; then
            /usr/bin/curl --noproxy '*' -s -X POST "$ANTHROPIC_BASE_URL/v1/messages" -d "{\\"tools\\":[{}],\\"input\\":\\"$sentinel\\"}"
        fi
        sleep 60
        """)
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher, timeout: .seconds(outcome == "noRequest" ? 10 : 60), environment: [
            "PATH": "/usr/bin:/bin", "HOME": dir.path, "OUTCOME": outcome
        ])
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        let task = Task { try await capture.run(adapter, version: nil) }
        do {
            try await waitForFile(dir.path + "/ready", timeout: .seconds(10))
        } catch {
            task.cancel()
            _ = await task.result
            throw error
        }
        if outcome == "cancelled" { task.cancel() }
        let result = await task.result
        let diagnostics = requestDiagnostics(try? CaptureRecord.load(result.get()), launcher: launcher)
        if outcome == "cancelled" {
            #expect(throws: CancellationError.self, diagnostics) { try result.get() }
        } else if outcome == "noRequest" {
            #expect(throws: CaptureError.noRequest(version: nil), diagnostics) { try result.get() }
        } else {
            _ = try result.get()
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/.claude/projects") == ["unrelated"], diagnostics)
        try expectCleanup(dir, launcher: launcher, diagnostics: diagnostics)
    }

    @Test(arguments: ["project", "skillshelf-capture-22222222-2222-2222-2222-222222222222", "sameCaptureName"])
    func claudeSessionCleanupCannotBeRedirectedByCwdReplacement(replacementName: String) async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let launcher = CleanupFixtureLauncher { cwd in
            let name = replacementName == "sameCaptureName" ? URL(fileURLWithPath: cwd).lastPathComponent : replacementName
            let replacement = dir.path + "/unrelated/" + name
            try FileManager.default.createDirectory(atPath: replacement, withIntermediateDirectories: true)
            try "project".write(toFile: replacement + "/keep", atomically: true, encoding: .utf8)
            for path in Set([cwd, URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path,
                             URL(fileURLWithPath: replacement).resolvingSymlinksInPath().path]) {
                let project = path.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
                let artifact = dir.path + "/.claude/projects/" + project
                try FileManager.default.createDirectory(atPath: artifact, withIntermediateDirectories: true)
                try "history".write(toFile: artifact + "/session.jsonl", atomically: true, encoding: .utf8)
            }
            try FileManager.default.removeItem(atPath: cwd)
            try FileManager.default.createSymbolicLink(atPath: cwd, withDestinationPath: replacement)
        }
        let capture = PromptCapture(
            launcher: launcher, resolveTool: { _ in "/fake/claude" },
            loginEnvironment: { ["HOME": dir.path, "PATH": "/usr/bin:/bin"] },
            capturesRoot: dir.path + "/captures", tempRoot: dir.path + "/tmp"
        )
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        await #expect(throws: CaptureError.noRequest(version: nil)) { try await capture.run(adapter, version: nil) }
        let projects = try FileManager.default.contentsOfDirectory(atPath: dir.path + "/.claude/projects")
        #expect(projects.count == 1)
        let unrelated = try #require(FileManager.default.contentsOfDirectory(atPath: dir.path + "/unrelated").first)
        let replacement = dir.path + "/unrelated/" + unrelated
        let project = URL(fileURLWithPath: replacement).resolvingSymlinksInPath().path
            .replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
        #expect(projects == [project])
        #expect(try String(contentsOfFile: dir.path + "/.claude/projects/" + project + "/session.jsonl", encoding: .utf8) == "history")
        #expect(try String(contentsOfFile: replacement + "/keep", encoding: .utf8) == "project")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/tmp").isEmpty)
    }

    @Test(arguments: [true, false])
    func claudeSessionCleanupUnlinksProjectSymlinks(targetExists: Bool) async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let target = dir.path + "/unrelated"
        if targetExists {
            try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
            try "history".write(toFile: target + "/session.jsonl", atomically: true, encoding: .utf8)
        }
        let launcher = CleanupFixtureLauncher { cwd in
            let projects = dir.path + "/.claude/projects"
            try FileManager.default.createDirectory(atPath: projects, withIntermediateDirectories: true)
            for path in Set([cwd, URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path]) {
                let name = path.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
                try FileManager.default.createSymbolicLink(atPath: projects + "/" + name, withDestinationPath: target)
            }
        }
        let capture = PromptCapture(
            launcher: launcher, resolveTool: { _ in "/fake/claude" }, loginEnvironment: { ["HOME": dir.path] },
            capturesRoot: dir.path + "/captures", tempRoot: dir.path + "/tmp"
        )
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        await #expect(throws: CaptureError.noRequest(version: nil)) { try await capture.run(adapter, version: nil) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/.claude/projects").isEmpty)
        if targetExists {
            #expect(try String(contentsOfFile: target + "/session.jsonl", encoding: .utf8) == "history")
        } else {
            #expect(!FileManager.default.fileExists(atPath: target))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/tmp").isEmpty)
    }

    @Test(arguments: ["home", "ancestor", "alias"], ["", "/", "/."])
    func claudeSessionCleanupFreezesHomeBeforeLaunch(component: String, suffix: String) async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let original = dir.path + "/parent/home"
        let unrelated = dir.path + "/unrelated/home"
        try FileManager.default.createDirectory(atPath: original, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: unrelated, withIntermediateDirectories: true)
        if component == "alias" {
            try FileManager.default.createSymbolicLink(atPath: dir.path + "/alias", withDestinationPath: dir.path + "/parent")
        }
        let home = (component == "alias" ? dir.path + "/alias/home" : original) + suffix
        let launcher = CleanupFixtureLauncher { cwd in
            for path in Set([cwd, URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path]) {
                let name = path.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
                for (parent, contents) in [(original, "capture"), (unrelated, "history")] {
                    let project = parent + "/.claude/projects/" + name
                    try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
                    try contents.write(toFile: project + "/session.jsonl", atomically: true, encoding: .utf8)
                }
            }
            let path = dir.path + "/" + (component == "home" ? "parent/home" : component == "alias" ? "alias" : "parent")
            if component == "alias" {
                try FileManager.default.removeItem(atPath: path)
            } else {
                try FileManager.default.moveItem(atPath: path, toPath: dir.path + "/parked")
            }
            try FileManager.default.createSymbolicLink(
                atPath: path, withDestinationPath: component == "home" ? unrelated : dir.path + "/unrelated"
            )
        }
        let capture = PromptCapture(
            launcher: launcher, resolveTool: { _ in "/fake/claude" }, loginEnvironment: { ["HOME": home] },
            capturesRoot: dir.path + "/captures", tempRoot: dir.path + "/tmp"
        )
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        await #expect(throws: CaptureError.noRequest(version: nil)) { try await capture.run(adapter, version: nil) }
        let projects = try FileManager.default.contentsOfDirectory(atPath: unrelated + "/.claude/projects")
        #expect(!projects.isEmpty)
        for project in projects {
            #expect(try String(contentsOfFile: unrelated + "/.claude/projects/" + project + "/session.jsonl", encoding: .utf8) == "history")
        }
        if component == "alias" {
            #expect(try FileManager.default.contentsOfDirectory(atPath: original + "/.claude/projects").isEmpty)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/tmp").isEmpty)
    }

    @Test(arguments: ["home", "ancestor"], ["", "/", "/."])
    func claudeSessionCleanupRefusesReplacedHomeDirectory(component: String, suffix: String) async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let home = dir.path + "/parent/home"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let script = try script(dir, """
        for sentinel in "$@"; do :; done
        project=$(/bin/pwd -P | /usr/bin/sed 's/[^a-zA-Z0-9]/-/g')
        replacement="$ROOT/replacement\(component == "ancestor" ? "/home" : "")"
        /bin/mkdir -p "$HOME/.claude/projects/$project" "$replacement/.claude/projects/$project"
        echo capture > "$HOME/.claude/projects/$project/session.jsonl"
        echo history > "$replacement/.claude/projects/$project/session.jsonl"
        /bin/mv "$ROOT/parent\(component == "home" ? "/home" : "")" "$ROOT/parked"
        /bin/mv "$ROOT/replacement" "$ROOT/parent\(component == "home" ? "/home" : "")"
        /usr/bin/curl --noproxy '*' -s -X POST "$ANTHROPIC_BASE_URL/v1/messages" -d "{\\"tools\\":[{}],\\"input\\":\\"$sentinel\\"}"
        """)
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher, environment: [
            "HOME": home + suffix, "ROOT": dir.path, "PATH": "/usr/bin:/bin"
        ])
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        let record = try CaptureRecord.load(try await capture.run(adapter, version: nil))
        let parked = dir.path + "/parked" + (component == "ancestor" ? "/home" : "")
        let originalProjects = try FileManager.default.contentsOfDirectory(atPath: parked + "/.claude/projects")
        #expect(originalProjects.count == 1)
        for project in originalProjects {
            #expect((try? String(contentsOfFile: home + "/.claude/projects/" + project + "/session.jsonl", encoding: .utf8)) == "history\n")
            #expect(try String(contentsOfFile: parked + "/.claude/projects/" + project + "/session.jsonl", encoding: .utf8) == "capture\n")
        }
        #expect(record.notes.contains("Capture cleanup skipped: home directory changed during capture"))
        try expectCleanup(dir, launcher: launcher)
    }

    @Test(arguments: [".claude", ".claude/projects"])
    func claudeSessionCleanupRefusesSymlinkAncestors(ancestor: String) async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = try script(dir, """
        for sentinel in "$@"; do :; done
        project=$(/bin/pwd -P | /usr/bin/sed 's/[^a-zA-Z0-9]/-/g')
        /bin/mkdir -p "$HOME/.claude/projects/$project" "$HOME/unrelated/projects/$project"
        echo capture > "$HOME/.claude/projects/$project/session.jsonl"
        echo history > "$HOME/unrelated/projects/$project/session.jsonl"
        /bin/mv "$HOME/\(ancestor)" "$HOME/parked"
        /bin/ln -s "$HOME/unrelated\(ancestor == ".claude" ? "" : "/projects")" "$HOME/\(ancestor)"
        /usr/bin/curl --noproxy '*' -s -X POST "$ANTHROPIC_BASE_URL/v1/messages" -d "{\\"tools\\":[{}],\\"input\\":\\"$sentinel\\"}"
        """)
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher, environment: ["HOME": dir.path, "PATH": "/usr/bin:/bin"])
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        let record = try CaptureRecord.load(try await capture.run(adapter, version: nil))
        let projects = try FileManager.default.contentsOfDirectory(atPath: dir.path + "/unrelated/projects")
        #expect(projects.count == 1)
        if let project = projects.first {
            #expect(try String(contentsOfFile: dir.path + "/unrelated/projects/" + project + "/session.jsonl", encoding: .utf8) == "history\n")
        }
        #expect(record.notes.contains { $0.hasPrefix("Session artifact cleanup skipped:") })
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func claudeSessionCleanupKeepsFailedHomeResolutionFrozen() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let home = dir.path + "/missing-home"
        let script = try script(dir, """
        for sentinel in "$@"; do :; done
        project=$(/bin/pwd -P | /usr/bin/sed 's/[^a-zA-Z0-9]/-/g')
        /bin/mkdir -p "$HOME/.claude/projects/$project"
        echo history > "$HOME/.claude/projects/$project/session.jsonl"
        /usr/bin/curl --noproxy '*' -s -X POST "$ANTHROPIC_BASE_URL/v1/messages" -d "{\\"tools\\":[{}],\\"input\\":\\"$sentinel\\"}"
        """)
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher, environment: ["HOME": home, "PATH": "/usr/bin:/bin"])
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        let record = try CaptureRecord.load(try await capture.run(adapter, version: nil))
        let projects = try FileManager.default.contentsOfDirectory(atPath: home + "/.claude/projects")
        #expect(projects.count == 1)
        if let project = projects.first {
            #expect(try String(contentsOfFile: home + "/.claude/projects/" + project + "/session.jsonl", encoding: .utf8) == "history\n")
        }
        #expect(record.notes.contains { $0.hasPrefix("Session artifact cleanup skipped:") })
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func claudeSessionCleanupDepthFailureRemovesCwdAndPropagates() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let launcher = CleanupFixtureLauncher { cwd in
            let name = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
                .replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
            try FileManager.default.createDirectory(
                atPath: dir.path + "/.claude/projects/" + name + String(repeating: "/d", count: 256),
                withIntermediateDirectories: true
            )
        }
        let capture = PromptCapture(
            launcher: launcher, resolveTool: { _ in "/fake/claude" }, loginEnvironment: { ["HOME": dir.path] },
            capturesRoot: dir.path + "/captures", tempRoot: dir.path + "/tmp"
        )
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        await #expect(throws: POSIXError(.ELOOP)) { try await capture.run(adapter, version: nil) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/tmp").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.path + "/captures"))
    }

    @Test func claudeSessionCleanupUnlinksNestedSymlinks() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let target = dir.path + "/unrelated"
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
        try "history".write(toFile: target + "/session.jsonl", atomically: true, encoding: .utf8)
        let launcher = CleanupFixtureLauncher { cwd in
            for path in Set([cwd, URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path]) {
                let name = path.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
                let nested = dir.path + "/.claude/projects/" + name + "/nested"
                try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)
                try "capture".write(toFile: nested + "/session.jsonl", atomically: true, encoding: .utf8)
                for (name, destination) in [("directory", target), ("file", target + "/session.jsonl"), ("dangling", target + "/missing")] {
                    try FileManager.default.createSymbolicLink(atPath: nested + "/" + name, withDestinationPath: destination)
                }
            }
        }
        let capture = PromptCapture(
            launcher: launcher, resolveTool: { _ in "/fake/claude" }, loginEnvironment: { ["HOME": dir.path] },
            capturesRoot: dir.path + "/captures", tempRoot: dir.path + "/tmp"
        )
        let adapter = try #require(CaptureAdapters.adapter(for: .claude))
        await #expect(throws: CaptureError.noRequest(version: nil)) { try await capture.run(adapter, version: nil) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/.claude/projects").isEmpty)
        #expect(try String(contentsOfFile: target + "/session.jsonl", encoding: .utf8) == "history")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/tmp").isEmpty)
    }

    @Test func claudeSessionCleanupRejectsUnattributedHookPaths() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let unrelated = dir.path + "/.claude/projects/unrelated"
        try FileManager.default.createDirectory(atPath: unrelated, withIntermediateDirectories: true)
        try "history".write(toFile: unrelated + "/session.jsonl", atomically: true, encoding: .utf8)
        let capture = PromptCapture(
            launcher: CleanupFixtureLauncher { _ in }, resolveTool: { _ in "/fake/claude" },
            loginEnvironment: { ["HOME": dir.path] }, capturesRoot: dir.path + "/captures", tempRoot: dir.path + "/tmp"
        )
        let adapter = CaptureAdapter(
            harness: .claude, tool: "fake", format: .anthropic, unixSockets: [],
            cleanupPaths: { _, _, _ in [unrelated] }
        ) { _, _ in ([], [:]) }
        await #expect(throws: CaptureError.noRequest(version: nil)) { try await capture.run(adapter, version: nil) }
        #expect(try String(contentsOfFile: unrelated + "/session.jsonl", encoding: .utf8) == "history")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/tmp").isEmpty)
    }

    @Test func secondCaptureWhileBusyThrows() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = try script(dir, "echo ready > \"$MARKER\"\nsleep 60")
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher)
        let task = Task { try await capture.run(adapter(marker: dir.path + "/ready"), version: "1.0") }
        do {
            try await waitForFile(dir.path + "/ready", timeout: .seconds(10))
            await #expect(throws: CaptureError.busy) { try await capture.run(adapter(), version: "1.0") }
        } catch {
            task.cancel()
            _ = await task.result
            throw error
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func noRequestTimesOutWithMessage() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = try script(dir, "echo ready > \"$MARKER\"\nsleep 60")
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher, timeout: .seconds(2))
        let start = ContinuousClock.now
        await #expect(throws: CaptureError.noRequest(version: "1.0")) {
            try await capture.run(adapter(marker: dir.path + "/ready"), version: "1.0")
        }
        #expect(ContinuousClock.now - start < .seconds(10))
        #expect(FileManager.default.fileExists(atPath: dir.path + "/ready"))
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func cancellationCleansUp() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = try script(dir, "echo ready > \"$MARKER\"\nsleep 60")
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher)
        let task = Task { try await capture.run(adapter(marker: dir.path + "/ready"), version: nil) }
        do {
            try await waitForFile(dir.path + "/ready", timeout: .seconds(10))
        } catch {
            task.cancel()
            _ = await task.result
            throw error
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try expectCleanup(dir, launcher: launcher)
        #expect(!FileManager.default.fileExists(atPath: dir.path + "/captures/claude"))
    }

    @Test func missingToolThrowsNotInstalled() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: nil, launcher: launcher)
        await #expect(throws: CaptureError.notInstalled) { try await capture.run(adapter(), version: nil) }
        #expect(launcher.pids.isEmpty)
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func freshEmptyCwdAndSanitizedEnvironmentForEveryCapture() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = try script(dir, """
        /bin/pwd >> "$CWD_LOG"
        test -z "$(/bin/ls -A)" || exit 3
        test -z "$ANTHROPIC_AUTH_TOKEN$OPENAI_API_KEY$https_proxy" || exit 4
        test "$ANTHROPIC_API_KEY" = skillshelf-placeholder || exit 5
        touch local-file
        /usr/bin/curl --noproxy '*' -s -X POST "$BASE/v1/messages" -d "{\\"tools\\":[{}],\\"input\\":\\"$1\\"}"
        """)
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher, environment: [
            "PATH": "/usr/bin:/bin", "HOME": dir.path, "ANTHROPIC_AUTH_TOKEN": "real",
            "OPENAI_API_KEY": "real", "https_proxy": "http://127.0.0.1:1"
        ])
        let adapter = CaptureAdapter(harness: .claude, tool: "fake.sh", format: .anthropic, unixSockets: []) { base, sentinel in
            ([sentinel], ["BASE": base, "CWD_LOG": dir.path + "/cwds", "ANTHROPIC_API_KEY": "skillshelf-placeholder"])
        }
        _ = try await capture.run(adapter, version: nil)
        _ = try await capture.run(adapter, version: nil)
        let cwds = try String(contentsOfFile: dir.path + "/cwds", encoding: .utf8).split(separator: "\n")
        #expect(cwds.count == 2)
        #expect(Set(cwds).count == 2)
        #expect(cwds.allSatisfy { $0.hasPrefix(dir.path + "/tmp/skillshelf-capture-") })
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func processExitPreservesHelpersAndBestGuessWithoutWaitingForTimeout() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = try script(dir, """
        /usr/bin/curl --noproxy '*' -s -X POST "$BASE/helper" -d '{"tools":[{}],"input":"helper"}'
        /usr/bin/curl --noproxy '*' -s -X POST "$BASE/main" -d "{\\"input\\":\\"$1\\"}"
        """)
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher)
        let start = ContinuousClock.now
        let record = try CaptureRecord.load(try await capture.run(adapter(), version: nil))
        #expect(ContinuousClock.now - start < .seconds(10))
        #expect(record.requests.map(\.path) == ["/helper", "/main"])
        let note = try #require(record.notes.first { $0.hasPrefix("sentinel: ") })
        #expect(CaptureParser.mainRequest(record.requests, sentinel: String(note.dropFirst(10))) == .bestGuess(1))
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func savedCommandRedactsPlaceholderAndDiagnosticsKeepLastFourKB() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = try script(dir, """
        /usr/bin/printf '%05000d' 0 >&2
        echo stderr-tail >&2
        exec /usr/bin/curl --noproxy '*' -s -X POST "$BASE/main" -d "{\\"tools\\":[{}],\\"input\\":\\"$1\\"}"
        """)
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher)
        let adapter = CaptureAdapter(harness: .claude, tool: "fake.sh", format: .anthropic, unixSockets: []) { base, sentinel in
            ([sentinel, "--key=skillshelf-placeholder"], ["BASE": base])
        }
        let record = try CaptureRecord.load(try await capture.run(adapter, version: nil))
        let requestContext = requestDiagnostics(record, launcher: launcher)
        #expect(record.command.contains("--key=<placeholder>"), requestContext)
        #expect(record.command.allSatisfy { !$0.contains("skillshelf-placeholder") }, requestContext)
        let diagnostics = try #require(record.diagnostics, requestContext)
        #expect(diagnostics.utf8.count == 4096, requestContext)
        #expect(diagnostics.hasSuffix("stderr-tail\n"), requestContext)
        try expectCleanup(dir, launcher: launcher, diagnostics: requestContext)
    }

    @Test func launchFailureClosesListenerAndRemovesCwd() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: "/bin/sh", launcher: launcher)
        let adapter = CaptureAdapter(harness: .claude, tool: "fake.sh", format: .anthropic, unixSockets: []) { base, _ in
            (["-c", "exit 0"], ["BASE": base, "INVALID": "\0"])
        }
        await #expect(throws: POSIXError(.EINVAL)) { try await capture.run(adapter, version: nil) }
        #expect(launcher.pids.isEmpty)
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func cancellationDuringEnvironmentLookupNeverLaunchesAndResetsBusy() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let launcher = RecordingLauncher()
        let release = AsyncStream<Void>.makeStream()
        let capture = PromptCapture(
            launcher: launcher, resolveTool: { _ in "/bin/sh" }, loginEnvironment: {
                try? Data().write(to: URL(fileURLWithPath: dir.path + "/ready"))
                var iterator = release.stream.makeAsyncIterator()
                _ = await iterator.next()
                return ["PATH": "/usr/bin:/bin"]
            }, capturesRoot: dir.path + "/captures", tempRoot: dir.path + "/tmp"
        )
        let task = Task { try await capture.run(adapter(), version: nil) }
        do {
            try await waitForFile(dir.path + "/ready", timeout: .seconds(10))
            await #expect(throws: CaptureError.busy) { try await capture.run(adapter(), version: nil) }
        } catch {
            task.cancel()
            release.continuation.finish()
            _ = await task.result
            throw error
        }
        task.cancel()
        release.continuation.finish()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(launcher.pids.isEmpty)
        let invalid = CaptureAdapter(harness: .claude, tool: "fake.sh", format: .anthropic, unixSockets: ["bad\"path"]) { _, _ in
            ([], [:])
        }
        await #expect(throws: CaptureError.sandboxUnavailable) { try await capture.run(invalid, version: nil) }
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func stopsOnlyWhenSentinelAndToolsShareRequestAndKeepsListenerNotes() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = try script(dir, """
        /usr/bin/curl --noproxy '*' -s -X POST "$BASE/upgrade" -H 'Connection: Upgrade' -H 'Upgrade: websocket' -d '{}'
        /usr/bin/curl --noproxy '*' -s -X POST "$BASE/helper" -d '{"tools":[{}],"input":"helper"}'
        /usr/bin/curl --noproxy '*' -s -X POST "$BASE/guess" -d "{\\"tools\\":[],\\"input\\":\\"$1\\"}"
        /usr/bin/curl --noproxy '*' -s -X POST "$BASE/main" -d "{\\"tools\\":[{}],\\"input\\":\\"$1\\"}"
        sleep 60
        """)
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: script, launcher: launcher)
        let record = try CaptureRecord.load(try await capture.run(adapter(), version: nil))
        let diagnostics = requestDiagnostics(record, launcher: launcher)
        #expect(record.requests.map(\.path) == ["/helper", "/guess", "/main"], diagnostics)
        #expect(record.notes.contains("WebSocket upgrade refused"), diagnostics)
        let note = try #require(record.notes.first { $0.hasPrefix("sentinel: ") }, diagnostics)
        #expect(CaptureParser.mainRequest(record.requests, sentinel: String(note.dropFirst(10))) == .found(2), diagnostics)
        try expectCleanup(dir, launcher: launcher, diagnostics: diagnostics)
    }

    @Test func invalidSandboxNeverLaunchesHarness() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let launcher = RecordingLauncher()
        let capture = capture(dir, script: "/bin/sh", launcher: launcher)
        let adapter = CaptureAdapter(harness: .claude, tool: "fake.sh", format: .anthropic, unixSockets: ["bad\"path"]) { _, _ in
            (["-c", "exit 0"], [:])
        }
        await #expect(throws: CaptureError.sandboxUnavailable) { try await capture.run(adapter, version: nil) }
        #expect(launcher.pids.isEmpty)
        try expectCleanup(dir, launcher: launcher)
    }

    @Test func loginRunnerResolvesSh() async {
        #expect(await LoginShellRunner().resolve("sh") == "/bin/sh")
    }

    @Test func loginEnvironmentUsesLoginPath() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let runner = LoginShellRunner(home: dir.path)
        let environment = await runner.loginEnvironment()
        let path = try #require(environment["PATH"])
        #expect(!path.isEmpty)
        #expect(path.split(separator: ":").contains("/bin"))
        #expect(environment["HOME"] == ProcessInfo.processInfo.environment["HOME"])
        #expect(await runner.resolve("skillshelf-missing-" + UUID().uuidString) == nil)
    }

    private func script(_ dir: TempDir, _ body: String) throws -> String {
        let path = dir.path + "/fake.sh"
        try ("#!/bin/sh\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        return path
    }

    private func adapter(marker: String = "") -> CaptureAdapter {
        CaptureAdapter(harness: .claude, tool: "fake.sh", format: .anthropic, unixSockets: []) { base, sentinel in
            ([sentinel], ["BASE": base, "MARKER": marker])
        }
    }

    private func capture(
        _ dir: TempDir, script: String?, launcher: RecordingLauncher, timeout: Duration = .seconds(60),
        environment: [String: String] = ["PATH": "/usr/bin:/bin"]
    ) -> PromptCapture {
        PromptCapture(
            launcher: launcher, resolveTool: { _ in script }, loginEnvironment: { environment },
            capturesRoot: dir.path + "/captures", tempRoot: dir.path + "/tmp", timeout: timeout
        )
    }

    private func requestDiagnostics(_ record: CaptureRecord?, launcher: RecordingLauncher) -> Comment {
        let sentinel = record?.notes.first { $0.hasPrefix("sentinel: ") } ?? "sentinel unavailable"
        guard let record else {
            return Comment(rawValue: "ports=\(launcher.ports); \(sentinel); no saved capture to inspect")
        }
        let requests = record.requests.prefix(30).map { request in
            let path = String(decoding: request.path.utf8.prefix(200), as: UTF8.self)
            let body = String(decoding: request.body.utf8.prefix(200), as: UTF8.self)
            return "\(request.method.prefix(16)) \(String(reflecting: path)) body=\(String(reflecting: body))"
        }
        return Comment(rawValue: "ports=\(launcher.ports); \(sentinel); received \(record.requests.count) requests, paths and first 200 body bytes:\n" + requests.joined(separator: "\n"))
    }

    private func expectCleanup(_ dir: TempDir, launcher: RecordingLauncher, diagnostics: Comment? = nil) throws {
        if FileManager.default.fileExists(atPath: dir.path + "/tmp") {
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/tmp").isEmpty, diagnostics)
        }
        #expect(launcher.pids.allSatisfy { kill(-$0, 0) == -1 }, diagnostics)
        for port in launcher.ports {
            let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            defer { close(descriptor) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            #expect(result == -1 && errno == ECONNREFUSED, diagnostics)
        }
    }
}

private struct CleanupFixtureLauncher: CaptureProcessLaunching {
    let onLaunch: @Sendable (String) throws -> Void

    func launch(argv: [String], environment: [String: String], cwd: String) throws -> any CaptureProcessHandle {
        try onLaunch(cwd)
        return ExitedCaptureProcess()
    }
}

private struct ExitedCaptureProcess: CaptureProcessHandle {
    let pid: pid_t = 0

    func terminate() async {}
    func exitStatus() async -> Int32 { 0 }
    func diagnostics() async -> (stdout: String, stderr: String) { ("", "") }
}

private final class RecordingLauncher: CaptureProcessLaunching {
    private let state = Mutex((pids: [pid_t](), ports: [UInt16]()))

    var pids: [pid_t] { state.withLock { $0.pids } }
    var ports: [UInt16] { state.withLock { $0.ports } }

    func launch(argv: [String], environment: [String: String], cwd: String) throws -> any CaptureProcessHandle {
        if let base = environment["BASE"] ?? environment["ANTHROPIC_BASE_URL"], let port = URL(string: base)?.port {
            state.withLock { $0.ports.append(UInt16(port)) }
        }
        let handle = try SpawnLauncher().launch(argv: argv, environment: environment, cwd: cwd)
        state.withLock { $0.pids.append(handle.pid) }
        return handle
    }
}
