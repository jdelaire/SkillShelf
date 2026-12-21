import Foundation

struct ProviderResolver: Sendable {
    static let appStoreConnect = "App Store Connect CLI"
    static let cloudflare = "Cloudflare"
    static let friendlySources: [String: String] = [
        "rorkai/app-store-connect-cli-skills": appStoreConnect,
    ]
    static let friendlyOwners: [String: String] = [
        "cloudflare": cloudflare,
    ]
    static let cloudflareSkills: Set<String> = [
        "wrangler", "durable-objects", "workers-best-practices", "web-perf", "nextjs-on-cloudflare", "cloudflare",
    ]

    static let ambiguousCloudflareSkills: Set<String> = [
        "agents-sdk", "basin", "k2", "sandbox-migrate-to-next", "sandbox-next", "sandbox-stable", "turnstile-spin",
    ]

    let agentsSkills: String
    let lockSources: [String: String]

    init(agentsSkills: String, lock: Data?) {
        self.agentsSkills = Paths.canonical(agentsSkills) ?? agentsSkills
        self.lockSources = Self.sources(lock: lock)
    }

    static func sources(lock: Data?) -> [String: String] {
        guard
            let lock,
            let object = try? JSONSerialization.jsonObject(with: lock) as? [String: Any],
            let skills = object["skills"] as? [String: Any]
        else { return [:] }
        var result: [String: String] = [:]
        for (name, value) in skills {
            guard let source = (value as? [String: Any])?["source"] as? String else { continue }
            let trimmed = source.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { result[name] = trimmed }
        }
        return result
    }

    func provider(root: Root, folderName: String, resolvedPath: String?, description: String) -> String? {
        if let plugin = root.plugin { return Self.pluginName(plugin.id) }
        if let resolvedPath, Paths.isInside(resolvedPath, agentsSkills), resolvedPath != agentsSkills {
            let name = String(resolvedPath.dropFirst(agentsSkills.count + 1).split(separator: "/").first ?? "")
            if let source = lockSources[name] { return Self.friendly(source: source) }
        }
        let name = resolvedPath.map { ($0 as NSString).lastPathComponent } ?? folderName
        return Self.fallback(name: name, description: description)
    }

    static func pluginName(_ id: String) -> String {
        let name = id.split(separator: "@", maxSplits: 1).first.map(String.init) ?? id
        return name.isEmpty ? id : name
    }

    static func friendly(source: String) -> String {
        if let name = friendlySources[source.lowercased()] { return name }
        let owner = source.split(separator: "/").first.map { $0.lowercased() } ?? ""
        return friendlyOwners[owner] ?? source
    }

    static func fallback(name: String, description: String) -> String? {
        let lowered = name.lowercased()
        if lowered.hasPrefix("asc-") { return appStoreConnect }
        if cloudflareSkills.contains(lowered) || lowered.hasPrefix("cloudflare-") { return cloudflare }
        if ambiguousCloudflareSkills.contains(lowered), description.localizedCaseInsensitiveContains("cloudflare") {
            return cloudflare
        }
        return nil
    }
}
