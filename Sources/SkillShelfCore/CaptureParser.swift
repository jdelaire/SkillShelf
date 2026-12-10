import Foundation

public enum MainRequest: Sendable, Equatable {
    case found(Int)
    case bestGuess(Int)
    case unknown
}

public struct CaptureSections: Sendable {
    public var system: [String]
    public var tools: [(name: String, summary: String)]
    public var toolsJSON: String?
    public var messages: [(role: String, text: String)]
    public var raw: String?

    public init(
        system: [String] = [], tools: [(name: String, summary: String)] = [], toolsJSON: String? = nil,
        messages: [(role: String, text: String)] = [], raw: String? = nil
    ) {
        self.system = system
        self.tools = tools
        self.toolsJSON = toolsJSON
        self.messages = messages
        self.raw = raw
    }
}

public enum CaptureParser {
    public static func mainRequest(_ requests: [CapturedRequest], sentinel: String) -> MainRequest {
        var bestTools: (index: Int, tools: Int, bytes: Int)?
        var bestGuess: Int?
        for (index, request) in requests.enumerated() where request.body.contains(sentinel) {
            let count = toolCount(request.body)
            if count > 0 {
                let bytes = request.body.utf8.count
                if let current = bestTools {
                    if count > current.tools || (count == current.tools && bytes > current.bytes) {
                        bestTools = (index, count, bytes)
                    }
                } else {
                    bestTools = (index, count, bytes)
                }
            } else if bestGuess == nil {
                bestGuess = index
            }
        }
        if let bestTools { return .found(bestTools.index) }
        return bestGuess.map(MainRequest.bestGuess) ?? .unknown
    }

    public static func sections(_ body: String) -> CaptureSections {
        guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8), options: .fragmentsAllowed) else {
            return CaptureSections(raw: body)
        }
        guard let object = json as? [String: Any] else {
            return CaptureSections(raw: prettyJSON(json) ?? body)
        }

        var result = CaptureSections()
        if object["system"] is String || object["system"] is [Any] {
            result.system = textBlocks(object["system"])
            result.messages = messages(object["messages"])
        } else if object["messages"] is [Any] {
            for message in messages(object["messages"]) {
                if message.role == "system" || message.role == "developer" {
                    result.system.append(message.text)
                } else {
                    result.messages.append(message)
                }
            }
        } else if object["input"] is [Any] || object["input"] is String || object["instructions"] is String {
            result.system = textBlocks(object["instructions"])
            if let input = object["input"] as? String {
                result.messages = [(role: "user", text: input)]
            } else {
                result.messages = messages(object["input"])
            }
        } else {
            return CaptureSections(raw: prettyJSON(json) ?? body)
        }

        if let tools = tools(in: object) {
            result.toolsJSON = prettyJSON(tools)
            result.tools = tools.compactMap { item in
                guard let tool = item as? [String: Any] else { return nil }
                let metadata = tool["type"] as? String == "function" ? tool["function"] as? [String: Any] ?? tool : tool
                guard let name = metadata["name"] as? String ?? tool["type"] as? String else { return nil }
                let description = metadata["description"] as? String ?? ""
                return (name: name, summary: String(description.prefix { !$0.isNewline }))
            }
        }
        return result
    }

    public static func hasTools(_ body: String) -> Bool {
        toolCount(body) > 0
    }

    public static func toolCount(_ body: String) -> Int {
        guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let tools = tools(in: object) else { return 0 }
        return tools.count
    }

    private static func tools(in object: [String: Any]) -> [Any]? {
        var tools = object["tools"] as? [Any]
        for value in object["input"] as? [Any] ?? [] {
            guard let item = value as? [String: Any], item["type"] as? String == "additional_tools",
                  let additional = item["tools"] as? [Any] else { continue }
            if tools == nil { tools = [] }
            tools?.append(contentsOf: additional)
        }
        return tools
    }

    private static func textBlocks(_ content: Any?) -> [String] {
        if let text = content as? String { return [text] }
        guard let blocks = content as? [Any] else { return [] }
        return blocks.compactMap { ($0 as? [String: Any])?["text"] as? String }
    }

    private static func messages(_ content: Any?) -> [(role: String, text: String)] {
        guard let items = content as? [Any] else { return [] }
        return items.compactMap { item in
            guard let message = item as? [String: Any], let role = message["role"] as? String else { return nil }
            return (role: role, text: textBlocks(message["content"]).joined(separator: "\n"))
        }
    }

    private static func prettyJSON(_ object: Any) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .fragmentsAllowed]
        ) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
