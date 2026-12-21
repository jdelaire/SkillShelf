import Foundation
import Testing
@testable import SkillShelfCore

private let repo = "acme/skills"
private let commit = String(repeating: "c", count: 40)

private struct Upstream {
    struct File {
        let path: String
        let body: String
        var executable = false
    }

    var revision: String
    var items: [[String: Any]] = []
    var raw: [String: Data] = [:]
    var truncated = false

    init(_ files: [File]) throws {
        let source = NSTemporaryDirectory() + "skilldownload-src-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: source) }
        var directories = Set<String>()
        for file in files {
            let path = source + "/" + file.path
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(file.body.utf8).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.posixPermissions: file.executable ? 0o755 : 0o644], ofItemAtPath: path)
            var parent = (file.path as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                directories.insert(parent)
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        revision = try #require(GitTree.hash(directory: source))
        for directory in directories {
            items.append(["path": directory, "mode": "040000", "type": "tree", "sha": String(repeating: "d", count: 40)])
        }
        for file in files {
            let data = Data(file.body.utf8)
            items.append([
                "path": file.path, "mode": file.executable ? "100755" : "100644", "type": "blob",
                "sha": GitTree.hex(GitTree.blob(data)), "size": data.count,
            ])
            raw["https://raw.githubusercontent.com/\(repo)/\(commit)/skills/demo/" + file.path.replacingOccurrences(of: " ", with: "%20")] = data
        }
    }

    var treeJSON: Data {
        try! JSONSerialization.data(withJSONObject: ["sha": revision, "tree": items, "truncated": truncated] as [String: Any])
    }

    var loader: SkillDownload.Loader {
        var routes = raw
        routes["https://api.github.com/repos/\(repo)/commits/HEAD"] = Data((commit + "\n").utf8)
        routes["https://api.github.com/repos/\(repo)/git/trees/\(revision)?recursive=1"] = treeJSON
        return { [routes] request in
            let url = request.url!
            let body = routes[url.absoluteString]
            let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
            return (body ?? Data(), response)
        }
    }
}

@Suite struct SkillDownloadTests {
    let root = URL(fileURLWithPath: NSTemporaryDirectory() + "skilldownload-" + UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func stage(_ upstream: Upstream, revision: String? = nil, limits: SkillDownload.Limits = .init()) async throws -> String {
        try await SkillDownload.stage(
            repo: repo, directory: "skills/demo", revision: revision ?? upstream.revision,
            destination: root.appending(path: "out"), limits: limits, load: upstream.loader
        )
    }

    private var out: String { root.appending(path: "out").path }

    @Test func stagesPinnedFilesWithModesAndReturnsCommit() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let upstream = try Upstream([
            .init(path: "SKILL.md", body: "---\nname: demo\n---\nBody\n"),
            .init(path: "scripts/run.sh", body: "echo hi\n", executable: true),
            .init(path: "docs/deep/My Notes.md", body: "notes\n"),
        ])

        #expect(try await stage(upstream) == commit)
        #expect(GitTree.hash(directory: out) == upstream.revision)
        let mode = try FileManager.default.attributesOfItem(atPath: out + "/scripts/run.sh")[.posixPermissions] as? Int
        #expect(mode == 0o755)
        #expect(FileManager.default.contents(atPath: out + "/docs/deep/My Notes.md") == Data("notes\n".utf8))
    }

    @Test(arguments: [
        ["path": "link", "mode": "120000", "type": "blob"],
        ["path": "vendor", "mode": "160000", "type": "commit"],
        ["path": "../escape", "mode": "100644", "type": "blob"],
        ["path": ".git/config", "mode": "100644", "type": "blob"],
        ["path": ".GIT", "mode": "040000", "type": "tree"],
        ["path": "a//b", "mode": "100644", "type": "blob"],
        ["path": "SKILL.MD", "mode": "100644", "type": "blob"],
    ])
    func rejectsUnsafeEntriesWithoutLeavingDestination(_ extra: [String: String]) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var upstream = try Upstream([.init(path: "SKILL.md", body: "body\n")])
        var item: [String: Any] = extra
        item["sha"] = String(repeating: "e", count: 40)
        item["size"] = 1
        upstream.items.append(item)

        await #expect(throws: SkillDownload.Failure.unsupportedEntry(extra["path"]!)) { try await stage(upstream) }
        #expect(!FileManager.default.fileExists(atPath: out))
    }

    @Test func rejectsContentThatDiffersFromReviewedTree() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var upstream = try Upstream([.init(path: "SKILL.md", body: "reviewed\n")])
        upstream.raw = upstream.raw.mapValues { _ in Data("tampered\n".utf8) }

        await #expect(throws: SkillDownload.Failure.contentMismatch("SKILL.md")) { try await stage(upstream) }
        #expect(!FileManager.default.fileExists(atPath: out))
    }

    @Test func rejectsModeThatDiffersFromReviewedTree() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var upstream = try Upstream([.init(path: "run.sh", body: "echo\n", executable: true)])
        upstream.items[0]["mode"] = "100644"

        await #expect(throws: SkillDownload.Failure.revisionMismatch) { try await stage(upstream) }
        #expect(!FileManager.default.fileExists(atPath: out))
    }

    @Test func enforcesLimitsTruncationAndFreshDestination() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var upstream = try Upstream([.init(path: "a.md", body: "1234"), .init(path: "b.md", body: "5678")])

        await #expect(throws: SkillDownload.Failure.limitExceeded) { try await stage(upstream, limits: .init(files: 1)) }
        await #expect(throws: SkillDownload.Failure.limitExceeded) { try await stage(upstream, limits: .init(totalBytes: 6)) }
        upstream.truncated = true
        await #expect(throws: SkillDownload.Failure.truncated) { try await stage(upstream) }
        upstream.truncated = false
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: false)
        await #expect(throws: SkillDownload.Failure.destinationExists) { try await stage(upstream) }
        await #expect(throws: SkillDownload.Failure.invalidInput) {
            try await SkillDownload.Batch().stage(repo: "acme", directory: "skills/demo", revision: upstream.revision, destination: root.appending(path: "x"))
        }
    }
}
