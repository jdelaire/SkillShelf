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
            if plan.items.isEmpty {
                Label("Everything eligible is already organized.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(plan.moves) { item in
                            if case .move(let source, let destination, let replaceWithLink, let retargetLinks) = item.action {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.entry.name).fontWeight(.medium)
                                    Text("\(model.layout.display(source.path)) → \(model.layout.display(destination))")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    let details = [
                                        replaceWithLink ? "symlink left at \(model.layout.display(source.path))" : nil,
                                        retargetLinks.isEmpty ? nil : "retargets \(retargetLinks.count) existing link\(retargetLinks.count == 1 ? "" : "s")",
                                    ].compactMap { $0 }.joined(separator: " · ")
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
                .frame(maxHeight: 320)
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
        .frame(width: 640)
    }

    private func actionTitle(_ plan: OrganizePlan) -> String {
        let count = plan.moves.count
        if count == 0 { return "Nothing to organize" }
        return "Organize \(count) skill\(count == 1 ? "" : "s")"
    }

    private func footnote(_ plan: OrganizePlan) -> String? {
        var parts: [String] = []
        if plan.alreadyOrganizedCount > 0 {
            parts.append("\(plan.alreadyOrganizedCount) already in ~/.agents/skills")
        }
        if plan.externalCount > 0 {
            parts.append("\(plan.externalCount) external folder\(plan.externalCount == 1 ? "" : "s") left in place")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
