import SkillShelfCore
import SwiftUI

struct DeleteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: DeleteRequest

    var body: some View {
        switch request.mode {
        case .single(let entry, let result):
            singleBody(entry: entry, result: result)
        case .batch(let entries, let plan):
            batchBody(entries: entries, plan: plan)
        }
    }

    private func singleBody(entry: SkillEntry, result: DeletePlanner.Result) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete \(entry.name)").font(.title3.weight(.semibold))
            switch result {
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

    private func batchBody(entries: [SkillEntry], plan: BatchDeletePlan) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete \(entries.count) skills").font(.title3.weight(.semibold))
            if plan.options.isEmpty {
                Text("None of the selected skills can be deleted.")
                    .foregroundStyle(.secondary)
                blockedSection(plan.blocked)
                HStack {
                    Spacer()
                    Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !plan.blocked.isEmpty {
                            blockedSection(plan.blocked)
                        }
                        ForEach(plan.options) { option in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(option.detail)
                                PathList(paths: option.affectedPaths.map(model.layout.display))
                                Button(role: .destructive) {
                                    Task { await model.performBatchDelete(option) }
                                } label: {
                                    Text(option.title)
                                }
                                .disabled(model.isWorking)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(maxHeight: 400)
                HStack {
                    if model.isWorking { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 600)
    }

    @ViewBuilder
    private func blockedSection(_ blocked: [BatchDeleteBlocked]) -> some View {
        if !blocked.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("\(blocked.count) locked skill\(blocked.count == 1 ? "" : "s") will be skipped", systemImage: "lock.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                ForEach(blocked) { item in
                    HStack(alignment: .top, spacing: 6) {
                        Text(item.entry.name).font(.caption.weight(.medium))
                        Text(item.reason).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct PushSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: PushRequest

    var body: some View {
        switch request.mode {
        case .single(let entry, let result):
            singleBody(entry: entry, result: result)
        case .batch(let entries, let plan):
            batchBody(entries: entries, plan: plan)
        }
    }

    private func singleBody(entry: SkillEntry, result: PushPlanner.Result) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Push \(entry.name) to all harnesses").font(.title3.weight(.semibold))
            switch result {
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

    private func batchBody(entries: [SkillEntry], plan: BatchPushPlan) -> some View {
        let totalLinks = plan.linkCount
        let summaryParts = [
            "\(plan.eligibleCount) to link",
            plan.conflictCount > 0 ? "\(plan.conflictCount) conflict\(plan.conflictCount == 1 ? "" : "s")" : nil,
            plan.blockedCount > 0 ? "\(plan.blockedCount) blocked" : nil,
        ].compactMap { $0 }.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Push \(entries.count) skills to all harnesses").font(.title3.weight(.semibold))
                Text(summaryParts)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(plan.items) { item in
                        batchPushRow(item)
                    }
                }
            }
            .frame(maxHeight: 380)
            HStack {
                if model.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(totalLinks == 0 ? "Nothing to do" : "Create \(totalLinks) link\(totalLinks == 1 ? "" : "s")") {
                    Task { await model.push(plan.allSteps) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(totalLinks == 0 || model.isWorking)
            }
        }
        .padding(20)
        .frame(width: 660)
    }

    @ViewBuilder
    private func batchPushRow(_ item: BatchPushItem) -> some View {
        switch item.result {
        case .blocked(let reason):
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.entry.name).fontWeight(.medium)
                    Spacer()
                    Text("Blocked")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
        case .steps(let steps):
            let links = steps.compactMap { step -> (HarnessID, String)? in
                guard case .link(let path, _) = step.outcome else { return nil }
                return (step.harness, path)
            }
            let conflicts = steps.compactMap { step -> (HarnessID, String)? in
                guard case .conflict(let reason) = step.outcome else { return nil }
                return (step.harness, reason)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.entry.name).fontWeight(.medium)
                    Spacer()
                    if links.isEmpty && conflicts.isEmpty {
                        Label("All harnesses", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else if !links.isEmpty {
                        Label("+\(links.count) link\(links.count == 1 ? "" : "s")", systemImage: "link.badge.plus")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.blue)
                    }
                }
                if !links.isEmpty {
                    Text(links.map { "\($0.0.displayName): \(model.layout.display($0.1))" }.joined(separator: "  ·  "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                ForEach(conflicts, id: \.0) { harness, reason in
                    Label("\(harness.displayName): \(reason)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
        }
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

    private var title: String {
        if request.duplicateKey != nil, let first = request.targetEntries?.first {
            return "Share \(first.name) through ~/.agents/skills"
        }
        guard let targets = request.targetEntries else {
            return "Organize skills into ~/.agents/skills"
        }
        if targets.count == 1, let first = targets.first {
            return "Move \(first.name) to ~/.agents/skills"
        }
        return "Move \(targets.count) skills to ~/.agents/skills"
    }

    var body: some View {
        let plan = request.plan
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold))
            if request.duplicateKey != nil {
                Text("Keep one copy in ~/.agents/skills. Original locations become symlinks to it. Plugin copies stay unchanged.")
                    .foregroundStyle(.secondary)
                if plan.conflicts.contains(where: { !$0.allIdentical }) {
                    Text("Choose which version to keep. Other editable copies will move to the Trash.")
                        .foregroundStyle(.orange)
                }
            } else {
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

struct OrganizeConflictRow: View {
    @Environment(AppModel.self) private var model
    let conflict: OrganizeConflict
    let selectedPath: String?
    var resolve: ((String?) -> Void)?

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
                    set: { value in
                        let path = value.isEmpty ? nil : value
                        if let resolve { resolve(path) }
                        else { model.setOrganizeResolution(name: conflict.name, path: path) }
                    }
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

struct OrganizeActionRow: View {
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
