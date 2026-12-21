import CryptoKit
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

    public static func batchPlan(for entries: [SkillEntry], in snapshot: Snapshot, layout: Layout) -> BatchDeletePlan {
        var blocked: [BatchDeleteBlocked] = []
        var linkOnlyItems: [PathExpectation] = []
        var linkOnlySeen = Set<String>()
        var everywhereItems: [PathExpectation] = []
        var everywhereSeen = Set<String>()
        var lockKeys: [String] = []
        var lockKeySeen = Set<String>()
        var uninstalls: [PluginUninstall] = []
        var uninstallSeen = Set<String>()
        var linkEntryCount = 0
        var folderOrAllEntryCount = 0

        for entry in entries {
            switch plan(for: entry, in: snapshot, layout: layout) {
            case .blocked(let reason):
                blocked.append(BatchDeleteBlocked(entry: entry, reason: reason))
            case .options(let options):
                var handledLink = false
                for option in options {
                    switch option.action {
                    case .uninstall(let uninstall):
                        if uninstallSeen.insert("\(uninstall.plugin.owner.rawValue):\(uninstall.plugin.id)").inserted {
                            uninstalls.append(uninstall)
                        }
                    case .trash(let items, let key):
                        if option.title == "Remove this link" {
                            handledLink = true
                            linkEntryCount += 1
                            for item in items where linkOnlySeen.insert(item.path).inserted {
                                linkOnlyItems.append(item)
                            }
                        } else if option.title == "Delete everywhere" || option.title == "Remove all links" {
                            folderOrAllEntryCount += 1
                            for item in items where everywhereSeen.insert(item.path).inserted {
                                everywhereItems.append(item)
                            }
                            if let key, lockKeySeen.insert(key).inserted {
                                lockKeys.append(key)
                            }
                        }
                    }
                }
                if handledLink && options.count == 1 {
                    for option in options {
                        if case .trash(let items, _) = option.action {
                            for item in items where everywhereSeen.insert(item.path).inserted {
                                everywhereItems.append(item)
                            }
                        }
                    }
                }
            }
        }

        var resultOptions: [BatchDeleteOption] = []
        if !linkOnlyItems.isEmpty && folderOrAllEntryCount == 0 && uninstalls.isEmpty {
            resultOptions.append(BatchDeleteOption(
                title: "Remove \(linkOnlyItems.count) link\(linkOnlyItems.count == 1 ? "" : "s")",
                detail: "Moves only the selected links to the Trash. Skill folders stay.",
                items: linkOnlyItems,
                lockKeys: [],
                uninstalls: []
            ))
        } else {
            if !linkOnlyItems.isEmpty && linkEntryCount == entries.count - blocked.count && uninstalls.isEmpty {
                resultOptions.append(BatchDeleteOption(
                    title: "Remove \(linkOnlyItems.count) selected link\(linkOnlyItems.count == 1 ? "" : "s")",
                    detail: "Moves only the selected links to the Trash. Skill folders stay.",
                    items: linkOnlyItems,
                    lockKeys: [],
                    uninstalls: []
                ))
            }
            if !everywhereItems.isEmpty || !uninstalls.isEmpty {
                var detailParts: [String] = []
                if !everywhereItems.isEmpty {
                    let folders = everywhereItems.filter { $0.linkDestination == nil }.count
                    let links = everywhereItems.count - folders
                    if folders > 0 && links > 0 {
                        detailParts.append("Moves \(folders) folder\(folders == 1 ? "" : "s") and \(links) link\(links == 1 ? "" : "s") to the Trash.")
                    } else if folders > 0 {
                        detailParts.append("Moves \(folders) folder\(folders == 1 ? "" : "s") to the Trash.")
                    } else if links > 0 {
                        detailParts.append("Moves \(links) link\(links == 1 ? "" : "s") to the Trash.")
                    }
                }
                if !uninstalls.isEmpty {
                    detailParts.append("Uninstalls \(uninstalls.count) plugin\(uninstalls.count == 1 ? "" : "s").")
                }
                let title: String
                if !everywhereItems.isEmpty && !uninstalls.isEmpty {
                    title = "Delete selected everywhere & uninstall plugins"
                } else if !uninstalls.isEmpty {
                    title = "Uninstall \(uninstalls.count) plugin\(uninstalls.count == 1 ? "" : "s")"
                } else if everywhereItems.contains(where: { $0.linkDestination == nil }) {
                    title = "Delete everywhere"
                } else {
                    title = "Remove all links"
                }
                resultOptions.append(BatchDeleteOption(
                    title: title,
                    detail: detailParts.joined(separator: " "),
                    items: everywhereItems,
                    lockKeys: lockKeys,
                    uninstalls: uninstalls
                ))
            }
        }
        return BatchDeletePlan(blocked: blocked, options: resultOptions)
    }
}

public struct BatchDeleteBlocked: Sendable, Hashable, Identifiable {
    public let entry: SkillEntry
    public let reason: String
    public var id: String { entry.id }
}

public struct BatchDeleteOption: Sendable, Hashable, Identifiable {
    public let title: String
    public let detail: String
    public let items: [PathExpectation]
    public let lockKeys: [String]
    public let uninstalls: [PluginUninstall]

    public var id: String { title }

    public var affectedPaths: [String] {
        items.map(\.path) + uninstalls.flatMap(\.skills)
    }
}

public struct BatchDeletePlan: Sendable {
    public let blocked: [BatchDeleteBlocked]
    public let options: [BatchDeleteOption]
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

public struct BatchPushItem: Sendable, Identifiable {
    public let entry: SkillEntry
    public let result: PushPlanner.Result

    public var id: String { entry.id }

    public var linkCount: Int {
        guard case .steps(let steps) = result else { return 0 }
        return steps.filter { if case .link = $0.outcome { true } else { false } }.count
    }

    public var conflictCount: Int {
        guard case .steps(let steps) = result else { return 0 }
        return steps.filter { if case .conflict = $0.outcome { true } else { false } }.count
    }
}

public struct BatchPushPlan: Sendable {
    public let items: [BatchPushItem]

    public var allSteps: [PushStep] {
        items.flatMap { item -> [PushStep] in
            guard case .steps(let steps) = item.result else { return [] }
            return steps
        }
    }

    public var linkCount: Int {
        items.reduce(0) { $0 + $1.linkCount }
    }

    public var conflictCount: Int {
        items.reduce(0) { $0 + $1.conflictCount }
    }

    public var blockedCount: Int {
        items.filter { if case .blocked = $0.result { true } else { false } }.count
    }

    public var eligibleCount: Int {
        items.filter { $0.linkCount > 0 }.count
    }
}

public enum PushPlanner {
    public enum Result: Sendable {
        case blocked(String)
        case steps([PushStep])
    }

    enum Found {
        case none, match, other(String)
    }

    public static func batchPlan(for entries: [SkillEntry], in snapshot: Snapshot, layout: Layout) -> BatchPushPlan {
        var claimed: [String: (target: String, displayRoot: String)] = [:]
        var seenTargets = Set<String>()
        var items: [BatchPushItem] = []

        for entry in entries {
            if let resolved = entry.resolvedPath, !seenTargets.insert(resolved).inserted {
                continue
            }
            let result = plan(for: entry, in: snapshot, layout: layout, claimed: &claimed)
            items.append(BatchPushItem(entry: entry, result: result))
        }
        return BatchPushPlan(items: items)
    }

    public static func plan(for entry: SkillEntry, in snapshot: Snapshot, layout: Layout) -> Result {
        var claimed: [String: (target: String, displayRoot: String)] = [:]
        return plan(for: entry, in: snapshot, layout: layout, claimed: &claimed)
    }

    private static func plan(
        for entry: SkillEntry,
        in snapshot: Snapshot,
        layout: Layout,
        claimed: inout [String: (target: String, displayRoot: String)]
    ) -> Result {
        guard let target = entry.resolvedPath else { return .blocked("This link is broken.") }
        guard entry.root.kind == .user, entry.protection == .none else {
            return .blocked("Built-in, managed and plugin skills belong to their harness and cannot be pushed.")
        }
        let name = (target as NSString).lastPathComponent
        var steps: [PushStep] = []
        for harness in snapshot.harnesses {
            let roots = (snapshot.harnessRoots[harness] ?? []).filter { !$0.thirdParty }.map(\.root.path)
            var matchRoot: String?
            var clash: String?
            for root in roots {
                switch inspect(root: root, name: name, target: target, claimed: claimed) {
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
                let physicalPath = physicalRoot + "/" + name
                if let existing = claimed[physicalPath] {
                    if existing.target == target {
                        outcome = .present(via: existing.displayRoot)
                    } else {
                        outcome = .conflict("Another selected skill already links to \(layout.display(pushRoot)).")
                    }
                } else {
                    outcome = .link(path: pushRoot + "/" + name, destination: Paths.relative(from: physicalRoot, to: target))
                    claimed[physicalPath] = (target: target, displayRoot: layout.display(pushRoot))
                }
            }
            steps.append(PushStep(harness: harness, outcome: outcome, target: target))
        }
        return .steps(steps)
    }

    static func inspect(
        root: String,
        name: String,
        target: String,
        claimed: [String: (target: String, displayRoot: String)]
    ) -> Found {
        let path = root + "/" + name
        if let existing = claimed[physical(root) + "/" + name] {
            return existing.target == target ? .match : .other("Another selected skill named \(name) is planned")
        }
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

public struct DuplicateCleanup: Sendable, Hashable {
    public let expectation: PathExpectation
    public let replaceWithLink: Bool

    public init(expectation: PathExpectation, replaceWithLink: Bool) {
        self.expectation = expectation
        self.replaceWithLink = replaceWithLink
    }
}

public struct OrganizeConflictCandidate: Sendable, Hashable, Identifiable {
    public let entry: SkillEntry
    public let path: String
    public let expectation: PathExpectation
    public let fingerprint: String
    public let fileCount: Int
    public let modified: Date
    public let isInAgents: Bool

    public var id: String { path }
}

public struct OrganizeConflict: Sendable, Hashable, Identifiable {
    public let name: String
    public let destination: String
    public let candidates: [OrganizeConflictCandidate]
    public let allIdentical: Bool

    public var id: String { name }
}

public struct OrganizeItem: Sendable, Hashable, Identifiable {
    public enum Action: Sendable, Hashable {
        case move(
            source: PathExpectation,
            destination: String,
            replaceSourceWithLink: Bool,
            trashDuplicates: [DuplicateCleanup],
            retargetLinks: [PathExpectation]
        )
        case deduplicate(
            keeper: PathExpectation,
            trashDuplicates: [DuplicateCleanup],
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
    public let conflicts: [OrganizeConflict]
    public let selectedResolutions: [String: String]
    public let externalCount: Int
    public let alreadyOrganizedCount: Int

    public var moves: [OrganizeItem] {
        items.filter {
            switch $0.action {
            case .move, .deduplicate: true
            case .skip: false
            }
        }
    }

    public var skipped: [OrganizeItem] {
        items.filter { if case .skip = $0.action { true } else { false } }
    }

    public var trashedDuplicateCount: Int {
        items.reduce(0) { total, item in
            switch item.action {
            case .move(_, _, _, let duplicates, _), .deduplicate(_, let duplicates, _):
                return total + duplicates.count
            case .skip:
                return total
            }
        }
    }
}

public enum OrganizePlanner {
    public static func plan(
        in snapshot: Snapshot,
        layout: Layout,
        entries: [SkillEntry]? = nil,
        keepRedundantLinks: Bool = false,
        resolutions: [String: String?] = [:],
        allowExternalMove: Bool = false,
        requireVersionChoice: Bool = false
    ) -> OrganizePlan {
        let candidates = entries ?? snapshot.shareableRows().map(\.entry)
        let canonicalAgents = Paths.canonical(layout.agentsSkills) ?? layout.agentsSkills
        var alreadyOrganized = 0
        var external = 0
        var movable: [SkillEntry] = []
        var externalSources: [String: SkillEntry] = [:]

        for entry in candidates {
            guard let resolved = entry.resolvedPath, entry.root.kind == .user, entry.protection == .none else { continue }
            if Paths.isInside(resolved, canonicalAgents) {
                alreadyOrganized += 1
                continue
            }
            guard let owner = DeletePlanner.userRootFolder(at: resolved, snapshot) else {
                external += 1
                if externalSources[resolved] == nil { externalSources[resolved] = entry }
                continue
            }
            if !movable.contains(where: { $0.id == owner.id }) {
                movable.append(owner)
            }
        }

        var grouped: [String: [SkillEntry]] = [:]
        var order: [String] = []
        for owner in movable {
            if grouped[owner.folderName] == nil { order.append(owner.folderName) }
            grouped[owner.folderName, default: []].append(owner)
        }

        let files = FileManager.default
        var items: [OrganizeItem] = []
        var conflicts: [OrganizeConflict] = []
        var selectedResolutions: [String: String] = [:]

        for name in order {
            let group = grouped[name] ?? []
            guard let first = group.first else { continue }
            let destination = layout.agentsSkills + "/" + name
            let existingAtDestination = (try? files.attributesOfItem(atPath: destination)) != nil
            let existingAgentOwner: SkillEntry? = existingAtDestination
                ? DeletePlanner.userRootFolder(at: Paths.canonical(destination) ?? destination, snapshot)
                : nil

            if existingAtDestination && existingAgentOwner == nil {
                for owner in group {
                    items.append(OrganizeItem(
                        entry: owner,
                        action: .skip(reason: "\(layout.display(destination)) already exists and is not a skill folder.")
                    ))
                }
                continue
            }

            let conflictOwners = (existingAgentOwner.map { [$0] } ?? []) + group
            if conflictOwners.count > 1 {
                let rawInspected = conflictOwners.map { owner in
                    inspectCandidate(owner, isInAgents: Paths.isInside(owner.entryPath, canonicalAgents))
                }
                let allIdentical = Set(rawInspected.map(\.fingerprint)).count == 1
                let inspected = rawInspected.sorted {
                    if allIdentical && $0.isInAgents != $1.isInAgents { return $0.isInAgents }
                    if $0.modified != $1.modified { return $0.modified > $1.modified }
                    if $0.isInAgents != $1.isInAgents { return $0.isInAgents }
                    return $0.path < $1.path
                }
                let conflict = OrganizeConflict(
                    name: name, destination: destination, candidates: inspected, allIdentical: allIdentical
                )
                conflicts.append(conflict)

                let chosenPath: String?
                if let explicit = resolutions[name] {
                    chosenPath = explicit
                } else {
                    chosenPath = requireVersionChoice && !allIdentical ? nil : inspected.first?.path
                }

                guard let chosenPath, let winner = inspected.first(where: { $0.path == chosenPath }) else {
                    continue
                }
                selectedResolutions[name] = winner.path

                let losers = inspected.filter { $0.path != winner.path }
                let duplicateCleanups = losers.map { loser in
                    DuplicateCleanup(
                        expectation: loser.expectation,
                        replaceWithLink: loser.isInAgents ? false : (keepRedundantLinks || needsLinkAtOriginalRoot(loser.entry.root.path, in: snapshot, layout: layout))
                    )
                }
                var seenLinkPaths = Set<String>()
                var retargetLinks: [PathExpectation] = []
                for candidate in inspected where candidate.path != destination {
                    for link in DeletePlanner.incomingLinks(to: candidate.path, snapshot)
                        where link.path != destination && seenLinkPaths.insert(link.path).inserted {
                        retargetLinks.append(link)
                    }
                }

                if winner.isInAgents {
                    items.append(OrganizeItem(
                        entry: winner.entry,
                        action: .deduplicate(
                            keeper: winner.expectation,
                            trashDuplicates: duplicateCleanups,
                            retargetLinks: retargetLinks
                        )
                    ))
                } else {
                    let replaceSourceWithLink = keepRedundantLinks || needsLinkAtOriginalRoot(winner.entry.root.path, in: snapshot, layout: layout)
                    items.append(OrganizeItem(
                        entry: winner.entry,
                        action: .move(
                            source: winner.expectation,
                            destination: destination,
                            replaceSourceWithLink: replaceSourceWithLink,
                            trashDuplicates: duplicateCleanups,
                            retargetLinks: retargetLinks
                        )
                    ))
                }
                continue
            }

            let replaceWithLink = keepRedundantLinks || needsLinkAtOriginalRoot(first.root.path, in: snapshot, layout: layout)
            let retargetLinks = DeletePlanner.incomingLinks(to: first.entryPath, snapshot)
                .filter { $0.path != destination }
            items.append(OrganizeItem(
                entry: first,
                action: .move(
                    source: .folder(first.entryPath),
                    destination: destination,
                    replaceSourceWithLink: replaceWithLink,
                    trashDuplicates: [],
                    retargetLinks: retargetLinks
                )
            ))
        }

        if allowExternalMove, entries != nil, movable.isEmpty, externalSources.count == 1, let first = externalSources.first,
           isExternalSource(first.key, in: snapshot) {
            let source = first.key
            let destination = layout.agentsSkills + "/" + (source as NSString).lastPathComponent
            if canMoveExternal(source, layout: layout) {
                let links = DeletePlanner.incomingLinks(to: source, snapshot)
                items.append(OrganizeItem(
                    entry: first.value,
                    action: .move(
                        source: .folder(source),
                        destination: destination,
                        replaceSourceWithLink: true,
                        trashDuplicates: links.filter { $0.path == destination }
                            .map { DuplicateCleanup(expectation: $0, replaceWithLink: false) },
                        retargetLinks: links.filter { $0.path != destination }
                    )
                ))
                external = 0
            } else if (try? FileManager.default.attributesOfItem(atPath: destination)) != nil {
                items.append(OrganizeItem(
                    entry: first.value,
                    action: .skip(reason: "\(layout.display(destination)) already exists.")
                ))
                external = 0
            }
        }

        return OrganizePlan(
            items: items,
            conflicts: conflicts,
            selectedResolutions: selectedResolutions,
            externalCount: external,
            alreadyOrganizedCount: alreadyOrganized
        )
    }

    static func inspectCandidate(_ entry: SkillEntry, isInAgents: Bool) -> OrganizeConflictCandidate {
        let stats = fingerprintDirectory(entry.entryPath)
        return OrganizeConflictCandidate(
            entry: entry,
            path: entry.entryPath,
            expectation: .folder(entry.entryPath),
            fingerprint: stats.hash,
            fileCount: stats.fileCount,
            modified: stats.modified,
            isInAgents: isInAgents
        )
    }

    static func fingerprintDirectory(_ root: String) -> (hash: String, fileCount: Int, modified: Date) {
        let files = FileManager.default
        var hasher = SHA256()
        var fileCount = 0
        var latest = Date.distantPast

        func visit(_ directory: String, prefix: String) {
            guard let names = try? files.contentsOfDirectory(atPath: directory) else { return }
            for name in names.sorted() where name != ".DS_Store" {
                let full = directory + "/" + name
                let rel = prefix.isEmpty ? name : prefix + "/" + name
                guard let attributes = try? files.attributesOfItem(atPath: full),
                      let type = attributes[.type] as? FileAttributeType
                else { continue }
                if let mod = attributes[.modificationDate] as? Date, mod > latest {
                    latest = mod
                }
                if type == .typeDirectory {
                    hasher.update(data: Data(("D:" + rel + "\0").utf8))
                    visit(full, prefix: rel)
                } else if type == .typeSymbolicLink {
                    fileCount += 1
                    let target = (try? files.destinationOfSymbolicLink(atPath: full)) ?? ""
                    hasher.update(data: Data(("L:" + rel + "=" + target + "\0").utf8))
                } else {
                    fileCount += 1
                    hasher.update(data: Data(("F:" + rel + "\0").utf8))
                    if let data = files.contents(atPath: full) {
                        hasher.update(data: data)
                    }
                    hasher.update(data: Data([0]))
                }
            }
        }

        visit(root, prefix: "")
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, fileCount, latest)
    }

    static func isExternalSource(_ path: String, in snapshot: Snapshot) -> Bool {
        guard !snapshot.isPartial,
              Paths.canonical(path) == path,
              DeletePlanner.userRootFolder(at: path, snapshot) == nil
        else { return false }
        let related = snapshot.entries.filter { $0.resolvedPath == path || $0.entryPath == path }
        guard !related.isEmpty,
              related.allSatisfy({ $0.root.kind == .user && $0.protection == .none && $0.isSymlink })
        else { return false }
        let roots = Set(snapshot.entries.map(\.root.path) + snapshot.harnessRoots.values.flatMap { $0.map(\.root.path) })
        return !roots.contains { root in
            let canonical = Paths.canonical(root) ?? root
            return Paths.isInside(canonical, path) || Paths.isInside(path, canonical)
        }
    }

    static func canMoveExternal(_ path: String, layout: Layout) -> Bool {
        let files = FileManager.default
        let name = (path as NSString).lastPathComponent
        let agents = Paths.canonical(layout.agentsSkills) ?? layout.agentsSkills
        let destination = layout.agentsSkills + "/" + name
        var isDirectory: ObjCBool = false
        guard Paths.canonical(path) == path,
              path != layout.home, Paths.isInside(path, layout.home),
              !Paths.isInside(path, agents), !Paths.isInside(agents, path),
              !layout.protectedPrefixes.contains(where: { Paths.isInside(path, Paths.canonical($0) ?? $0) }),
              files.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
              files.fileExists(atPath: path + "/SKILL.md")
        else { return false }
        guard (try? files.attributesOfItem(atPath: destination)) != nil else { return true }
        return (try? files.destinationOfSymbolicLink(atPath: destination)) != nil && Paths.canonical(destination) == path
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

extension OrganizePlanner {
    public static func bulkDuplicates(
        in snapshot: Snapshot,
        layout: Layout,
        resolutions: [String: String?] = [:]
    ) -> OrganizePlan {
        guard !snapshot.isPartial else {
            return OrganizePlan(items: [], conflicts: [], selectedResolutions: [:], externalCount: 0, alreadyOrganizedCount: 0)
        }
        let agents = Paths.canonical(layout.agentsSkills) ?? layout.agentsSkills
        var grouped: [String: [SkillEntry]] = [:]
        for entry in snapshot.entries {
            guard entry.root.kind == .user, entry.protection == .none, let resolved = entry.resolvedPath,
                  (resolved as NSString).lastPathComponent == entry.folderName
            else { continue }
            grouped[entry.folderName, default: []].append(entry)
        }
        let names = grouped.keys.sorted {
            let cmp = $0.localizedCaseInsensitiveCompare($1)
            return cmp == .orderedSame ? $0 < $1 : cmp == .orderedAscending
        }

        var items: [OrganizeItem] = []
        var conflicts: [OrganizeConflict] = []
        var selected: [String: String] = [:]
        var external = 0
        var alreadyOrganized = 0
        var claimed: [String] = []

        for name in names {
            let candidates = (grouped[name] ?? []).sorted { $0.entryPath < $1.entryPath }
            guard candidates.count > 1, let first = candidates.first else { continue }
            let targets = Set(candidates.compactMap(\.resolvedPath))
            guard !targets.allSatisfy({ Paths.isInside($0, agents) }) else { continue }
            let owned = targets.filter { DeletePlanner.userRootFolder(at: $0, snapshot)?.isDeletable == true }
            let externals = targets.filter { isExternalSource($0, in: snapshot) }

            func skip(_ reason: String) {
                items.append(OrganizeItem(entry: first, action: .skip(reason: reason)))
            }

            let destination = layout.agentsSkills + "/" + name
            if !owned.isEmpty, (try? FileManager.default.destinationOfSymbolicLink(atPath: destination)) != nil {
                skip("\(layout.display(destination)) is already a link. Review its target before moving this skill.")
                continue
            }
            if !owned.isEmpty && !externals.isEmpty {
                skip("\(name) mixes skill folders with links to a folder outside the skill roots.")
                continue
            }
            if externals.count > 1 {
                skip("\(name) links to several folders outside the skill roots.")
                continue
            }
            if owned.count + externals.count != targets.count {
                skip("\(name) has a location that cannot be moved safely.")
                continue
            }
            if let source = externals.first, !canMoveExternal(source, layout: layout) {
                skip("\(layout.display(source)) cannot be moved to \(layout.display(layout.agentsSkills + "/" + name)).")
                continue
            }

            let plan = OrganizePlanner.plan(
                in: snapshot,
                layout: layout,
                entries: candidates,
                keepRedundantLinks: true,
                resolutions: resolutions[name].map { [name: $0] } ?? [:],
                allowExternalMove: true,
                requireVersionChoice: true
            )
            let touched = touchedPaths(plan).map { $0.lowercased() }
            let overlaps = touched.contains { path in
                claimed.contains { Paths.isInside(path, $0) || Paths.isInside($0, path) }
            }
            if overlaps {
                skip("\(name) overlaps another skill being moved.")
                continue
            }
            claimed.append(contentsOf: touched)
            items.append(contentsOf: plan.items)
            conflicts.append(contentsOf: plan.conflicts)
            selected.merge(plan.selectedResolutions) { current, _ in current }
            external += plan.externalCount
            alreadyOrganized += plan.alreadyOrganizedCount
        }

        return OrganizePlan(
            items: items,
            conflicts: conflicts,
            selectedResolutions: selected,
            externalCount: external,
            alreadyOrganizedCount: alreadyOrganized
        )
    }

    static func touchedPaths(_ plan: OrganizePlan) -> [String] {
        var paths = plan.conflicts.flatMap { [$0.destination] + $0.candidates.map(\.path) }
        for item in plan.items {
            switch item.action {
            case .move(let source, let destination, _, let duplicates, let links):
                paths += [source.path, destination] + duplicates.map(\.expectation.path) + links.map(\.path)
            case .deduplicate(let keeper, let duplicates, let links):
                paths += [keeper.path] + duplicates.map(\.expectation.path) + links.map(\.path)
            case .skip:
                paths.append(item.entry.entryPath)
            }
        }
        return paths
    }
}
