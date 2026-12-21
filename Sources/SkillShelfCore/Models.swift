import Foundation

public enum HarnessID: String, CaseIterable, Sendable, Identifiable, Hashable {
    case claude, codex, cursor, opencode, grok, antigravity, muse

    public var id: String { rawValue }

    public var detectionPaths: [String] {
        switch self {
        case .claude: [".claude"]
        case .codex: [".codex"]
        case .cursor: [".cursor"]
        case .opencode: [".config/opencode"]
        case .grok: [".grok"]
        case .antigravity: [".gemini", ".t3/tools/antigravity-acp", "/Applications/Antigravity.app"]
        case .muse: [".config/muse", ".local/share/muse"]
        }
    }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .opencode: "OpenCode"
        case .grok: "Grok"
        case .antigravity: "Antigravity"
        case .muse: "Muse Code"
        }
    }

    public var cliNames: [String] {
        switch self {
        case .claude: ["claude"]
        case .codex: ["codex"]
        case .cursor: ["cursor", "cursor-agent", "agent"]
        case .opencode: ["opencode"]
        case .grok: ["grok"]
        case .antigravity: ["agy", "antigravity"]
        case .muse: ["muse"]
        }
    }

    public var appBundleIDs: [String] {
        switch self {
        case .claude: ["com.anthropic.claudefordesktop"]
        case .codex: ["com.openai.codex", "com.openai.chat"]
        case .cursor: ["com.todesktop.230313mzl4w4u92"]
        case .opencode: ["ai.opencode.desktop", "sh.opencode.desktop"]
        case .grok, .muse: []
        case .antigravity: ["com.google.antigravity"]
        }
    }

    public var appNames: [String] {
        switch self {
        case .claude: ["Claude.app"]
        case .codex: ["Codex.app", "ChatGPT.app"]
        case .cursor: ["Cursor.app"]
        case .opencode: ["OpenCode.app"]
        case .grok, .muse: []
        case .antigravity: ["Antigravity.app"]
        }
    }
}

public struct HarnessInstallation: Sendable, Hashable, Identifiable {
    public struct Location: Sendable, Hashable, Identifiable {
        public let path: String
        public let exists: Bool

        public var id: String { path }

        public init(path: String, exists: Bool) {
            self.path = path
            self.exists = exists
        }
    }

    public let harness: HarnessID
    public let installed: Bool
    public let cliPath: String?
    public let cliResolvedPath: String?
    public let appPath: String?
    public let detectionLocations: [Location]

    public var id: HarnessID { harness }

    public init(
        harness: HarnessID,
        installed: Bool,
        cliPath: String?,
        cliResolvedPath: String?,
        appPath: String?,
        detectionLocations: [Location]
    ) {
        self.harness = harness
        self.installed = installed
        self.cliPath = cliPath
        self.cliResolvedPath = cliResolvedPath
        self.appPath = appPath
        self.detectionLocations = detectionLocations
    }
}

public enum RootKind: Sendable, Hashable {
    case user, builtIn, managed, plugin
}

public struct PluginRef: Sendable, Hashable {
    public let owner: HarnessID
    public let id: String
    public let removable: Bool

    public init(owner: HarnessID, id: String, removable: Bool) {
        self.owner = owner
        self.id = id
        self.removable = removable
    }
}

public struct Root: Sendable, Hashable {
    public let path: String
    public let kind: RootKind
    public let plugin: PluginRef?

    public init(path: String, kind: RootKind, plugin: PluginRef? = nil) {
        self.path = path
        self.kind = kind
        self.plugin = plugin
    }
}

public struct HarnessRoot: Sendable, Hashable {
    public let root: Root
    public let thirdParty: Bool

    public init(root: Root, thirdParty: Bool = false) {
        self.root = root
        self.thirdParty = thirdParty
    }
}

public enum Protection: Sendable, Hashable {
    case none
    case builtIn
    case managed
    case plugin(PluginRef)
}

public struct SkillEntry: Sendable, Hashable, Identifiable {
    public let root: Root
    public let folderName: String
    public let entryPath: String
    public let linkDestination: String?
    public let resolvedPath: String?
    public let name: String
    public let description: String
    public let protection: Protection
    public let lockReason: String?
    public let provider: String?

    public var id: String { entryPath }
    public var isDeletable: Bool { lockReason == nil }
    public var isSymlink: Bool { linkDestination != nil }
    public var isBroken: Bool { resolvedPath == nil }

    public init(
        root: Root,
        folderName: String,
        entryPath: String,
        linkDestination: String?,
        resolvedPath: String?,
        name: String,
        description: String,
        protection: Protection,
        lockReason: String? = nil,
        provider: String? = nil
    ) {
        self.root = root
        self.folderName = folderName
        self.entryPath = entryPath
        self.linkDestination = linkDestination
        self.resolvedPath = resolvedPath
        self.name = name
        self.description = description
        self.protection = protection
        self.lockReason = lockReason
        self.provider = provider
    }
}

public struct HarnessRow: Sendable, Hashable, Identifiable {
    public let entry: SkillEntry
    public let thirdParty: Bool
    public let duplicate: Bool

    public var id: String { entry.id }
}

public struct Snapshot: Sendable {
    public let generation: Int
    public let entries: [SkillEntry]
    let requiredLinks: Set<String>
    public let harnessRoots: [HarnessID: [HarnessRoot]]
    public let notes: [String]
    public let visible: [HarnessID: Set<String>]
    public let pendingVisibility: Set<HarnessID>
    public let prompts: [HarnessID: [PromptPart]]
    public let installations: [HarnessID: HarnessInstallation]
    public let isPartial: Bool
    let contentFingerprints: [String: String]

    public init(
        generation: Int,
        entries: [SkillEntry],
        harnessRoots: [HarnessID: [HarnessRoot]],
        notes: [String],
        visible: [HarnessID: Set<String>] = [:],
        pendingVisibility: Set<HarnessID> = [],
        prompts: [HarnessID: [PromptPart]] = [:],
        installations: [HarnessID: HarnessInstallation] = [:],
        isPartial: Bool = false,
        contentFingerprints: [String: String] = [:]
    ) {
        self.contentFingerprints = contentFingerprints
        self.generation = generation
        self.entries = entries
        requiredLinks = Self.requiredLinks(in: entries)
        self.harnessRoots = harnessRoots
        self.notes = notes
        self.visible = visible
        self.pendingVisibility = pendingVisibility
        self.prompts = prompts
        self.installations = installations
        self.isPartial = isPartial
    }

    public static let empty = Snapshot(generation: 0, entries: [], harnessRoots: [:], notes: [])

    public var harnesses: [HarnessID] {
        HarnessID.allCases.filter { harnessRoots[$0] != nil }
    }

    public var promptHarnesses: [HarnessID] {
        HarnessID.allCases.filter { prompts[$0] != nil }
    }

    public func rows(for harness: HarnessID) -> [HarnessRow] {
        if pendingVisibility.contains(harness) { return [] }
        let roots = harnessRoots[harness] ?? []
        var rows: [HarnessRow] = []
        for harnessRoot in roots {
            for entry in entries where entry.root.path == harnessRoot.root.path && isVisible(entry, to: harness) {
                rows.append(HarnessRow(entry: entry, thirdParty: harnessRoot.thirdParty, duplicate: false))
            }
        }
        var counts: [String: Int] = [:]
        for row in rows { counts[row.entry.folderName, default: 0] += 1 }
        return rows.map {
            HarnessRow(entry: $0.entry, thirdParty: $0.thirdParty, duplicate: counts[$0.entry.folderName, default: 0] > 1)
        }
    }

    public func allRows() -> [HarnessRow] {
        entries.map { HarnessRow(entry: $0, thirdParty: false, duplicate: false) }
    }

    public func shareableRows() -> [HarnessRow] {
        let candidates = entries.filter {
            $0.resolvedPath != nil && $0.root.kind == .user && $0.protection == .none
        }
        var order: [String] = []
        var grouped: [String: [SkillEntry]] = [:]
        for entry in candidates {
            guard let resolved = entry.resolvedPath else { continue }
            if grouped[resolved] == nil { order.append(resolved) }
            grouped[resolved, default: []].append(entry)
        }
        let representatives: [SkillEntry] = order.compactMap { resolved in
            guard let group = grouped[resolved] else { return nil }
            return group.first { !$0.isSymlink && $0.entryPath == resolved }
                ?? group.first { !$0.isSymlink }
                ?? group.first
        }
        .sorted {
            let cmp = $0.name.localizedCaseInsensitiveCompare($1.name)
            return cmp == .orderedSame ? $0.entryPath < $1.entryPath : cmp == .orderedAscending
        }
        var folderCounts: [String: Int] = [:]
        for entry in representatives {
            guard let resolved = entry.resolvedPath else { continue }
            let name = (resolved as NSString).lastPathComponent
            folderCounts[name, default: 0] += 1
        }
        return representatives.map { entry in
            let name = entry.resolvedPath.map { ($0 as NSString).lastPathComponent } ?? entry.folderName
            return HarnessRow(entry: entry, thirdParty: false, duplicate: folderCounts[name, default: 0] > 1)
        }
    }

    public func seenBy(_ entry: SkillEntry) -> [(HarnessID, Bool)] {
        HarnessID.allCases.compactMap { harness in
            guard isVisible(entry, to: harness),
                  let match = harnessRoots[harness]?.first(where: { $0.root.path == entry.root.path })
            else { return nil }
            return (harness, match.thirdParty)
        }
    }

    public func sharedHarnesses(for entry: SkillEntry) -> [(HarnessID, Bool)] {
        let matching: [SkillEntry]
        if let resolved = entry.resolvedPath {
            matching = entries.filter { $0.resolvedPath == resolved }
        } else {
            matching = [entry]
        }
        return HarnessID.allCases.compactMap { harness in
            guard !pendingVisibility.contains(harness), let roots = harnessRoots[harness] else { return nil }
            var foundThirdParty = false
            for candidate in matching where isVisible(candidate, to: harness) {
                guard let match = roots.first(where: { $0.root.path == candidate.root.path }) else { continue }
                if !match.thirdParty { return (harness, false) }
                foundThirdParty = true
            }
            return foundThirdParty ? (harness, true) : nil
        }
    }

    func isVisible(_ entry: SkillEntry, to harness: HarnessID) -> Bool {
        if pendingVisibility.contains(harness) { return false }
        return visible[harness].map { $0.contains(entry.entryPath) } ?? true
    }

    public func entry(id: String) -> SkillEntry? {
        entries.first { $0.id == id }
    }
}
