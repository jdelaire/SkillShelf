import Foundation

public enum SkillScanner {
    public static let discoveryTimeout: Duration = .seconds(15)

    public struct Inputs: Sendable {
        public var claudePluginRoots: [Root]
        public var codexPluginRoots: [Root]
        public var grokCompat: PluginReaders.GrokCompat
        public var notes: [String]
        public var visible: [HarnessID: Set<String>] = [:]
        public var pendingVisibility: Set<HarnessID> = []
        public var cliPaths: [HarnessID: String] = [:]
        public var isPartial = false

        public init(
            claudePluginRoots: [Root] = [],
            codexPluginRoots: [Root] = [],
            grokCompat: PluginReaders.GrokCompat = .init(),
            notes: [String] = []
        ) {
            self.claudePluginRoots = claudePluginRoots
            self.codexPluginRoots = codexPluginRoots
            self.grokCompat = grokCompat
            self.notes = notes
        }
    }

    private struct ProtectionIndex {
        let guarded: [(root: Root, path: String)]
        let protectedPrefixes: [String]
        let claudeSynced: String

        init(guarded: [Root], layout: Layout) {
            self.guarded = guarded.map { (root: $0, path: Paths.canonical($0.path) ?? $0.path) }
            self.protectedPrefixes = layout.protectedPrefixes.map { Paths.canonical($0) ?? $0 }
            self.claudeSynced = Paths.canonical(layout.claudeSynced) ?? layout.claudeSynced
        }

        func protection(for resolved: String) -> Protection {
            for item in guarded where item.root.kind == .plugin && Paths.isInside(resolved, item.path) {
                if let plugin = item.root.plugin { return .plugin(plugin) }
            }
            for item in guarded where Paths.isInside(resolved, item.path) {
                switch item.root.kind {
                case .managed: return .managed
                case .builtIn: return .builtIn
                case .plugin, .user: break
                }
            }
            for canonicalPrefix in protectedPrefixes where Paths.isInside(resolved, canonicalPrefix) {
                return Paths.isInside(resolved, claudeSynced) ? .managed : .builtIn
            }
            return .none
        }
    }

    public static func needsExternalDiscovery(layout: Layout) -> Bool {
        layout.isInstalled(.codex) || layout.isInstalled(.muse)
    }

    @concurrent
    public static func scanLocal(layout: Layout, generation: Int) async -> Snapshot {
        var inputs = localInputs(layout: layout)
        if layout.isInstalled(.muse) {
            inputs.pendingVisibility.insert(.muse)
        }
        inputs.isPartial = needsExternalDiscovery(layout: layout)
        return snapshot(layout: layout, inputs: inputs, generation: generation)
    }

    @concurrent
    public static func scan(layout: Layout, runner: any CommandRunning, generation: Int) async -> Snapshot {
        var inputs = localInputs(layout: layout)
        async let codexTask = scanCodexPlugins(layout: layout, runner: runner)
        async let museTask = scanMuseVisibility(layout: layout, runner: runner)
        async let cliTask = resolveCLIPaths(runner: runner)
        let codex = await codexTask
        let muse = await museTask
        inputs.cliPaths = await cliTask
        inputs.codexPluginRoots = codex.roots
        if let note = codex.note { inputs.notes.append(note) }
        if let visible = muse.visible { inputs.visible[.muse] = visible }
        if let note = muse.note { inputs.notes.append(note) }
        return snapshot(layout: layout, inputs: inputs, generation: generation)
    }

    private static func resolveCLIPaths(runner: any CommandRunning) async -> [HarnessID: String] {
        var resolved: [HarnessID: String] = [:]
        for harness in HarnessID.allCases {
            for tool in harness.cliNames {
                if let path = await runner.resolveExecutable(tool) {
                    resolved[harness] = path
                    break
                }
            }
        }
        return resolved
    }

    private static func buildInstallations(layout: Layout, cliPaths: [HarnessID: String]) -> [HarnessID: HarnessInstallation] {
        let files = FileManager.default
        var result: [HarnessID: HarnessInstallation] = [:]
        for harness in HarnessID.allCases {
            let locations = harness.detectionPaths.map { marker in
                let full = marker.hasPrefix("/") ? marker : layout.path(marker)
                return HarnessInstallation.Location(path: full, exists: files.fileExists(atPath: full))
            }
            let appCandidates = harness.appNames.flatMap { name in
                [layout.applications + "/" + name, layout.path("Applications/" + name)]
            }
            let appPath = appCandidates.first { files.fileExists(atPath: $0) }
            let cliPath = cliPaths[harness]
            let cliResolved = cliPath.flatMap { Paths.canonical($0) }
            let installed = locations.contains(where: \.exists) || cliPath != nil || appPath != nil
            result[harness] = HarnessInstallation(
                harness: harness,
                installed: installed,
                cliPath: cliPath,
                cliResolvedPath: cliResolved,
                appPath: appPath,
                detectionLocations: locations
            )
        }
        return result
    }

    private static func localInputs(layout: Layout) -> Inputs {
        let files = FileManager.default
        var notes: [String] = []
        let claudePlugins = PluginReaders.claudeRoots(
            installed: files.contents(atPath: layout.claudeInstalledPlugins),
            settings: files.contents(atPath: layout.claudeSettings)
        )
        let grokConfig = files.contents(atPath: layout.grokConfig).map { String(decoding: $0, as: UTF8.self) }
        let compat = PluginReaders.grokCompat(config: grokConfig)
        if compat.hasSkillsSection {
            notes.append("Grok has a [skills] section in config.toml. Extra paths and disabled skills there are not reflected.")
        }
        if let opencode = files.contents(atPath: layout.opencodeConfig), String(decoding: opencode, as: UTF8.self).contains("\"skills\"") {
            notes.append("OpenCode config sets skills options. Extra paths there are not reflected.")
        }
        if files.fileExists(atPath: layout.grokRegistry) {
            notes.append("Grok plugin skills are not listed yet.")
        }
        return Inputs(claudePluginRoots: claudePlugins, grokCompat: compat, notes: notes)
    }

    private static func scanCodexPlugins(layout: Layout, runner: any CommandRunning) async -> (roots: [Root], note: String?) {
        guard layout.isInstalled(.codex) else { return ([], nil) }
        do {
            let result = try await runner.run("codex", ["plugin", "list", "--json"], timeout: discoveryTimeout)
            if result.status == 0 {
                return (PluginReaders.codexRoots(listJSON: Data(result.output.utf8), cache: layout.codexPluginCache), nil)
            }
            return ([], "Codex plugins not listed: `codex plugin list` exited with \(result.status).")
        } catch {
            return ([], "Codex plugins not listed: \(error.localizedDescription)")
        }
    }

    private static func scanMuseVisibility(layout: Layout, runner: any CommandRunning) async -> (visible: Set<String>?, note: String?) {
        guard layout.isInstalled(.muse) else { return (nil, nil) }
        if let result = try? await runner.run("muse", ["skills", "list", "--json"], timeout: discoveryTimeout),
           result.status == 0,
           let paths = PluginReaders.museEntryPaths(listJSON: Data(result.output.utf8), layout: layout) {
            return (paths, nil)
        }
        return (nil, "Muse Code skills not confirmed with `muse skills list`; showing every folder Muse reads.")
    }

    public static func harnessRoots(layout: Layout, inputs: Inputs) -> [HarnessID: [HarnessRoot]] {
        let user = { (path: String) in Root(path: path, kind: .user) }
        let synced = subdirectories(layout.claudeSynced).map { Root(path: $0, kind: .managed) }
        let claudeSkills = user(layout.claudeSkills)
        let codexSkills = user(layout.codexSkills)
        let agents = user(layout.agentsSkills)
        let cursorSkills = user(layout.cursorSkills)
        let grokSkills = user(layout.grokSkills)

        var grok = [HarnessRoot(root: grokSkills), HarnessRoot(root: agents)]
        if inputs.grokCompat.claudeSkills { grok.append(HarnessRoot(root: claudeSkills)) }
        if inputs.grokCompat.cursorSkills { grok.append(HarnessRoot(root: cursorSkills)) }
        grok.append(HarnessRoot(root: Root(path: layout.grokBundled, kind: .builtIn)))

        let all: [HarnessID: [HarnessRoot]] = [
            .claude: [HarnessRoot(root: claudeSkills)]
                + synced.map { HarnessRoot(root: $0) }
                + inputs.claudePluginRoots.map { HarnessRoot(root: $0) },
            .codex: [HarnessRoot(root: codexSkills), HarnessRoot(root: agents),
                     HarnessRoot(root: Root(path: layout.codexSystem, kind: .builtIn))]
                + inputs.codexPluginRoots.map { HarnessRoot(root: $0) },
            .cursor: [HarnessRoot(root: cursorSkills), HarnessRoot(root: agents),
                      HarnessRoot(root: Root(path: layout.cursorBuiltIn, kind: .builtIn)),
                      HarnessRoot(root: claudeSkills, thirdParty: true),
                      HarnessRoot(root: codexSkills, thirdParty: true),
                      HarnessRoot(root: grokSkills, thirdParty: true)]
                + inputs.claudePluginRoots.map { HarnessRoot(root: $0, thirdParty: true) },
            .opencode: [HarnessRoot(root: user(layout.opencodeSkills)), HarnessRoot(root: user(layout.opencodeSkill)),
                        HarnessRoot(root: claudeSkills), HarnessRoot(root: agents)],
            .grok: grok,
            .antigravity: [HarnessRoot(root: user(layout.antigravitySkills)),
                           HarnessRoot(root: user(layout.antigravityCLISkills)),
                           HarnessRoot(root: user(layout.antigravityLegacySkills))]
                + subdirectories(layout.antigravityPlugins).map {
                    let name = ($0 as NSString).lastPathComponent
                    return HarnessRoot(root: Root(
                        path: $0 + "/skills", kind: .plugin,
                        plugin: PluginRef(owner: .antigravity, id: name, removable: false)
                    ))
                },
            .muse: [HarnessRoot(root: user(layout.museSkills)), HarnessRoot(root: claudeSkills),
                    HarnessRoot(root: agents), HarnessRoot(root: codexSkills),
                    HarnessRoot(root: Root(path: layout.museBundled, kind: .builtIn))],
        ]
        return all.filter { layout.isInstalled($0.key) }
    }

    public static func snapshot(layout: Layout, inputs: Inputs, generation: Int) -> Snapshot {
        let harnessRoots = harnessRoots(layout: layout, inputs: inputs)
        var seen = Set<String>()
        var roots: [Root] = []
        for harness in HarnessID.allCases {
            for harnessRoot in harnessRoots[harness] ?? [] where seen.insert(harnessRoot.root.path).inserted {
                roots.append(harnessRoot.root)
            }
        }
        let protectionIndex = ProtectionIndex(guarded: roots.filter { $0.kind != .user }, layout: layout)
        let providers = ProviderResolver(
            agentsSkills: layout.agentsSkills,
            lock: FileManager.default.contents(atPath: layout.agentsLock)
        )
        let entries = roots.flatMap {
            scanRoot($0, protectionIndex: protectionIndex, providers: providers, layout: layout)
        }
        let files = InstructionFiles()
        let environment = ProcessInfo.processInfo.environment
        var prompts: [HarnessID: [PromptPart]] = [:]
        for harness in HarnessID.allCases where layout.isInstalledForPrompts(harness, environment: environment) {
            prompts[harness] = InstructionReader.parts(layout: layout, harness: harness, environment: environment, files: files)
        }
        let installations = buildInstallations(layout: layout, cliPaths: inputs.cliPaths)
        return Snapshot(
            generation: generation, entries: entries, harnessRoots: harnessRoots, notes: inputs.notes,
            visible: inputs.visible, pendingVisibility: inputs.pendingVisibility, prompts: prompts,
            installations: installations, isPartial: inputs.isPartial,
            contentFingerprints: ContentFingerprint.fingerprints(for: entries)
        )
    }

    private static func scanRoot(_ root: Root, protectionIndex: ProtectionIndex, providers: ProviderResolver, layout: Layout) -> [SkillEntry] {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: root.path) else { return [] }
        var entries: [SkillEntry] = []
        for folder in names.sorted() where !folder.hasPrefix(".") {
            let entryPath = root.path + "/" + folder
            let destination = try? files.destinationOfSymbolicLink(atPath: entryPath)
            let resolved = Paths.canonical(entryPath)
            if let resolved {
                var isDirectory: ObjCBool = false
                guard files.fileExists(atPath: resolved, isDirectory: &isDirectory), isDirectory.boolValue,
                      files.fileExists(atPath: resolved + "/SKILL.md")
                else { continue }
            } else if destination == nil {
                continue
            }
            let fields = resolved
                .flatMap { files.contents(atPath: $0 + "/SKILL.md") }
                .map { Frontmatter.parse(String(decoding: $0, as: UTF8.self)) } ?? [:]
            let protection = resolved.map { protectionIndex.protection(for: $0) } ?? .none
            let description = fields["description"] ?? ""
            entries.append(SkillEntry(
                root: root,
                folderName: folder,
                entryPath: entryPath,
                linkDestination: destination,
                resolvedPath: resolved,
                name: fields["name"] ?? folder,
                description: description,
                protection: protection,
                lockReason: DeletePlanner.lockReason(
                    root: root, entryPath: entryPath, isSymlink: destination != nil,
                    resolvedPath: resolved, protection: protection, layout: layout
                ),
                provider: providers.provider(
                    root: root, folderName: folder, resolvedPath: resolved, description: description
                )
            ))
        }
        return entries
    }

    static func subdirectories(_ path: String) -> [String] {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: path) else { return [] }
        return names.sorted().filter { !$0.hasPrefix(".") }.map { path + "/" + $0 }.filter {
            var isDirectory: ObjCBool = false
            return files.fileExists(atPath: $0, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }
}
