import Foundation

public struct PathExpectation: Sendable, Hashable {
    public let path: String
    public let linkDestination: String?
    public let fileNumber: UInt64?

    public init(path: String, linkDestination: String?, fileNumber: UInt64? = nil) {
        self.path = path
        self.linkDestination = linkDestination
        self.fileNumber = fileNumber
    }

    static func folder(_ path: String) -> PathExpectation {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let number = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        return PathExpectation(path: path, linkDestination: nil, fileNumber: number)
    }
}

public struct PluginUninstall: Sendable, Hashable {
    public let plugin: PluginRef
    public let tool: String
    public let arguments: [String]
    public let skills: [String]

    public var commandLine: String { ([tool] + arguments).joined(separator: " ") }
}

public struct DeleteOption: Sendable, Hashable, Identifiable {
    public enum Action: Sendable, Hashable {
        case trash(items: [PathExpectation], lockKey: String?)
        case uninstall(PluginUninstall)
    }

    public let title: String
    public let detail: String
    public let action: Action

    public var id: String { title }

    public var affectedPaths: [String] {
        switch action {
        case .trash(let items, _): items.map(\.path)
        case .uninstall(let uninstall): uninstall.skills
        }
    }
}

public enum DeletePlanner {
    public enum Result: Sendable {
        case blocked(String)
        case options([DeleteOption])
    }

    public static func lockReason(
        root: Root, entryPath: String, isSymlink: Bool, resolvedPath: String?, protection: Protection, layout: Layout
    ) -> String? {
        switch root.kind {
        case .builtIn:
            return "Built into the harness. It cannot be deleted here."
        case .managed:
            return "Claude re-downloads this skill. Turn it off on claude.ai instead."
        case .plugin:
            return pluginLockReason(root.plugin)
        case .user:
            break
        }
        if isSymlink { return nil }
        switch protection {
        case .builtIn, .managed:
            return "This folder belongs to the harness. It cannot be deleted here."
        case .plugin(let plugin):
            return pluginLockReason(plugin)
        case .none:
            guard Paths.canonical(entryPath) == entryPath else {
                let real = resolvedPath.map(layout.display) ?? "another folder"
                return "This skills folder is itself a link to \(real). Delete the skill there."
            }
            return nil
        }
    }

    static func pluginLockReason(_ plugin: PluginRef?) -> String? {
        guard let plugin, plugin.removable else {
            let owner = plugin?.owner.displayName ?? "its harness"
            return "\(owner) bundles or installs this plugin by default, so it cannot be uninstalled. Turn it off in \(owner)'s plugin settings instead."
        }
        return nil
    }

    public static func plan(for entry: SkillEntry, in snapshot: Snapshot, layout: Layout) -> Result {
        if let reason = entry.lockReason { return .blocked(reason) }
        if case .plugin = entry.root.kind, let plugin = entry.root.plugin {
            return .options([uninstallOption(plugin, snapshot)])
        }
        if entry.isSymlink {
            return .options(linkOptions(entry, snapshot, layout))
        }
        switch entry.protection {
        case .plugin(let plugin):
            return .options([uninstallOption(plugin, snapshot)])
        case .builtIn, .managed:
            return .blocked("This folder belongs to the harness. It cannot be deleted here.")
        case .none:
            let links = incomingLinks(to: entry.entryPath, snapshot)
            let detail = links.isEmpty
                ? "Moves the folder to the Trash."
                : "Moves the folder and \(links.count) link\(links.count == 1 ? "" : "s") to it to the Trash."
            return .options([DeleteOption(
                title: "Delete everywhere",
                detail: detail,
                action: .trash(items: links + [.folder(entry.entryPath)], lockKey: lockKey(for: entry.entryPath, layout))
            )])
        }
    }

    static func linkOptions(_ entry: SkillEntry, _ snapshot: Snapshot, _ layout: Layout) -> [DeleteOption] {
        let own = PathExpectation(path: entry.entryPath, linkDestination: entry.linkDestination)
        var options = [DeleteOption(
            title: "Remove this link",
            detail: "Moves only this link to the Trash. The skill folder stays.",
            action: .trash(items: [own], lockKey: nil)
        )]
        guard let resolved = entry.resolvedPath, entry.protection == .none else { return options }
        let links = incomingLinks(to: resolved, snapshot)
        if let owner = userRootFolder(at: resolved, snapshot) {
            options.append(DeleteOption(
                title: "Delete everywhere",
                detail: "Moves the folder and every link to it to the Trash.",
                action: .trash(items: links + [.folder(owner.entryPath)], lockKey: lockKey(for: owner.entryPath, layout))
            ))
        } else if links.count > 1 {
            options.append(DeleteOption(
                title: "Remove all links",
                detail: "The folder lives outside the skill folders (\(layout.display(resolved))), so it stays. Moves every link to it to the Trash.",
                action: .trash(items: links, lockKey: nil)
            ))
        }
        return options
    }

    static func uninstallOption(_ plugin: PluginRef, _ snapshot: Snapshot) -> DeleteOption {
        let skills = snapshot.entries.filter { $0.root.plugin == plugin }.map(\.name)
        let tool: String
        let arguments: [String]
        switch plugin.owner {
        case .codex:
            tool = "codex"
            arguments = ["plugin", "remove", plugin.id]
        default:
            tool = "claude"
            arguments = ["plugin", "uninstall", plugin.id, "--scope", "user"]
        }
        let uninstall = PluginUninstall(plugin: plugin, tool: tool, arguments: arguments, skills: skills)
        return DeleteOption(
            title: "Uninstall plugin \(plugin.id)",
            detail: "Runs `\(uninstall.commandLine)`. Removes every skill in the plugin.",
            action: .uninstall(uninstall)
        )
    }

    static func incomingLinks(to resolved: String, _ snapshot: Snapshot) -> [PathExpectation] {
        snapshot.entries
            .filter { $0.root.kind == .user && $0.isSymlink && $0.resolvedPath == resolved }
            .map { PathExpectation(path: $0.entryPath, linkDestination: $0.linkDestination) }
    }

    static func userRootFolder(at resolved: String, _ snapshot: Snapshot) -> SkillEntry? {
        snapshot.entries.first {
            !$0.isSymlink && $0.root.kind == .user && $0.entryPath == resolved && Paths.canonical($0.entryPath) == $0.entryPath
        }
    }

    static func lockKey(for path: String, _ layout: Layout) -> String? {
        let parent = (path as NSString).deletingLastPathComponent
        return parent == layout.agentsSkills ? (path as NSString).lastPathComponent : nil
    }
}

public struct PushStep: Sendable, Hashable, Identifiable {
    public enum Outcome: Sendable, Hashable {
        case present(via: String)
        case link(path: String, destination: String)
        case conflict(String)
    }

    public let harness: HarnessID
    public let outcome: Outcome
    public let target: String

    public var id: HarnessID { harness }
}

public enum PushPlanner {
    public enum Result: Sendable {
        case blocked(String)
        case steps([PushStep])
    }

    enum Found {
        case none, match, other(String)
    }

    public static func plan(for entry: SkillEntry, in snapshot: Snapshot, layout: Layout) -> Result {
        guard let target = entry.resolvedPath else { return .blocked("This link is broken.") }
        guard entry.root.kind == .user, entry.protection == .none else {
            return .blocked("Built-in, managed and plugin skills belong to their harness and cannot be pushed.")
        }
        let name = (target as NSString).lastPathComponent
        var planned = Set<String>()
        var steps: [PushStep] = []
        for harness in snapshot.harnesses {
            let roots = (snapshot.harnessRoots[harness] ?? []).filter { !$0.thirdParty }.map(\.root.path)
            var matchRoot: String?
            var clash: String?
            for root in roots {
                switch inspect(root: root, name: name, target: target, planned: planned) {
                case .none: break
                case .match: matchRoot = matchRoot ?? root
                case .other(let reason): clash = clash ?? "\(reason) in \(layout.display(root))."
                }
            }
            let outcome: PushStep.Outcome
            if let clash {
                outcome = .conflict(clash)
            } else if let matchRoot {
                outcome = .present(via: layout.display(matchRoot))
            } else {
                let pushRoot = layout.pushRoot(for: harness)
                let physicalRoot = physical(pushRoot)
                outcome = .link(path: pushRoot + "/" + name, destination: Paths.relative(from: physicalRoot, to: target))
                planned.insert(physicalRoot + "/" + name)
            }
            steps.append(PushStep(harness: harness, outcome: outcome, target: target))
        }
        return .steps(steps)
    }

    static func inspect(root: String, name: String, target: String, planned: Set<String>) -> Found {
        let path = root + "/" + name
        if planned.contains(physical(root) + "/" + name) { return .match }
        let files = FileManager.default
        let isLink = (try? files.destinationOfSymbolicLink(atPath: path)) != nil
        guard isLink || files.fileExists(atPath: path) else { return .none }
        guard let resolved = Paths.canonical(path) else { return .other("A broken link named \(name) is already") }
        guard resolved == target, files.fileExists(atPath: target + "/SKILL.md") else {
            return .other("A different \(name) is already")
        }
        return .match
    }

    static func physical(_ path: String) -> String {
        var existing = path
        var missing: [String] = []
        while Paths.canonical(existing) == nil, existing != "/", !existing.isEmpty {
            missing.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        let base = Paths.canonical(existing) ?? existing
        return ([base] + missing).joined(separator: "/")
    }
}

public struct OrganizeItem: Sendable, Hashable, Identifiable {
    public enum Action: Sendable, Hashable {
        case move(
            source: PathExpectation,
            destination: String,
            replaceSourceWithLink: Bool,
            retargetLinks: [PathExpectation]
        )
        case skip(reason: String)
    }

    public let entry: SkillEntry
    public let action: Action

    public var id: String { entry.id }
}

public struct OrganizePlan: Sendable, Hashable {
    public let items: [OrganizeItem]
    public let externalCount: Int
    public let alreadyOrganizedCount: Int

    public var moves: [OrganizeItem] {
        items.filter { if case .move = $0.action { true } else { false } }
    }

    public var skipped: [OrganizeItem] {
        items.filter { if case .skip = $0.action { true } else { false } }
    }
}

public enum OrganizePlanner {
    public static func plan(
        in snapshot: Snapshot,
        layout: Layout,
        entries: [SkillEntry]? = nil,
        keepRedundantLinks: Bool = false
    ) -> OrganizePlan {
        let candidates = entries ?? snapshot.shareableRows().map(\.entry)
        let canonicalAgents = Paths.canonical(layout.agentsSkills) ?? layout.agentsSkills
        var alreadyOrganized = 0
        var external = 0
        var movable: [SkillEntry] = []

        for entry in candidates {
            guard let resolved = entry.resolvedPath, entry.root.kind == .user, entry.protection == .none else { continue }
            if Paths.isInside(resolved, canonicalAgents) {
                alreadyOrganized += 1
                continue
            }
            guard let owner = DeletePlanner.userRootFolder(at: resolved, snapshot) else {
                external += 1
                continue
            }
            if !movable.contains(where: { $0.id == owner.id }) {
                movable.append(owner)
            }
        }

        var nameCounts: [String: Int] = [:]
        for owner in movable {
            nameCounts[owner.folderName, default: 0] += 1
        }

        let files = FileManager.default
        var items: [OrganizeItem] = []
        for owner in movable {
            let name = owner.folderName
            let destination = layout.agentsSkills + "/" + name
            if nameCounts[name, default: 0] > 1 {
                items.append(OrganizeItem(
                    entry: owner,
                    action: .skip(reason: "Multiple distinct skills named \(name) exist. Resolve the conflict first.")
                ))
                continue
            }
            if (try? files.attributesOfItem(atPath: destination)) != nil {
                items.append(OrganizeItem(
                    entry: owner,
                    action: .skip(reason: "\(layout.display(destination)) already exists.")
                ))
                continue
            }
            let replaceWithLink = keepRedundantLinks || needsLinkAtOriginalRoot(owner.root.path, in: snapshot, layout: layout)
            let retargetLinks = DeletePlanner.incomingLinks(to: owner.entryPath, snapshot)
                .filter { $0.path != destination }
            items.append(OrganizeItem(
                entry: owner,
                action: .move(
                    source: .folder(owner.entryPath),
                    destination: destination,
                    replaceSourceWithLink: replaceWithLink,
                    retargetLinks: retargetLinks
                )
            ))
        }

        return OrganizePlan(items: items, externalCount: external, alreadyOrganizedCount: alreadyOrganized)
    }

    static func needsLinkAtOriginalRoot(_ rootPath: String, in snapshot: Snapshot, layout: Layout) -> Bool {
        let canonicalAgents = Paths.canonical(layout.agentsSkills) ?? layout.agentsSkills
        let owners = snapshot.harnesses.filter { harness in
            snapshot.harnessRoots[harness]?.contains { !$0.thirdParty && $0.root.path == rootPath } == true
        }
        if owners.isEmpty { return true }
        return owners.contains { harness in
            let readsAgents = snapshot.harnessRoots[harness]?.contains {
                !$0.thirdParty && (Paths.canonical($0.root.path) ?? $0.root.path) == canonicalAgents
            } == true
            return !readsAgents
        }
    }
}
