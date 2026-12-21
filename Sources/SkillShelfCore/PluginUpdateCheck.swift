import Foundation

public enum PluginUpdateCheck {
    static let xcodePluginID = "xcode@claude-plugins-official"
    static let xcodeCommand = "xcrun agent plugin path --plugin-format claude"
    typealias ExportLocator = @Sendable () async -> String?

    struct Install {
        let installPath: String
        let version: String?
        let sourceCommand: String?
    }

    @concurrent
    public static func enrich(_ rows: [SkillUpdate], snapshot: Snapshot, layout: Layout) async -> [SkillUpdate] {
        await enrich(rows, snapshot: snapshot, layout: layout, xcodeExport: locateXcodeExport)
    }

    static func enrich(
        _ rows: [SkillUpdate],
        snapshot: Snapshot,
        layout: Layout,
        xcodeExport: ExportLocator
    ) async -> [SkillUpdate] {
        let targets = rows.map { row -> (SkillEntry, String)? in
            guard row.status == .managed, let entry = pluginEntry(id: row.id, in: snapshot),
                  case let .plugin(ref) = entry.protection, ref.owner == .claude
            else { return nil }
            return (entry, ref.id)
        }
        guard targets.contains(where: { $0 != nil }) else { return rows }

        let installs = readInstalls(layout.claudeInstalledPlugins)
        let marketplaces = readMarketplaces(layout)
        var catalogs: [String: [String: [String: Any]]] = [:]
        func catalog(_ name: String) -> [String: [String: Any]] {
            if let cached = catalogs[name] { return cached }
            let loaded = readCatalog(marketplaces[name] ?? layout.path(".claude/plugins/marketplaces/\(name)"))
            catalogs[name] = loaded
            return loaded
        }

        var exportResolved = false
        var exportPath: String?

        var result: [SkillUpdate] = []
        for (row, target) in zip(rows, targets) {
            guard let target, let install = installs[target.1], let resolved = target.0.resolvedPath
            else { result.append(row); continue }
            let pluginID = target.1
            let parts = pluginID.split(separator: "@", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { result.append(row); continue }
            let plugin = catalog(parts[1])[parts[0]]

            if pluginID == xcodePluginID, isXcodeSource(catalog: plugin, install: install) {
                if !exportResolved {
                    exportPath = await xcodeExport()
                    exportResolved = true
                }
                result.append(compareXcode(row, resolved: resolved, install: install, export: exportPath))
                continue
            }

            if let latest = plugin?["version"] as? String, let installed = install.version,
               let order = compareNumeric(installed, latest) {
                let status: SkillUpdateStatus = order < 0 ? .updateAvailable : order == 0 ? .current : .different
                let detail = switch order {
                case -1: "Plugin \(latest) available in the local marketplace catalog."
                case 0: "Plugin matches the local marketplace catalog."
                default: "Installed version is ahead of the local marketplace catalog."
                }
                result.append(rebuild(row, status, detail, installed: installed, latest: latest))
                continue
            }
            result.append(row)
        }
        return result
    }

    static func pluginEntry(id: String, in snapshot: Snapshot) -> SkillEntry? {
        snapshot.entries.first { ($0.resolvedPath ?? $0.entryPath) == id && isClaudePlugin($0) }
    }

    private static func isClaudePlugin(_ entry: SkillEntry) -> Bool {
        if case let .plugin(ref) = entry.protection { return ref.owner == .claude }
        return false
    }

    static func isXcodeSource(catalog: [String: Any]?, install: Install) -> Bool {
        if let source = catalog?["source"] as? [String: Any],
           source["source"] as? String == "command",
           source["command"] as? String == xcodeCommand {
            return true
        }
        let firstLine = install.sourceCommand?.split(separator: "\n").first.map(String.init)
        return firstLine == xcodeCommand
    }

    static func compareXcode(_ row: SkillUpdate, resolved: String, install: Install, export: String?) -> SkillUpdate {
        guard let export, let exportRoot = Paths.canonical(export) else {
            return rebuild(row, .unavailable, "Current Xcode plugin export not available", installed: install.version, latest: nil)
        }
        let build = ((exportRoot as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let installRoot = Paths.canonical(install.installPath) ?? install.installPath
        guard Paths.isInside(resolved, installRoot) else {
            if Paths.isInside(resolved, exportRoot) {
                return rebuild(row, .current, "Linked to current Xcode export", installed: install.version, latest: build)
            }
            return row
        }
        let relative = String(resolved.dropFirst(installRoot.count))
        let candidate = exportRoot + relative
        guard FileManager.default.fileExists(atPath: candidate) else {
            return rebuild(row, .different, "Missing from the current Xcode export.", installed: install.version, latest: build)
        }
        guard let installed = ContentFingerprint.fingerprint(of: resolved),
              let current = ContentFingerprint.fingerprint(of: candidate)
        else {
            return rebuild(row, .unavailable, "Could not read plugin contents", installed: install.version, latest: build)
        }
        if installed == current {
            return rebuild(row, .current, "Matches current Xcode export", installed: install.version, latest: build)
        }
        return rebuild(row, .different, "Installed files differ from the current Xcode export.", installed: install.version, latest: build)
    }

    static func compareNumeric(_ lhs: String, _ rhs: String) -> Int? {
        guard let left = numericParts(lhs), let right = numericParts(rhs) else { return nil }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b ? -1 : 1 }
        }
        return 0
    }

    private static func numericParts(_ version: String) -> [Int]? {
        let trimmed = version.hasPrefix("v") ? String(version.dropFirst()) : version
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber), let value = Int(part) else { return nil }
            numbers.append(value)
        }
        return numbers
    }

    private static func rebuild(
        _ row: SkillUpdate,
        _ status: SkillUpdateStatus,
        _ detail: String,
        installed: String?,
        latest: String?
    ) -> SkillUpdate {
        SkillUpdate(
            id: row.id,
            name: row.name,
            source: row.source,
            status: status,
            detail: detail,
            url: row.url,
            installedRevision: installed,
            latestRevision: latest
        )
    }

    static func readInstalls(_ path: String) -> [String: Install] {
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = object["plugins"] as? [String: Any]
        else { return [:] }
        var result: [String: Install] = [:]
        for (id, value) in plugins {
            guard let installs = value as? [[String: Any]],
                  let install = installs.first(where: { $0["scope"] as? String == "user" }),
                  let installPath = install["installPath"] as? String
            else { continue }
            result[id] = Install(
                installPath: installPath,
                version: install["version"] as? String,
                sourceCommand: install["sourceCommand"] as? String
            )
        }
        return result
    }

    static func readMarketplaces(_ layout: Layout) -> [String: String] {
        guard let data = FileManager.default.contents(atPath: layout.path(".claude/plugins/known_marketplaces.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var result: [String: String] = [:]
        for (name, value) in object {
            if let location = (value as? [String: Any])?["installLocation"] as? String { result[name] = location }
        }
        return result
    }

    static func readCatalog(_ location: String) -> [String: [String: Any]] {
        guard let data = FileManager.default.contents(atPath: location + "/.claude-plugin/marketplace.json"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = object["plugins"] as? [[String: Any]]
        else { return [:] }
        var result: [String: [String: Any]] = [:]
        for plugin in plugins {
            if let name = plugin["name"] as? String, result[name] == nil { result[name] = plugin }
        }
        return result
    }

    @concurrent
    static func locateXcodeExport() async -> String? {
        let xcrun = "/usr/bin/xcrun"
        guard FileManager.default.isExecutableFile(atPath: xcrun) else { return nil }
        guard let result = try? await LoginShellRunner.launch(
            xcrun, ["agent", "plugin", "path", "--plugin-format", "claude"],
            ProcessInfo.processInfo.environment, NSHomeDirectory(), .seconds(15)
        ), !result.timedOut, result.status == 0 else { return nil }
        let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), !path.contains("\n") else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return path
    }
}
