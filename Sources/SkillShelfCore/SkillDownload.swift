import Foundation

enum SkillDownload {
    enum Failure: Error, Equatable, Sendable {
        case invalidInput, destinationExists, notFound, rateLimited, invalidResponse, truncated
        case http(Int)
        case unsupportedEntry(String)
        case limitExceeded
        case contentMismatch(String)
        case revisionMismatch
    }

    struct Limits: Sendable {
        var files = 500
        var fileBytes = 5 * 1024 * 1024
        var totalBytes = 25 * 1024 * 1024
        var depth = 16
    }

    typealias Loader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    struct Entry: Sendable {
        let path: String
        let executable: Bool
        let sha: String
        let size: Int
    }

    struct Listing: Sendable {
        let directories: [String]
        let files: [Entry]
    }

    actor Batch {
        private var commits: [String: String] = [:]

        func stage(repo: String, directory: String, revision: String, destination: URL) async throws -> String {
            let commit = try await SkillDownload.stage(
                repo: repo, directory: directory, revision: revision, destination: destination,
                limits: Limits(), pinned: commits[repo]
            ) { try await SkillUpdateChecker.session.data(for: $0) }
            commits[repo] = commit
            return commit
        }
    }

    static func stage(
        repo: String, directory: String, revision: String, destination: URL,
        limits: Limits, pinned: String? = nil, load: @escaping Loader
    ) async throws -> String {
        let revision = revision.lowercased()
        guard SkillUpdateChecker.isRepo(repo), SkillUpdateChecker.isSHA(revision),
              directory.isEmpty || directory.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ SkillUpdateChecker.isSafeComponent(String($0)) }),
              destination.isFileURL
        else { throw Failure.invalidInput }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw Failure.destinationExists }

        let commitText: String
        if let pinned {
            commitText = pinned
        } else {
            let data = try await fetch(api(repo, "commits/HEAD"), accept: "application/vnd.github.sha", load: load)
            commitText = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        guard SkillUpdateChecker.isSHA(commitText) else { throw Failure.invalidResponse }
        let listing = try parse(try await fetch(api(repo, "git/trees/\(revision)?recursive=1"), load: load), revision: revision, limits: limits)

        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        do {
            for path in listing.directories {
                try FileManager.default.createDirectory(at: destination.appending(path: path), withIntermediateDirectories: false)
            }
            try await download(listing.files, repo: repo, commit: commitText, directory: directory, destination: destination, load: load)
            guard GitTree.hash(directory: destination.path) == revision else { throw Failure.revisionMismatch }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return commitText
    }

    static func parse(_ data: Data, revision: String, limits: Limits) throws -> Listing {
        struct Response: Decodable {
            struct Item: Decodable {
                let path: String
                let mode: String
                let type: String
                let sha: String
                let size: Int?
            }
            let sha: String
            let tree: [Item]
            let truncated: Bool?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              response.sha.lowercased() == revision
        else { throw Failure.invalidResponse }
        guard response.truncated != true else { throw Failure.truncated }

        var directories: [String] = []
        var files: [Entry] = []
        var seen = Set<String>()
        var total = 0
        for item in response.tree {
            let parts = item.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count <= limits.depth, parts.allSatisfy(isAllowedName),
                  seen.insert(item.path.lowercased()).inserted,
                  SkillUpdateChecker.isSHA(item.sha)
            else { throw Failure.unsupportedEntry(item.path) }
            switch (item.type, item.mode) {
            case ("tree", "040000"), ("tree", "40000"):
                directories.append(item.path)
            case ("blob", "100644"), ("blob", "100755"):
                guard let size = item.size, size >= 0 else { throw Failure.invalidResponse }
                total += size
                guard size <= limits.fileBytes, total <= limits.totalBytes, files.count < limits.files else { throw Failure.limitExceeded }
                files.append(Entry(path: item.path, executable: item.mode == "100755", sha: item.sha.lowercased(), size: size))
            default:
                throw Failure.unsupportedEntry(item.path)
            }
        }
        let known = Set(directories)
        for path in directories + files.map(\.path) {
            let parent = (path as NSString).deletingLastPathComponent
            guard parent.isEmpty || known.contains(parent) else { throw Failure.invalidResponse }
        }
        return Listing(directories: directories.sorted { $0.count < $1.count }, files: files)
    }

    static func isAllowedName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255 else { return false }
        if GitTree.ignored.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return false }
        return !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f || $0 == "/" || $0 == "\\" || $0 == ":" }
    }

    private static func download(
        _ files: [Entry], repo: String, commit: String, directory: String, destination: URL, load: @escaping Loader
    ) async throws {
        try await withThrowingTaskGroup(of: (Entry, Data).self) { group in
            var pending = files[...]
            func next() {
                guard let entry = pending.popFirst() else { return }
                group.addTask {
                    let remote = directory.isEmpty ? entry.path : directory + "/" + entry.path
                    let data = try await fetch(raw(repo, commit, remote), load: load)
                    guard data.count == entry.size, GitTree.hex(GitTree.blob(data)) == entry.sha else {
                        throw Failure.contentMismatch(entry.path)
                    }
                    return (entry, data)
                }
            }
            for _ in 0..<6 { next() }
            while let result = try await group.next() {
                let (entry, data) = result
                let created = FileManager.default.createFile(
                    atPath: destination.appending(path: entry.path).path, contents: data,
                    attributes: [.posixPermissions: NSNumber(value: entry.executable ? 0o755 : 0o644)]
                )
                guard created else { throw CocoaError(.fileWriteUnknown) }
                next()
            }
        }
    }

    private static func api(_ repo: String, _ suffix: String) -> URL? {
        URL(string: "https://api.github.com/repos/\(repo)/\(suffix)")
    }

    private static func raw(_ repo: String, _ commit: String, _ path: String) -> URL? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/;?#"))
        let encoded = path.split(separator: "/").compactMap { $0.addingPercentEncoding(withAllowedCharacters: allowed) }
        return URL(string: "https://raw.githubusercontent.com/\(repo)/\(commit)/" + encoded.joined(separator: "/"))
    }

    private static func fetch(_ url: URL?, accept: String = "application/vnd.github+json", load: Loader) async throws -> Data {
        guard let url else { throw Failure.invalidInput }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("SkillShelf", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await load(request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        switch http.statusCode {
        case 200: return data
        case 404, 409, 422: throw Failure.notFound
        case 403, 429: throw Failure.rateLimited
        default: throw Failure.http(http.statusCode)
        }
    }
}

extension SkillDownload.Failure: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidInput: "Check the source and installation path."
        case .destinationExists: "The staging folder already exists."
        case .notFound: "GitHub could not find this version. Check for updates again."
        case .rateLimited: "GitHub limited requests. Try again later."
        case .invalidResponse: "GitHub returned an unexpected response."
        case .http(let code): "GitHub returned HTTP \(code)."
        case .unsupportedEntry(let path): "Unsupported file or link at \(path)."
        case .limitExceeded, .truncated: "This download exceeds SkillShelf’s size or file limits."
        case .contentMismatch, .revisionMismatch: "Downloaded files differ from the reviewed version. Check for updates again."
        }
    }
}
