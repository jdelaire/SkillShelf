import Darwin
import Foundation

public struct CaptureWorkingDirectory: Sendable {
    public let raw: String
    public let canonical: String

    init(path: String, id: UUID) throws {
        let name = "skillshelf-capture-" + id.uuidString
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let canonical = url.resolvingSymlinksInPath()
        guard path.hasPrefix("/"), url.lastPathComponent == name, canonical.lastPathComponent == name else {
            throw POSIXError(.EINVAL)
        }
        self.raw = path
        self.canonical = canonical.path
    }

    func claudeProjectPaths(home: String) -> [String] {
        guard home.hasPrefix("/") else { return [] }
        return Set([raw, canonical]).map { path in
            home + "/.claude/projects/" + path.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
        }.sorted()
    }
}

public struct CaptureAdapter: Sendable {
    public let harness: HarnessID
    public let tool: String
    public let format: CaptureFormat
    public let unixSockets: [String]
    public let minimumTools: Int
    public let getResponses: [String: Data]
    public let cleanupPaths: @Sendable (_ home: String, _ cwd: CaptureWorkingDirectory, _ sentinel: String) -> [String]
    public let prepare: @Sendable (_ cwd: String, _ baseURL: String) throws -> [String: String]
    public let stdin: @Sendable (_ baseURL: String, _ sentinel: String) -> String?
    public let launch: @Sendable (_ baseURL: String, _ sentinel: String) -> (arguments: [String], environment: [String: String])

    public init(
        harness: HarnessID, tool: String, format: CaptureFormat, unixSockets: [String],
        minimumTools: Int = 1,
        getResponses: [String: Data] = [:],
        cleanupPaths: @escaping @Sendable (_ home: String, _ cwd: CaptureWorkingDirectory, _ sentinel: String) -> [String] = { _, _, _ in [] },
        prepare: @escaping @Sendable (_ cwd: String, _ baseURL: String) throws -> [String: String] = { _, _ in [:] },
        stdin: @escaping @Sendable (_ baseURL: String, _ sentinel: String) -> String? = { _, _ in nil },
        launch: @escaping @Sendable (_ baseURL: String, _ sentinel: String) -> (arguments: [String], environment: [String: String])
    ) {
        self.harness = harness
        self.tool = tool
        self.format = format
        self.unixSockets = unixSockets
        self.minimumTools = max(1, minimumTools)
        self.getResponses = getResponses
        self.cleanupPaths = cleanupPaths
        self.prepare = prepare
        self.stdin = stdin
        self.launch = launch
    }
}

public enum CaptureAdapters {
    public static let placeholder = "skillshelf-placeholder"

    public static func adapter(for harness: HarnessID) -> CaptureAdapter? {
        switch harness {
        case .claude:
            CaptureAdapter(
                harness: harness, tool: "claude", format: .anthropic, unixSockets: [], cleanupPaths: claudeProjectPaths
            ) { baseURL, sentinel in
                (["-p", "--no-session-persistence", sentinel], ["ANTHROPIC_BASE_URL": baseURL, "ANTHROPIC_API_KEY": placeholder])
            }
        case .codex:
            CaptureAdapter(harness: harness, tool: "codex", format: .openAI, unixSockets: []) { baseURL, sentinel in
                ([
                    "-c", "model_provider=skillshelf",
                    "-c", "model_providers.skillshelf.name=\"SkillShelf\"",
                    "-c", "model_providers.skillshelf.base_url=\"\(baseURL)/v1\"",
                    "-c", "model_providers.skillshelf.wire_api=\"responses\"",
                    "-c", "model_providers.skillshelf.env_key=\"SKILLSHELF_API_KEY\"",
                    "-c", "model_providers.skillshelf.supports_websockets=false",
                    "exec", "--ephemeral", "--skip-git-repo-check", sentinel
                ], ["SKILLSHELF_API_KEY": placeholder])
            }
        case .opencode:
            CaptureAdapter(harness: harness, tool: "opencode", format: .openAI, unixSockets: []) { baseURL, sentinel in
                let config: [String: Any] = [
                    "model": "skillshelf/capture",
                    "provider": ["skillshelf": [
                        "npm": "@ai-sdk/openai-compatible",
                        "name": "SkillShelf",
                        "options": ["baseURL": baseURL + "/v1", "apiKey": placeholder],
                        "models": ["capture": ["name": "Capture"]]
                    ]]
                ]
                let data = try! JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
                return (["run", sentinel], ["OPENCODE_CONFIG_CONTENT": String(decoding: data, as: UTF8.self), "OPENCODE_DB": ":memory:"])
            }
        case .grok:
            CaptureAdapter(
                harness: harness, tool: "grok", format: .openAI, unixSockets: [],
                minimumTools: 2,
                getResponses: [
                    "/v1/models": Data(#"{"object":"list","data":[{"id":"grok-4.6","object":"model"}]}"#.utf8)
                ],
                prepare: { cwd, baseURL in
                    let home = URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent(".grok-home", isDirectory: true).path
                    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    let config = """
                    [models]
                    default = "skillshelf-capture"

                    [model.skillshelf-capture]
                    model = "grok-4.6"
                    base_url = "\(baseURL)/v1"
                    api_key = "\(placeholder)"
                    api_backend = "chat_completions"
                    context_window = 128000
                    """
                    try Data(config.utf8).write(to: URL(fileURLWithPath: home + "/config.toml"), options: .atomic)
                    return ["GROK_HOME": home]
                }
            ) { baseURL, sentinel in
                (
                    ["-p", "--no-auto-update", "-m", "skillshelf-capture", sentinel],
                    ["GROK_MODELS_BASE_URL": baseURL + "/v1", "XAI_API_KEY": placeholder]
                )
            }
        case .muse:
            CaptureAdapter(
                harness: harness, tool: "muse", format: .openAI, unixSockets: [],
                getResponses: [
                    "/muse-code/models": Data(#"{"data":[{"id":"muse-wonder-1.0"}]}"#.utf8)
                ],
                stdin: { _, _ in placeholder + "\n" }
            ) { baseURL, sentinel in
                (
                    ["exec", "--base-url", baseURL, "--api-key-stdin", "--no-session-log", "--model", "muse-wonder-1.0", sentinel],
                    [:]
                )
            }
        case .cursor, .antigravity:
            nil
        }
    }

    private static func claudeProjectPaths(home: String, cwd: CaptureWorkingDirectory, sentinel: String) -> [String] {
        cwd.claudeProjectPaths(home: home)
    }

    public static func unavailableReason(for harness: HarnessID) -> String? {
        switch harness {
        case .cursor: "Prompt is assembled on Cursor's servers"
        case .antigravity: "Prompt is assembled on Antigravity's servers"
        case .claude, .codex, .opencode, .grok, .muse: nil
        }
    }
}

public enum DiagnosticNotes {
    public static func mcpFailures(_ text: String) -> [String] {
        let pattern = #"(?i)\bmcp(?:\s+server\s+|\]\s*|:\s*)["'“]?([\w.-]+)["'”]?.*\b(fail|error|could not connect|unable)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let line = String(line)
            if let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let range = Range(match.range(at: 1), in: line) {
                return "MCP server \(line[range]) failed"
            }
            guard line.range(of: #"(?i)\brmcp::.*\b(fatal|fail|error)"#, options: .regularExpression) != nil,
                  let range = line.range(of: #"https?://[^"'\s<>)]{1,}"#, options: .regularExpression),
                  let host = URL(string: String(line[range]))?.host else { return nil }
            return "MCP server \(host) failed"
        }
    }
}
