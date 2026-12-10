import AppKit
import MarkdownUI
import SkillShelfCore
import SwiftUI

struct PromptTextView: View {
    @Environment(AppModel.self) private var model
    let part: PromptPart
    @State private var loaded: Loaded?
    @State private var reload = 0

    var body: some View {
        let loadID = "\(part.id)#\(model.prompts.contentGeneration)#\(reload)"
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PromptTextHeader(part: part, layout: model.layout, prompts: model.prompts)
                Divider()
                switch part.status {
                case .missing:
                    VStack(alignment: .leading, spacing: 8) {
                        Label("This instruction file has not been created yet.", systemImage: "doc.badge.ellipsis")
                            .foregroundStyle(.secondary)
                    }
                case .unavailable(let reason):
                    unavailableView(reason: reason)
                case .present:
                    if let loaded, loaded.id == loadID {
                        switch loaded.parsed {
                        case .rendered(_, let content):
                            Markdown(content, baseURL: baseURL)
                                .markdownTheme(.shelf)
                                .markdownImageProvider(LocalImageProvider())
                                .markdownInlineImageProvider(LocalInlineImageProvider())
                                .textSelection(.enabled)
                                .frame(maxWidth: 720, alignment: .leading)
                        case .failed(let reason):
                            Label(reason, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Button("Retry") { reload += 1 }
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: loadID) {
            guard part.status == .present else {
                loaded = nil
                return
            }
            let text = await PromptContent.load(part, fetcher: URLSessionFetcher())
            guard !Task.isCancelled else { return }
            let parsed = await Self.parse(text)
            guard !Task.isCancelled else { return }
            loaded = Loaded(id: loadID, parsed: parsed)
        }
        .toolbar {
            ToolbarItemGroup {
                PromptActions(source: part.source, text: loaded?.id == loadID ? loaded?.parsed.text : nil)
            }
        }
    }

    @ViewBuilder
    private func unavailableView(reason: String) -> some View {
        if reason.hasPrefix("Could not") {
            VStack(alignment: .leading, spacing: 10) {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("Retry") {
                    if part.layer == .base {
                        Task { await model.prompts.loadBase(part.harness, force: true) }
                    } else {
                        reload += 1
                    }
                }
            }
        } else if part.layer == .base, CaptureAdapters.adapter(for: part.harness) != nil {
            VStack(alignment: .leading, spacing: 12) {
                Label(reason, systemImage: "tray.and.arrow.down")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("SkillShelf runs \(part.harness.displayName) inside a loopback-only network sandbox with a placeholder API key to inspect the system prompt it sends.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 560, alignment: .leading)
                HStack(spacing: 10) {
                    Button {
                        Task { await model.prompts.capture(part.harness) }
                    } label: {
                        if model.prompts.capturing == part.harness {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Capturing...")
                            }
                        } else {
                            Label("Capture base prompt", systemImage: "arrow.down.circle")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.prompts.capturing != nil)
                }
                if let error = model.prompts.captureError[part.harness] {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        } else {
            Label(reason, systemImage: "info.circle")
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var baseURL: URL? {
        switch part.source {
        case .file(let path, _), .capture(let path), .capturedBase(let path):
            URL(fileURLWithPath: path).deletingLastPathComponent()
        case .remote(let url, _):
            url.deletingLastPathComponent()
        case .none:
            nil
        }
    }

    private struct Loaded {
        let id: String
        let parsed: Parsed
    }

    enum Parsed: @unchecked Sendable {
        case rendered(text: String, content: MarkdownContent)
        case failed(String)

        var text: String? {
            if case .rendered(let text, _) = self { return text }
            return nil
        }
    }

    @concurrent
    static func parse(_ text: PromptText) async -> Parsed {
        switch text {
        case .markdown(let text):
            return .rendered(text: text, content: MarkdownContent(text))
        case .code(let text, let language):
            var longest = 0
            var count = 0
            for byte in text.utf8 {
                count = byte == 96 ? count + 1 : 0
                longest = max(longest, count)
            }
            let fence = String(repeating: "`", count: max(3, longest + 1))
            let markdown = fence + language + "\n" + text + "\n" + fence
            return .rendered(text: text, content: MarkdownContent(markdown))
        case .failed(let reason):
            return .failed(reason)
        }
    }
}

private struct PromptTextHeader: View {
    let part: PromptPart
    let layout: SkillShelfCore.Layout
    let prompts: PromptState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(part.title).font(.title2.weight(.semibold))
                Spacer()
                if case .capturedBase = part.source,
                   case .loaded(let base) = prompts.base[part.harness],
                   let installed = base.version,
                   part.version != installed {
                    Button {
                        Task { await prompts.capture(part.harness) }
                    } label: {
                        if prompts.capturing == part.harness {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Recapture for v\(installed)")
                        }
                    }
                    .controlSize(.small)
                    .disabled(prompts.capturing != nil)
                }
            }
            switch part.source {
            case .file(let path, let key):
                Text(layout.display(path))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let key {
                    Text(key)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            case .capture(let path), .capturedBase(let path):
                Text(layout.display(path))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            case .remote(let url, _):
                Text(url.absoluteString)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            case .none:
                EmptyView()
            }
            if let version = part.version {
                Text("Version \(version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !part.notes.isEmpty {
                Text(part.notes.joined(separator: "\n"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

private struct PromptActions: View {
    let source: PromptSource
    let text: String?

    var body: some View {
        if let fileURL {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .help("Reveal in Finder")
        }
        Button {
            if let openURL { NSWorkspace.shared.open(openURL) }
        } label: {
            Label("Open", systemImage: "arrow.up.forward.app")
        }
        .help("Open")
        .disabled(openURL == nil)
        Button {
            if let text {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        } label: {
            Label("Copy text", systemImage: "doc.on.doc")
        }
        .help("Copy text")
        .disabled(text == nil)
    }

    private var fileURL: URL? {
        switch source {
        case .file(let path, _), .capture(let path), .capturedBase(let path):
            URL(fileURLWithPath: path)
        case .remote, .none:
            nil
        }
    }

    private var openURL: URL? {
        if case .remote(let url, _) = source { return url }
        return fileURL
    }
}
