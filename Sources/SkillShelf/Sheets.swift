import SkillShelfCore
import SwiftUI

struct DeleteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: DeleteRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete \(request.entry.name)").font(.title3.weight(.semibold))
            switch request.result {
            case .blocked(let reason):
                Text(reason).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            case .options(let options):
                ForEach(options) { option in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(option.detail)
                        PathList(paths: option.affectedPaths.map(model.layout.display))
                        Button(role: .destructive) {
                            Task { await model.perform(option) }
                        } label: {
                            Text(option.title)
                        }
                        .disabled(model.isWorking)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
                HStack {
                    if model.isWorking { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

struct PushSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: PushRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Push \(request.entry.name) to all harnesses").font(.title3.weight(.semibold))
            switch request.result {
            case .blocked(let reason):
                Text(reason).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            case .steps(let steps):
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach(steps) { step in
                        GridRow {
                            Text(step.harness.displayName).fontWeight(.medium)
                            outcome(step.outcome)
                        }
                    }
                }
                let links = steps.filter { if case .link = $0.outcome { true } else { false } }
                HStack {
                    if model.isWorking { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(links.isEmpty ? "Nothing to do" : "Create \(links.count) link\(links.count == 1 ? "" : "s")") {
                        Task { await model.push(steps) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(links.isEmpty || model.isWorking)
                }
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    @ViewBuilder
    private func outcome(_ outcome: PushStep.Outcome) -> some View {
        switch outcome {
        case .present(let via):
            Label("Already there via \(via)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .link(let path, let destination):
            Label {
                Text("Link \(model.layout.display(path)) → \(destination)")
                    .font(.callout.monospaced())
            } icon: {
                Image(systemName: "link.badge.plus").foregroundStyle(.blue)
            }
        case .conflict(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }
}

struct PathList: View {
    let paths: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(paths, id: \.self) { path in
                Text(path).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)
    }
}

struct OrganizeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: OrganizeRequest

    var body: some View {
        let plan = request.plan
        let title = request.targetEntry.map { "Move \($0.name) to ~/.agents/skills" } ?? "Organize skills into ~/.agents/skills"
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold))
            Text("Moves local shareable skill folders into ~/.agents/skills and keeps harness folders working via symlinks.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Keep symlinks in roots that already read ~/.agents/skills", isOn: Binding(
                    get: { request.keepRedundantLinks },
                    set: { model.updateOrganize(keepRedundantLinks: $0) }
                ))
                Text("Codex, Cursor, OpenCode, Grok, and Muse read ~/.agents/skills directly. Uncheck to avoid duplicate entries in those harnesses.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if plan.items.isEmpty && plan.conflicts.isEmpty {
                Label("Everything eligible is already organized.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !plan.conflicts.isEmpty {
                            conflictSection(plan)
                        }
                        if !plan.moves.isEmpty || !plan.skipped.isEmpty {
                            actionsSection(plan)
                        }
                    }
                }
                .frame(maxHeight: 380)
            }
            if let summary = footnote(plan) {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if model.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(actionTitle(plan)) {
                    Task { await model.organize(plan) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan.moves.isEmpty || model.isWorking)
            }
        }
        .padding(20)
        .frame(width: 680)
    }

    @ViewBuilder
    private func conflictSection(_ plan: OrganizePlan) -> some View {
        let identical = plan.conflicts.filter(\.allIdentical).count
        let diverged = plan.conflicts.count - identical
        let headerParts = [
            "\(plan.conflicts.count) conflict\(plan.conflicts.count == 1 ? "" : "s")",
            identical > 0 ? "\(identical) identical" : nil,
            diverged > 0 ? "\(diverged) different" : nil,
        ].compactMap { $0 }.joined(separator: " · ")

        VStack(alignment: .leading, spacing: 8) {
            Text("Conflicts (\(headerParts))")
                .font(.headline)
            ForEach(plan.conflicts) { conflict in
                OrganizeConflictRow(
                    conflict: conflict,
                    selectedPath: plan.selectedResolutions[conflict.name]
                )
            }
        }
    }

    @ViewBuilder
    private func actionsSection(_ plan: OrganizePlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !plan.conflicts.isEmpty {
                Text("Planned changes")
                    .font(.headline)
            }
            ForEach(plan.moves) { item in
                OrganizeActionRow(item: item)
            }
            ForEach(plan.skipped) { item in
                if case .skip(let reason) = item.action {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.entry.name).fontWeight(.medium)
                            Text(reason).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    private func actionTitle(_ plan: OrganizePlan) -> String {
        let count = plan.moves.count
        if count == 0 { return "Nothing to organize" }
        return "Organize \(count) skill\(count == 1 ? "" : "s")"
    }

    private func footnote(_ plan: OrganizePlan) -> String? {
        var parts: [String] = []
        if plan.trashedDuplicateCount > 0 {
            let n = plan.trashedDuplicateCount
            parts.append("\(n) duplicate folder\(n == 1 ? "" : "s") moved to Trash")
        }
        if plan.alreadyOrganizedCount > 0 {
            parts.append("\(plan.alreadyOrganizedCount) already in ~/.agents/skills")
        }
        if plan.externalCount > 0 {
            parts.append("\(plan.externalCount) external folder\(plan.externalCount == 1 ? "" : "s") left in place")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct OrganizeConflictRow: View {
    @Environment(AppModel.self) private var model
    let conflict: OrganizeConflict
    let selectedPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(conflict.name).fontWeight(.medium)
                Text(conflict.allIdentical ? "Identical copies" : "Different versions")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((conflict.allIdentical ? Color.green : Color.orange).opacity(0.2), in: Capsule())
                    .foregroundStyle(conflict.allIdentical ? .green : .orange)
                Spacer()
                Picker("", selection: Binding(
                    get: { selectedPath ?? "" },
                    set: { model.setOrganizeResolution(name: conflict.name, path: $0.isEmpty ? nil : $0) }
                )) {
                    Text("Skip").tag("")
                    ForEach(conflict.candidates) { candidate in
                        Text(optionLabel(candidate)).tag(candidate.path)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 320)
            }
            if !conflict.allIdentical {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(conflict.candidates) { candidate in
                        HStack(spacing: 8) {
                            Text(model.layout.display(candidate.path))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Text("\(candidate.fileCount) file\(candidate.fileCount == 1 ? "" : "s") · \(candidate.modified.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Button("Open") { model.openSkillFile(candidate.entry) }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            Button("Reveal") { model.reveal(candidate.entry) }
                                .buttonStyle(.borderless)
                                .font(.caption)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background((conflict.allIdentical ? Color.green : Color.orange).opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    private func optionLabel(_ candidate: OrganizeConflictCandidate) -> String {
        let dir = model.layout.display((candidate.path as NSString).deletingLastPathComponent)
        let newest = !conflict.allIdentical && conflict.candidates.first?.path == candidate.path ? " · newest" : ""
        return "Keep \(dir)\(newest) (trash \(conflict.candidates.count - 1))"
    }
}

private struct OrganizeActionRow: View {
    @Environment(AppModel.self) private var model
    let item: OrganizeItem

    var body: some View {
        switch item.action {
        case .move(let source, let destination, let replaceWithLink, let duplicates, let retargetLinks):
            let linksCreated = (replaceWithLink ? 1 : 0) + duplicates.filter(\.replaceWithLink).count
            let details = [
                duplicates.isEmpty ? nil : "trashes \(duplicates.count) duplicate\(duplicates.count == 1 ? "" : "s")",
                linksCreated == 0 ? nil : "creates \(linksCreated) link\(linksCreated == 1 ? "" : "s")",
                retargetLinks.isEmpty ? nil : "retargets \(retargetLinks.count) existing link\(retargetLinks.count == 1 ? "" : "s")",
            ].compactMap { $0 }.joined(separator: " · ")
            row(title: item.entry.name, pathLine: "\(model.layout.display(source.path)) → \(model.layout.display(destination))", details: details)
        case .deduplicate(let keeper, let duplicates, let retargetLinks):
            let linksCreated = duplicates.filter(\.replaceWithLink).count
            let details = [
                "trashes \(duplicates.count) duplicate\(duplicates.count == 1 ? "" : "s")",
                linksCreated == 0 ? nil : "creates \(linksCreated) link\(linksCreated == 1 ? "" : "s")",
                retargetLinks.isEmpty ? nil : "retargets \(retargetLinks.count) existing link\(retargetLinks.count == 1 ? "" : "s")",
            ].compactMap { $0 }.joined(separator: " · ")
            row(title: item.entry.name, pathLine: "Keep \(model.layout.display(keeper.path))", details: details)
        case .skip:
            EmptyView()
        }
    }

    private func row(title: String, pathLine: String, details: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
            Text(pathLine)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            if !details.isEmpty {
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
    }
}
