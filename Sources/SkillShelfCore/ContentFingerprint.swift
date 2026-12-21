import CryptoKit
import Foundation

enum ContentFingerprint {
    static func fingerprints(for entries: [SkillEntry]) -> [String: String] {
        var targetsByName: [String: Set<String>] = [:]
        for entry in entries {
            guard let resolved = entry.resolvedPath else { continue }
            targetsByName[entry.folderName, default: []].insert(resolved)
            targetsByName[(resolved as NSString).lastPathComponent, default: []].insert(resolved)
        }
        let paths = targetsByName.values.filter { $0.count > 1 }.reduce(into: Set<String>()) { $0.formUnion($1) }
        var result: [String: String] = [:]
        for path in paths {
            if let fingerprint = fingerprint(of: path) { result[path] = fingerprint }
        }
        return result
    }

    static func fingerprint(of directory: String) -> String? {
        guard let canonical = Paths.canonical(directory) else { return nil }
        var hasher = SHA256()
        guard walk(canonical, relative: "", into: &hasher) else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func walk(_ directory: String, relative: String, into hasher: inout SHA256) -> Bool {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: directory) else { return false }
        for name in names.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) where name != ".DS_Store" {
            let path = directory + "/" + name
            let itemRelative = relative.isEmpty ? name : relative + "/" + name
            guard let attributes = try? files.attributesOfItem(atPath: path),
                  let type = attributes[.type] as? FileAttributeType else { return false }
            if type == .typeDirectory {
                hasher.update(data: Data("D\u{0}\(itemRelative)\u{0}".utf8))
                guard walk(path, relative: itemRelative, into: &hasher) else { return false }
            } else {
                guard type == .typeRegular else { return false }
                hasher.update(data: Data("F\u{0}\(itemRelative)\u{0}".utf8))
                if itemRelative == "SKILL.md" {
                    guard let data = files.contents(atPath: path) else { return false }
                    hasher.update(data: Data(SHA256.hash(data: normalizedSkill(data))))
                } else {
                    guard let digest = try? fileDigest(path) else { return false }
                    hasher.update(data: Data(digest))
                }
            }
        }
        return true
    }

    private static func fileDigest(_ path: String) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? file.close() }
        var digest = SHA256()
        while let bytes = try file.read(upToCount: 256 * 1024), !bytes.isEmpty {
            digest.update(data: bytes)
        }
        return digest.finalize()
    }

    static func normalizedSkill(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8),
              !text.contains("\r"),
              text.hasPrefix("---\n")
        else { return raw(data) }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let close = lines.dropFirst().firstIndex(of: "---") else { return raw(data) }
        var keyed: [(String, ArraySlice<Substring>)] = []
        var keys = Set<String>()
        var index = 1
        while index < close {
            let start = index
            let line = lines[index]
            index += 1
            guard let colon = line.firstIndex(of: ":") else { return raw(data) }
            let key = String(line[..<colon])
            let value = line[line.index(after: colon)...]
            guard !key.isEmpty,
                  key.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }),
                  value.hasPrefix(" "),
                  !value.dropFirst().trimmingCharacters(in: .whitespaces).isEmpty,
                  keys.insert(key).inserted
            else { return raw(data) }
            let scalar = value.trimmingCharacters(in: .whitespaces)
            if ["|", "|-", "|+", ">", ">-", ">+"].contains(scalar) {
                guard index < close, lines[index].hasPrefix(" ") else { return raw(data) }
                while index < close && (lines[index].isEmpty || lines[index].hasPrefix(" ")) {
                    index += 1
                }
            } else if ["|", ">", "[", "{", "&", "*", "!", "#"].contains(where: { scalar.hasPrefix($0) }) {
                return raw(data)
            }
            keyed.append((key, lines[start..<index]))
        }
        let sorted = keyed.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
        let rebuilt = (["---"] + sorted + lines[close...]).joined(separator: "\n")
        return Data(("N\u{0}" + rebuilt).utf8)
    }

    private static func raw(_ data: Data) -> Data {
        Data("R\u{0}".utf8) + data
    }
}
