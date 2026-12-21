import CryptoKit
import Foundation

public enum SkillUpdateStatus: String, Codable, Sendable {
    case current, updateAvailable, modified, conflict, different, unknown, unavailable, managed
}

public struct SkillUpdate: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let name: String
    public let source: String?
    public let status: SkillUpdateStatus
    public let detail: String
    public let url: URL?
    public let installedRevision: String?
    public let latestRevision: String?

    public init(
        id: String,
        name: String,
        source: String?,
        status: SkillUpdateStatus,
        detail: String,
        url: URL?,
        installedRevision: String?,
        latestRevision: String?
    ) {
        self.id = id
        self.name = name
        self.source = source
        self.status = status
        self.detail = detail
        self.url = url
        self.installedRevision = installedRevision
        self.latestRevision = latestRevision
    }
}

public enum SkillUpdateChecker {
    struct RepoTree: Sendable {
        let rootSHA: String
        let trees: [String: String]
        let truncated: Bool
    }

    enum FetchError: Error, Sendable {
        case notFound, rateLimited, invalidResponse, http(Int), network(String)

        var detail: String {
            switch self {
            case .notFound: "GitHub repository is private or missing."
            case .rateLimited: "GitHub rate limit reached"
            case .invalidResponse: "Unexpected GitHub response"
            case let .http(code): "GitHub returned HTTP \(code)"
            case let .network(message): "Network error: \(message)"
            }
        }
    }

    typealias Fetcher = @Sendable (String) async -> Result<RepoTree, FetchError>

    struct Origin: Sendable, Hashable {
        let repo: String
        let directory: String
        let baseline: String?
    }

    static let cloudflareRepo = "cloudflare/skills"
    static let ascRepo = "rorkai/app-store-connect-cli-skills"
    @concurrent
    public static func check(snapshot: Snapshot, layout: Layout) async -> [SkillUpdate] {
        await check(snapshot: snapshot, layout: layout, fetch: fetchTree)
    }

    static func check(snapshot: Snapshot, layout: Layout, fetch: @escaping Fetcher) async -> [SkillUpdate] {
        let lock = readLock(layout.agentsLock)
        let agentsRoot = Paths.canonical(layout.agentsSkills) ?? layout.agentsSkills
        let groups = representatives(snapshot.entries)

        var plans: [(SkillEntry, Origin?)] = []
        for entry in groups {
            plans.append((entry, origin(for: entry, lock: lock, agentsRoot: agentsRoot)))
        }

        let repos = Set(plans.compactMap { entry, origin in
            isManaged(entry) || entry.resolvedPath == nil ? nil : origin?.repo
        })
        let trees = await withTaskGroup(of: (String, Result<RepoTree, FetchError>).self) { group in
            for repo in repos { group.addTask { (repo, await fetch(repo)) } }
            var results: [String: Result<RepoTree, FetchError>] = [:]
            for await (repo, result) in group { results[repo] = result }
            return results
        }

        return plans.map { entry, origin in
            evaluate(entry: entry, origin: origin, trees: trees)
        }
    }

    static func representatives(_ entries: [SkillEntry]) -> [SkillEntry] {
        var order: [String] = []
        var grouped: [String: [SkillEntry]] = [:]
        for entry in entries {
            let key = entry.resolvedPath ?? entry.entryPath
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(entry)
        }
        return order.compactMap { key in
            guard let group = grouped[key] else { return nil }
            return group.first { !$0.isSymlink } ?? group.first
        }
    }

    static func isManaged(_ entry: SkillEntry) -> Bool {
        entry.protection != .none || entry.root.kind != .user
    }

    static func evaluate(entry: SkillEntry, origin: Origin?, trees: [String: Result<RepoTree, FetchError>]) -> SkillUpdate {
        let id = entry.resolvedPath ?? entry.entryPath
        func update(_ status: SkillUpdateStatus, _ detail: String, installed: String? = nil, latest: String? = nil) -> SkillUpdate {
            SkillUpdate(
                id: id, name: entry.name, source: origin?.repo, status: status, detail: detail,
                url: origin.flatMap { webURL(repo: $0.repo, directory: $0.directory) },
                installedRevision: installed, latestRevision: latest
            )
        }

        if isManaged(entry) { return update(.managed, "Managed by its harness or plugin") }
        guard let origin else { return update(.unknown, "No known upstream source") }
        guard let resolved = entry.resolvedPath else { return update(.unavailable, "Skill folder is missing") }
        guard let result = trees[origin.repo] else { return update(.unavailable, "Upstream was not checked") }
        let tree: RepoTree
        switch result {
        case let .failure(error): return update(.unavailable, error.detail)
        case let .success(value): tree = value
        }
        let upstream = origin.directory.isEmpty ? tree.rootSHA : tree.trees[origin.directory]
        guard let latest = upstream else {
            return update(.unavailable, tree.truncated ? "Upstream listing is truncated" : "Skill no longer exists upstream")
        }
        guard let local = GitTree.hash(directory: resolved) else {
            return update(.unavailable, "Could not read installed files", latest: latest)
        }

        if local == latest { return update(.current, origin.baseline == nil ? "Matches the inferred source on GitHub." : "Matches the recorded source on GitHub.", installed: local, latest: latest) }
        guard let baseline = origin.baseline else {
            return update(.different, "Files differ from the inferred source. Without an installation record, this could be a local edit or an upstream change.", installed: local, latest: latest)
        }
        let status: SkillUpdateStatus
        let detail: String
        switch (local == baseline, latest == baseline) {
        case (true, false): (status, detail) = (.updateAvailable, "Newer version upstream")
        case (false, true): (status, detail) = (.modified, "Edited locally since install")
        default: (status, detail) = (.conflict, "Edited locally and changed upstream")
        }
        return update(status, detail, installed: local, latest: latest)
    }

    struct LockEntry: Sendable {
        let repo: String
        let directory: String
        let baseline: String
    }

    static func readLock(_ path: String) -> [String: LockEntry] {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let skills = json["skills"] as? [String: Any]
        else { return [:] }
        var result: [String: LockEntry] = [:]
        for (name, value) in skills {
            guard let item = value as? [String: Any],
                  item["sourceType"] as? String == "github",
                  let source = item["source"] as? String, isRepo(source),
                  let skillPath = item["skillPath"] as? String,
                  let directory = skillDirectory(skillPath),
                  let hash = item["skillFolderHash"] as? String, isSHA(hash)
            else { continue }
            result[name] = LockEntry(repo: source, directory: directory, baseline: hash.lowercased())
        }
        return result
    }

    static func origin(for entry: SkillEntry, lock: [String: LockEntry], agentsRoot: String) -> Origin? {
        guard !isManaged(entry) else { return nil }
        let folder = entry.resolvedPath.map { ($0 as NSString).lastPathComponent } ?? entry.folderName
        if let resolved = entry.resolvedPath,
           (resolved as NSString).deletingLastPathComponent == agentsRoot,
           let locked = lock[folder] {
            return Origin(repo: locked.repo, directory: locked.directory, baseline: locked.baseline)
        }
        guard isSafeComponent(folder) else { return nil }
        if entry.provider == ProviderResolver.cloudflare {
            return Origin(repo: cloudflareRepo, directory: "skills/" + folder, baseline: nil)
        }
        if entry.provider == ProviderResolver.appStoreConnect && folder.hasPrefix("asc-") {
            return Origin(repo: ascRepo, directory: "skills/" + folder, baseline: nil)
        }
        return nil
    }

    static func skillDirectory(_ skillPath: String) -> String? {
        let parts = skillPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !skillPath.hasPrefix("/"), parts.last == "SKILL.md" else { return nil }
        let directory = parts.dropLast()
        guard directory.allSatisfy(isSafeComponent) else { return nil }
        return directory.joined(separator: "/")
    }

    static func isSafeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".."
            && value.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }
    }

    static func isRepo(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && parts.allSatisfy(isSafeComponent)
    }

    static func isSHA(_ value: String) -> Bool {
        value.count == 40 && value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }
    }

    static func webURL(repo: String, directory: String) -> URL? {
        URL(string: "https://github.com/\(repo)" + (directory.isEmpty ? "" : "/tree/HEAD/\(directory)"))
    }

    static func treeRequest(repo: String) -> URLRequest? {
        guard isRepo(repo), let url = URL(string: "https://api.github.com/repos/\(repo)/git/trees/HEAD?recursive=1") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("SkillShelf", forHTTPHeaderField: "User-Agent")
        return request
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private actor TreeCache {
        var entries: [String: (etag: String, tree: RepoTree)] = [:]

        func store(_ tree: RepoTree, repo: String, etag: String?) {
            entries[repo] = etag.map { ($0, tree) }
        }

        func entry(for repo: String) -> (etag: String, tree: RepoTree)? { entries[repo] }
    }

    private static let cache = TreeCache()

    @Sendable static func fetchTree(repo: String) async -> Result<RepoTree, FetchError> {
        guard var request = treeRequest(repo: repo) else { return .failure(.invalidResponse) }
        let cached = await cache.entry(for: repo)
        request.setValue(cached?.etag, forHTTPHeaderField: "If-None-Match")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
            switch http.statusCode {
            case 304: return cached.map { .success($0.tree) } ?? .failure(.invalidResponse)
            case 200:
                guard let tree = parseTree(data) else { return .failure(.invalidResponse) }
                await cache.store(tree, repo: repo, etag: http.value(forHTTPHeaderField: "ETag"))
                return .success(tree)
            case 404, 409: return .failure(.notFound)
            case 403, 429: return .failure(.rateLimited)
            default: return .failure(.http(http.statusCode))
            }
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    static func parseTree(_ data: Data) -> RepoTree? {
        struct Response: Decodable {
            struct Item: Decodable {
                let path: String
                let type: String
                let sha: String
            }
            let sha: String
            let tree: [Item]
            let truncated: Bool?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), isSHA(response.sha) else { return nil }
        var trees: [String: String] = [:]
        for item in response.tree where item.type == "tree" && isSHA(item.sha) {
            trees[item.path] = item.sha.lowercased()
        }
        return RepoTree(rootSHA: response.sha.lowercased(), trees: trees, truncated: response.truncated ?? false)
    }
}

enum GitTree {
    static let ignored: Set<String> = [".DS_Store", ".git"]

    static func hash(directory: String) -> String? {
        guard let digest = treeDigest(directory) else { return nil }
        return hex(digest ?? emptyTree)
    }

    private static let emptyTree = Data(Insecure.SHA1.hash(data: Data("tree 0\u{0}".utf8)))

    private static func treeDigest(_ directory: String) -> Data?? {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: directory) else { return nil }
        var items: [(sortKey: [UInt8], record: Data)] = []
        for name in names where !ignored.contains(name) {
            let path = directory + "/" + name
            guard let attributes = try? files.attributesOfItem(atPath: path),
                  let type = attributes[.type] as? FileAttributeType else { return nil }
            let mode: String
            let digest: Data
            switch type {
            case .typeDirectory:
                guard let child = treeDigest(path) else { return nil }
                guard let child else { continue }
                mode = "40000"
                digest = child
            case .typeSymbolicLink:
                guard let target = try? files.destinationOfSymbolicLink(atPath: path) else { return nil }
                mode = "120000"
                digest = blob(Data(target.utf8))
            case .typeRegular:
                guard let data = files.contents(atPath: path) else { return nil }
                let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
                mode = permissions & 0o100 != 0 ? "100755" : "100644"
                digest = blob(data)
            default:
                return nil
            }
            let record = Data("\(mode) \(name)\u{0}".utf8) + digest
            items.append((Array(name.utf8) + (mode == "40000" ? [UInt8(ascii: "/")] : []), record))
        }
        guard !items.isEmpty else { return .some(nil) }
        let body = items.sorted { $0.sortKey.lexicographicallyPrecedes($1.sortKey) }.reduce(into: Data()) { $0 += $1.record }
        return .some(object("tree", body))
    }

    static func blob(_ data: Data) -> Data {
        object("blob", data)
    }

    private static func object(_ kind: String, _ body: Data) -> Data {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("\(kind) \(body.count)\u{0}".utf8))
        hasher.update(data: body)
        return Data(hasher.finalize())
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
