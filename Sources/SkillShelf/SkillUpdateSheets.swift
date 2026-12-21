import SkillShelfCore
import SwiftUI

struct UpdateReview: Identifiable {
    let id = UUID()
    let rows: [SkillUpdate]
}

struct SkillUpdateReviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let review: UpdateReview
    @State private var selected: Set<String>
    @State private var progress: String?
    @State private var results: [String: String] = [:]
    @State private var finished = false

    init(review: UpdateReview) {
        self.review = review
        _selected = State(initialValue: review.rows.count == 1 ? Set(review.rows.map(\.id)) : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(finished ? "Update results" : "Choose skills to update").font(.title2.bold())
            Text("SkillShelf backs up each skill before replacing it in ~/.agents/skills. All linked locations will use the new files.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !finished && review.rows.count > 1 {
                HStack {
                    Text("\(selected.count) of \(review.rows.count) selected").foregroundStyle(.secondary)
                    Spacer()
                    Button("Select all") { selected = Set(review.rows.map(\.id)) }
                    Button("Clear") { selected.removeAll() }
                }.disabled(progress != nil)
            }
            List(review.rows) { row in
                HStack {
                    if !finished {
                        Toggle(row.name, isOn: Binding(get: { selected.contains(row.id) }, set: { value in
                            if value { selected.insert(row.id) } else { selected.remove(row.id) }
                        }))
                        .toggleStyle(.checkbox).labelsHidden().disabled(progress != nil)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name).fontWeight(.medium)
                        Text(row.source ?? row.id).font(.callout).foregroundStyle(.secondary)
                        if let failure = results[row.id] {
                            Text(failure).foregroundStyle(.orange).textSelection(.enabled)
                        } else if finished {
                            Text(selected.contains(row.id) ? "Updated and backed up" : "Skipped").foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    RevisionChange(from: row.installedRevision ?? "", to: row.latestRevision ?? "")
                }.padding(.vertical, 5)
            }.listStyle(.bordered)
            HStack {
                if let progress {
                    ProgressView().controlSize(.small)
                    Text(progress).lineLimit(1)
                } else if finished {
                    Text("Updated \(selected.count - results.count) of \(selected.count)").foregroundStyle(.secondary)
                } else {
                    Label("Local edits block replacement.", systemImage: "shield").foregroundStyle(.secondary)
                }
                Spacer()
                Button(finished ? "Done" : "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(progress != nil)
                if !finished {
                    Button(selected.count == 1 ? "Update 1 skill" : "Update \(selected.count) skills") {
                        Task { await apply() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty || progress != nil || model.updates.checking || !model.canMutate || model.isScanning)
                }
            }
        }
        .padding(20)
        .frame(width: 610, height: min(520, 265 + CGFloat(review.rows.count) * 68))
        .interactiveDismissDisabled(progress != nil)
    }

    private func apply() async {
        guard progress == nil, model.canMutate, !model.isScanning, !model.updates.checking else { return }
        model.isWorking = true
        let installer = SkillInstaller(layout: model.layout)
        let rows = review.rows.filter { selected.contains($0.id) }
        for (index, row) in rows.enumerated() {
            progress = "Updating \(index + 1) of \(rows.count) · \(row.name)"
            guard model.updates.rows.contains(row), model.updates.canInstall(row, layout: model.layout) else {
                results[row.id] = "The check result changed. Review this skill again."
                continue
            }
            do { try await installer.install(row) }
            catch { results[row.id] = error.localizedDescription }
        }
        progress = "Refreshing skills…"
        model.isWorking = false
        await model.updates.check(model, invalidating: selected.subtracting(results.keys))
        progress = nil
        finished = true
    }
}

private struct RevisionChange: View {
    let from: String
    let to: String

    var body: some View {
        HStack(spacing: 6) {
            Text(from.prefix(8))
            Image(systemName: "arrow.right")
            Text(to.prefix(8))
        }
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(.secondary)
        .help("\(from) → \(to)")
    }
}

struct SkillBackupsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var backups: [SkillBackup]?
    @State private var pending: SkillBackup?
    @State private var restoring = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Skill backups").font(.title2.bold())
            Text("Roll back one version at a time. SkillShelf checks for local changes before restoring the files and installation record.")
                .foregroundStyle(.secondary)
            if let backups {
                if backups.isEmpty {
                    ContentUnavailableView("No backups yet", systemImage: "clock.arrow.circlepath",
                        description: Text("Backups appear here after you update a skill."))
                } else {
                    List(backups) { backup in
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(backup.name).fontWeight(.medium)
                                Text(backup.date.formatted()).foregroundStyle(.secondary)
                                RevisionChange(from: backup.installedRevision, to: backup.previousRevision)
                            }
                            Spacer()
                            Button("Show in Finder") { model.revealPath(backup.path) }
                            Button("Roll back…") { pending = backup }
                                .disabled(!model.canMutate || model.isScanning || model.updates.checking ||
                                    backups.first { $0.folder == backup.folder }?.id != backup.id)
                        }.padding(.vertical, 4)
                    }.listStyle(.bordered)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if restoring { ProgressView().controlSize(.small) }
                if let message { Text(message).textSelection(.enabled) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 620, height: 420)
        .disabled(restoring)
        .interactiveDismissDisabled(restoring)
        .task { backups = await SkillInstaller(layout: model.layout).backups() }
        .alert("Roll back \(pending?.name ?? "skill")?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { backup in
            Button("Cancel", role: .cancel) {}
            Button("Roll back", role: .destructive) { Task { await restore(backup) } }
        } message: { backup in
            Text("Restore the backup from \(backup.date.formatted()) in all linked locations. This uses up the backup.")
        }
    }

    private func restore(_ backup: SkillBackup) async {
        guard !restoring, model.canMutate, !model.isScanning, !model.updates.checking else { return }
        let installer = SkillInstaller(layout: model.layout)
        restoring = true
        model.isWorking = true
        message = "Restoring \(backup.name)…"
        do {
            try await installer.rollback(backup)
            message = "Restored \(backup.name)."
        } catch { message = error.localizedDescription }
        backups = await installer.backups()
        model.isWorking = false
        await model.updates.check(model, invalidating: [model.layout.agentsSkills + "/" + backup.folder])
        restoring = false
    }
}
