import Foundation

public struct DuplicateGroup: Identifiable, Sendable, Hashable {
    public let id: String
    public let scope: HarnessID?
    public let entries: [SkillEntry]
    public let sameTarget: Bool
    public let matchingContent: Bool
    public var isConflict: Bool { !sameTarget && !matchingContent }
    public let reviewKey: String
    public let removableLinks: [SkillEntry]
    let organizeCandidates: [SkillEntry]
    let ownedTargets: Set<String>
    let externalTargets: Set<String>
    let spreadTargets: Set<String>

    public func organizeEntries(layout: Layout) -> [SkillEntry] {
        let agents = Paths.canonical(layout.agentsSkills) ?? layout.agentsSkills
        let targets = Set(organizeCandidates.compactMap(\.resolvedPath))
        guard !targets.isEmpty, !targets.allSatisfy({ Paths.isInside($0, agents) }),
              targets.count > 1 || targets.isSubset(of: spreadTargets)
        else { return [] }
        if targets.isSubset(of: ownedTargets) { return organizeCandidates }
        guard targets.count == 1, let source = targets.first, externalTargets.contains(source),
              OrganizePlanner.canMoveExternal(source, layout: layout)
        else { return [] }
        return organizeCandidates
    }
}

extension Snapshot {
    public func duplicateGroups(for harness: HarnessID?) -> [DuplicateGroup] {
        let candidates = harness.map { self.rows(for: $0) } ?? shareableRows()
        var grouped: [String: [SkillEntry]] = [:]
        for row in candidates where row.duplicate {
            let name = harness == nil
                ? row.entry.resolvedPath.map { ($0 as NSString).lastPathComponent } ?? row.entry.folderName
                : row.entry.folderName
            grouped[name, default: []].append(row.entry)
        }
        guard !grouped.isEmpty else { return [] }
        return grouped
            .filter { $0.value.count > 1 }
            .map { makeDuplicateGroup(name: $0.key, entries: $0.value.sorted { $0.entryPath < $1.entryPath }, scope: harness) }
            .sorted {
                let cmp = $0.id.localizedCaseInsensitiveCompare($1.id)
                return cmp == .orderedSame ? $0.id < $1.id : cmp == .orderedAscending
            }
    }

    private func makeDuplicateGroup(name: String, entries: [SkillEntry], scope: HarnessID?) -> DuplicateGroup {
        let targets = Set(entries.compactMap(\.resolvedPath))
        let members = entries
            .map { "\($0.entryPath)\u{1F}\($0.linkDestination ?? "")\u{1F}\($0.resolvedPath ?? "")" }
            .joined(separator: "\u{1E}")
        let sameTarget = targets.count == 1 && entries.allSatisfy { !$0.isBroken }
        let fingerprints = Set(entries.map { $0.resolvedPath.flatMap { contentFingerprints[$0] } })
        let matchingContent = !sameTarget && fingerprints.count == 1 && !fingerprints.contains(nil)
        var reviewKey = "\(scope?.rawValue ?? "shared")\u{1D}\(name)\u{1D}\(members)"
        if !sameTarget && !matchingContent {
            reviewKey += "\u{1D}" + entries
                .map { $0.resolvedPath.flatMap { contentFingerprints[$0] } ?? "" }
                .joined(separator: "\u{1E}")
        }
        let candidates = isPartial ? [] : entries.filter { entry in
            guard entry.root.kind == .user, entry.protection == .none, let resolved = entry.resolvedPath else { return false }
            return (resolved as NSString).lastPathComponent == name
        }
        let candidateTargets = Set(candidates.compactMap(\.resolvedPath))
        return DuplicateGroup(
            id: name,
            scope: scope,
            entries: entries,
            sameTarget: sameTarget,
            matchingContent: matchingContent,
            reviewKey: reviewKey,
            removableLinks: entries.filter(canRemoveDuplicateLink),
            organizeCandidates: candidates,
            ownedTargets: Set(candidateTargets.filter { target in
                DeletePlanner.userRootFolder(at: target, self).map(\.isDeletable) == true
            }),
            externalTargets: Set(candidateTargets.filter { OrganizePlanner.isExternalSource($0, in: self) }),
            spreadTargets: Set(candidateTargets.filter { target in
                self.entries.filter { $0.root.kind == .user && $0.resolvedPath == target }.count > 1
            })
        )
    }

    private func canRemoveDuplicateLink(_ link: SkillEntry) -> Bool {
        guard !isPartial,
              link.isSymlink,
              link.root.kind == .user,
              link.protection == .none,
              link.isDeletable,
              let target = link.resolvedPath
        else { return false }

        let owners = HarnessID.allCases.filter { harness in
            harnessRoots[harness]?.contains { $0.root.path == link.root.path } == true
        }
        if owners.contains(where: { pendingVisibility.contains($0) }) { return false }

        guard !requiredLinks.contains(link.entryPath) else { return false }

        let alternatives = entries.filter { $0.entryPath != link.entryPath && $0.folderName == link.folderName && $0.resolvedPath == target }
        for harness in owners where isVisible(link, to: harness) {
            guard let roots = harnessRoots[harness],
                  let linkRoot = roots.first(where: { $0.root.path == link.root.path })
            else { continue }
            let kept = alternatives.contains { alternative in
                guard isVisible(alternative, to: harness) else { return false }
                return roots.contains {
                    $0.root.path == alternative.root.path && (linkRoot.thirdParty || !$0.thirdParty)
                }
            }
            if !kept { return false }
        }
        return true
    }

    private static func normalizedPath(_ path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        return (Paths.canonical(parent) ?? parent) + "/" + name
    }

    static func requiredLinks(in entries: [SkillEntry]) -> Set<String> {
        var dependencies = Set<String>()
        for entry in entries {
            guard var destination = entry.linkDestination else { continue }
            var current = entry.entryPath
            for _ in 0..<64 {
                let parent = (current as NSString).deletingLastPathComponent
                current = Self.normalizedPath(destination.hasPrefix("/") ? destination : parent + "/" + destination)
                guard dependencies.insert(current).inserted,
                      let next = try? FileManager.default.destinationOfSymbolicLink(atPath: current) else { break }
                destination = next
            }
        }
        return Set(entries.compactMap { entry in
            guard entry.isSymlink, dependencies.contains(normalizedPath(entry.entryPath)) else { return nil }
            return entry.entryPath
        })
    }
}
