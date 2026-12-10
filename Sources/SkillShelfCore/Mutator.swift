import Darwin
import Foundation

public struct OrganizeOutcome: Sendable, Equatable {
    public let moved: Int
    public let trashedDuplicates: Int
    public let linked: Int
    public let retargeted: Int

    public init(moved: Int, trashedDuplicates: Int = 0, linked: Int, retargeted: Int) {
        self.moved = moved
        self.trashedDuplicates = trashedDuplicates
        self.linked = linked
        self.retargeted = retargeted
    }
}

public enum MutationError: Error, LocalizedError {
    case changed(String)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .changed(let path): "\(path) changed since the last scan. Refresh and try again."
        case .commandFailed(let output): output
        }
    }
}

public actor Mutator {
    private let layout: Layout
    private let runner: any CommandRunning

    public init(layout: Layout, runner: any CommandRunning) {
        self.layout = layout
        self.runner = runner
    }

    public func perform(_ option: DeleteOption) async throws {
        switch option.action {
        case .trash(let items, let lockKey):
            for item in items { try Self.verify(item) }
            let ordered = items.filter { $0.linkDestination != nil } + items.filter { $0.linkDestination == nil }
            for item in ordered {
                try Self.verify(item)
                try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
            }
            if let lockKey { try removeLockEntry(lockKey) }
        case .uninstall(let uninstall):
            let result = try await runner.run(uninstall.tool, uninstall.arguments)
            guard result.status == 0 else {
                let message = [result.error, result.output].first { !$0.isEmpty } ?? "Exit status \(result.status)"
                throw MutationError.commandFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    public func perform(_ option: BatchDeleteOption) async throws {
        var uniqueItems: [PathExpectation] = []
        var seenPaths = Set<String>()
        for item in option.items where seenPaths.insert(item.path).inserted {
            uniqueItems.append(item)
        }
        for item in uniqueItems { try Self.verify(item) }
        let ordered = uniqueItems.filter { $0.linkDestination != nil } + uniqueItems.filter { $0.linkDestination == nil }
        for item in ordered {
            try Self.verify(item)
            try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
        }
        if !option.lockKeys.isEmpty {
            try removeLockEntries(option.lockKeys)
        }
        for uninstall in option.uninstalls {
            let result = try await runner.run(uninstall.tool, uninstall.arguments)
            guard result.status == 0 else {
                let message = [result.error, result.output].first { !$0.isEmpty } ?? "Exit status \(result.status)"
                throw MutationError.commandFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    public func perform(_ steps: [PushStep]) throws -> Int {
        try Self.preflightAndLink(steps)
    }

    public func perform(_ plan: OrganizePlan) throws -> OrganizeOutcome {
        try Self.preflightAndOrganize(plan, layout: layout)
    }

    static func preflightAndOrganize(_ plan: OrganizePlan, layout: Layout) throws -> OrganizeOutcome {
        let files = FileManager.default
        let operations = plan.items.compactMap { item -> OrganizeItem.Action? in
            switch item.action {
            case .move, .deduplicate: item.action
            case .skip: nil
            }
        }
        var seenDestinations = Set<String>()
        for operation in operations {
            switch operation {
            case .move(let source, let destination, _, let duplicates, let retargetLinks):
                guard seenDestinations.insert(destination).inserted else {
                    throw MutationError.changed(destination)
                }
                try Self.verify(source)
                guard files.fileExists(atPath: source.path + "/SKILL.md") else {
                    throw MutationError.changed(source.path)
                }
                let replacingDestination = duplicates.contains { $0.expectation.path == destination }
                if !replacingDestination && (try? files.attributesOfItem(atPath: destination)) != nil {
                    throw MutationError.changed(destination)
                }
                for duplicate in duplicates {
                    try Self.verify(duplicate.expectation)
                }
                for link in retargetLinks {
                    try Self.verify(link)
                }
            case .deduplicate(let keeper, let duplicates, let retargetLinks):
                try Self.verify(keeper)
                guard files.fileExists(atPath: keeper.path + "/SKILL.md") else {
                    throw MutationError.changed(keeper.path)
                }
                for duplicate in duplicates {
                    try Self.verify(duplicate.expectation)
                }
                for link in retargetLinks {
                    try Self.verify(link)
                }
            case .skip:
                break
            }
        }
        guard !operations.isEmpty else {
            return OrganizeOutcome(moved: 0, trashedDuplicates: 0, linked: 0, retargeted: 0)
        }
        try files.createDirectory(atPath: layout.agentsSkills, withIntermediateDirectories: true)
        var movedCount = 0
        var trashedCount = 0
        var linkedCount = 0
        var retargetedCount = 0

        for operation in operations {
            switch operation {
            case .move(let source, let destination, let replaceSourceWithLink, let duplicates, let retargetLinks):
                let destDuplicates = duplicates.filter { $0.expectation.path == destination }
                let otherDuplicates = duplicates.filter { $0.expectation.path != destination }
                for duplicate in destDuplicates {
                    try files.trashItem(at: URL(fileURLWithPath: duplicate.expectation.path), resultingItemURL: nil)
                    trashedCount += 1
                }
                try files.moveItem(atPath: source.path, toPath: destination)
                movedCount += 1
                guard let canonicalDest = Paths.canonical(destination) else {
                    throw MutationError.changed(destination)
                }
                if replaceSourceWithLink {
                    try createRelativeSymlink(at: source.path, to: canonicalDest)
                    linkedCount += 1
                }
                for duplicate in otherDuplicates {
                    try files.trashItem(at: URL(fileURLWithPath: duplicate.expectation.path), resultingItemURL: nil)
                    trashedCount += 1
                    if duplicate.replaceWithLink {
                        try createRelativeSymlink(at: duplicate.expectation.path, to: canonicalDest)
                        linkedCount += 1
                    }
                }
                for link in retargetLinks {
                    let parent = (link.path as NSString).deletingLastPathComponent
                    let relative = Paths.relative(from: PushPlanner.physical(parent), to: canonicalDest)
                    try replaceSymlinkAtomically(at: link.path, destination: relative)
                    guard Paths.canonical(link.path) == canonicalDest else {
                        throw MutationError.changed(link.path)
                    }
                    retargetedCount += 1
                }
            case .deduplicate(let keeper, let duplicates, let retargetLinks):
                guard let canonicalDest = Paths.canonical(keeper.path) else {
                    throw MutationError.changed(keeper.path)
                }
                for duplicate in duplicates {
                    try files.trashItem(at: URL(fileURLWithPath: duplicate.expectation.path), resultingItemURL: nil)
                    trashedCount += 1
                    if duplicate.replaceWithLink {
                        try createRelativeSymlink(at: duplicate.expectation.path, to: canonicalDest)
                        linkedCount += 1
                    }
                }
                for link in retargetLinks {
                    let parent = (link.path as NSString).deletingLastPathComponent
                    let relative = Paths.relative(from: PushPlanner.physical(parent), to: canonicalDest)
                    try replaceSymlinkAtomically(at: link.path, destination: relative)
                    guard Paths.canonical(link.path) == canonicalDest else {
                        throw MutationError.changed(link.path)
                    }
                    retargetedCount += 1
                }
            case .skip:
                break
            }
        }
        return OrganizeOutcome(moved: movedCount, trashedDuplicates: trashedCount, linked: linkedCount, retargeted: retargetedCount)
    }

    private static func createRelativeSymlink(at path: String, to canonicalDest: String) throws {
        let files = FileManager.default
        let parent = (path as NSString).deletingLastPathComponent
        let relative = Paths.relative(from: PushPlanner.physical(parent), to: canonicalDest)
        try files.createSymbolicLink(atPath: path, withDestinationPath: relative)
        guard Paths.canonical(path) == canonicalDest else {
            try? files.removeItem(atPath: path)
            throw MutationError.changed(path)
        }
    }

    private static func replaceSymlinkAtomically(at path: String, destination: String) throws {
        let parent = (path as NSString).deletingLastPathComponent
        let tempPath = parent + "/.skillshelf-link-" + UUID().uuidString
        try FileManager.default.createSymbolicLink(atPath: tempPath, withDestinationPath: destination)
        if rename(tempPath, path) != 0 {
            let code = errno
            try? FileManager.default.removeItem(atPath: tempPath)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    static func preflightAndLink(_ steps: [PushStep]) throws -> Int {
        let links = steps.compactMap { step -> (path: String, destination: String, target: String)? in
            guard case .link(let path, let destination) = step.outcome else { return nil }
            return (path, destination, step.target)
        }
        for link in links { try Self.preflight(link.path, target: link.target) }
        let files = FileManager.default
        for link in links {
            try Self.preflight(link.path, target: link.target)
            try files.createDirectory(atPath: (link.path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try files.createSymbolicLink(atPath: link.path, withDestinationPath: link.destination)
            guard Paths.canonical(link.path) == link.target else {
                try? files.removeItem(atPath: link.path)
                throw MutationError.changed(link.path)
            }
        }
        return links.count
    }

    static func preflight(_ path: String, target: String) throws {
        let files = FileManager.default
        if (try? files.attributesOfItem(atPath: path)) != nil { throw MutationError.changed(path) }
        guard Paths.canonical(target) == target, files.fileExists(atPath: target + "/SKILL.md") else {
            throw MutationError.changed(target)
        }
    }

    static func verify(_ item: PathExpectation) throws {
        let files = FileManager.default
        guard let attributes = try? files.attributesOfItem(atPath: item.path),
              let type = attributes[.type] as? FileAttributeType
        else { throw MutationError.changed(item.path) }
        if let expected = item.linkDestination {
            guard type == .typeSymbolicLink, (try? files.destinationOfSymbolicLink(atPath: item.path)) == expected else {
                throw MutationError.changed(item.path)
            }
            return
        }
        let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        guard type == .typeDirectory, Paths.canonical(item.path) == item.path, number == item.fileNumber else {
            throw MutationError.changed(item.path)
        }
    }

    private func removeLockEntry(_ key: String) throws {
        try removeLockEntries([key])
    }

    private func removeLockEntries(_ keys: [String]) throws {
        let url = URL(fileURLWithPath: layout.agentsLock)
        guard let original = try? Data(contentsOf: url),
              var object = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              var skills = object["skills"] as? [String: Any]
        else { return }
        var removed = false
        for key in keys {
            if skills.removeValue(forKey: key) != nil { removed = true }
        }
        guard removed else { return }
        object["skills"] = skills
        let updated = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard (try? Data(contentsOf: url)) == original else { throw MutationError.changed(layout.agentsLock) }
        try updated.write(to: url, options: .atomic)
    }
}
