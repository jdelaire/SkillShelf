import SkillShelfCore
import SwiftUI

struct PromptPartList: View {
    @Environment(AppModel.self) private var model
    let harness: HarnessID
    @State private var showMissingInstructions = false

    var body: some View {
        @Bindable var prompts = model.prompts
        let query = model.search.trimmingCharacters(in: .whitespaces)
        let parts = prompts.parts(for: harness).filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
        }
        let groups = Dictionary(grouping: parts, by: \.layer)
        let instructions = groups[.instructions] ?? []
        let activeInstructions = instructions.filter { $0.status != .missing }
        let missingInstructions = instructions.filter { $0.status == .missing }
        let collapseMissing = query.isEmpty && missingInstructions.count > 3

        List(selection: $prompts.selection) {
            Section {
                ForEach(groups[.base] ?? []) { part in
                    PromptPartRow(part: part).tag(part.id)
                }
            } header: {
                PromptBaseHeader(prompts: prompts, harness: harness)
            }
            if !instructions.isEmpty {
                Section("Instructions") {
                    ForEach(activeInstructions) { part in
                        PromptPartRow(part: part).tag(part.id)
                    }
                    if collapseMissing {
                        DisclosureGroup(
                            "Missing locations (\(missingInstructions.count))",
                            isExpanded: $showMissingInstructions
                        ) {
                            ForEach(missingInstructions) { part in
                                PromptPartRow(part: part).tag(part.id)
                            }
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        ForEach(missingInstructions) { part in
                            PromptPartRow(part: part).tag(part.id)
                        }
                    }
                }
            }
            if let agents = groups[.agentDefinitions], !agents.isEmpty {
                Section("Agent definitions") {
                    ForEach(agents) { part in
                        PromptPartRow(part: part).tag(part.id)
                    }
                }
            }
            Section {
                if let error = prompts.captureError[harness] {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                ForEach(groups[.capture] ?? []) { part in
                    PromptPartRow(part: part).tag(part.id)
                }
            } header: {
                PromptCaptureHeader(prompts: prompts, harness: harness)
            }
        }
        .task(id: harness) {
            showMissingInstructions = false
            let state = model.prompts
            async let base = state.loadBase(harness)
            await state.loadCaptures(harness)
            _ = await base
            selectDefaultPartIfNeeded(in: state)
        }
    }

    private func selectDefaultPartIfNeeded(in state: PromptState) {
        let harnessParts = state.parts(for: harness)
        if let current = state.selection, harnessParts.contains(where: { $0.id == current }) {
            return
        }
        let preferred = harnessParts.first { $0.layer == .base && $0.status == .present }
            ?? harnessParts.first { $0.status == .present }
            ?? harnessParts.first
        state.selection = preferred?.id
    }
}

private struct PromptPartRow: View {
    let part: PromptPart

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            switch part.status {
            case .present:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Present")
            case .missing:
                Image(systemName: "circle.dashed")
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Missing")
            case .unavailable(let reason):
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
                    .help(reason)
                    .accessibilityLabel("Unavailable: \(reason)")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(part.title)
                    .foregroundStyle(part.status == .present ? .primary : .secondary)
                if case .unavailable(let reason) = part.status {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else if !part.notes.isEmpty {
                    Text(part.notes.joined(separator: "\n"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct PromptBaseHeader: View {
    let prompts: PromptState
    let harness: HarnessID
    @State private var retrying = false

    var body: some View {
        HStack {
            if case .loaded(let base) = prompts.base[harness] {
                let effectiveParts = prompts.baseParts(for: harness)
                let hasTransientError = base.parts.contains {
                    if case .unavailable(let reason) = $0.status { return reason.hasPrefix("Could not") }
                    return false
                }
                let isBuiltInBase = base.parts.contains { $0.status == .present }
                let hasCapturedBase = effectiveParts.contains {
                    if case .capturedBase = $0.source { return true }
                    return false
                }
                Text("Base prompt @ \(base.version ?? "Unknown")")
                Spacer()
                if hasTransientError {
                    Button("Retry") {
                        retrying = true
                        Task {
                            await prompts.loadBase(harness, force: true)
                            retrying = false
                        }
                    }
                    .disabled(retrying)
                    .buttonStyle(.borderless)
                } else if !isBuiltInBase, CaptureAdapters.adapter(for: harness) != nil {
                    if prompts.capturing == harness {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(hasCapturedBase ? "Recapture" : "Capture") {
                            Task { await prompts.capture(harness) }
                        }
                        .disabled(prompts.capturing != nil)
                        .buttonStyle(.borderless)
                    }
                }
            } else {
                Text("Base prompt")
                Spacer()
                ProgressView().controlSize(.small)
            }
        }
    }
}

private struct PromptCaptureHeader: View {
    let prompts: PromptState
    let harness: HarnessID

    var body: some View {
        HStack {
            Text("Capture")
            Spacer()
            if prompts.capturing == harness {
                ProgressView().controlSize(.small)
            }
            Button("Capture now") {
                Task { await prompts.capture(harness) }
            }
            .buttonStyle(.borderless)
            .disabled(prompts.capturing != nil || CaptureAdapters.adapter(for: harness) == nil)
            .help(CaptureAdapters.unavailableReason(for: harness) ?? "Capture system prompts from \(harness.displayName)")
        }
    }
}
