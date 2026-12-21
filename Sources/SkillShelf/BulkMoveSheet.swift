import SkillShelfCore
import SwiftUI

struct BulkMoveSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var plan: OrganizePlan?
    @State private var choices: [String: String?] = [:]
    @State private var excluded: Set<String> = []
    @State private var ready: PreviewID?

    private struct PreviewID: Equatable {
        let generation: Int
        let choices: [String: String?]
    }

    var body: some View {
        let id = PreviewID(generation: model.snapshot.generation, choices: choices)
        let loading = id != ready || model.isScanning
        VStack(alignment: .leading, spacing: 14) {
            Text("Move duplicates across all harnesses").font(.title2.weight(.semibold))
            Text("Keep one copy per skill in ~/.agents/skills. Original paths become symlinks. Plugin copies stay in place.")
                .foregroundStyle(.secondary)
            if let plan {
                preview(plan, loading: loading)
            } else {
                ProgressView("Comparing skill folders…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if loading || model.isWorking { ProgressView().controlSize(.small) }
                if let plan {
                    let selected = plan.excludingMoves(excluded)
                    let count = selected.moves.count
                    let trash = selected.trashedDuplicateCount
                    Text("\(count) selected · \(trash) to Trash")
                        .foregroundStyle(trash > 0 ? Color.orange : Color.secondary)
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(count == 1 ? "Move 1 skill" : "Move \(count) skills") {
                        Task { await model.organize(selected) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(count == 0 || loading || !model.canMutate)
                } else {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 740, height: 550)
        .disabled(model.isWorking)
        .interactiveDismissDisabled(model.isWorking)
        .task(id: id) {
            let result = await Self.build(snapshot: model.snapshot, layout: model.layout, choices: id.choices)
            guard !Task.isCancelled else { return }
            plan = result
            ready = id
        }
        .alert("Couldn’t finish moving skills", isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }
        )) { Button("OK") { model.errorMessage = nil } } message: { Text(model.errorMessage ?? "") }
    }

    @concurrent
    private static func build(snapshot: Snapshot, layout: SkillShelfCore.Layout, choices: [String: String?]) async -> OrganizePlan {
        OrganizePlanner.bulkDuplicates(in: snapshot, layout: layout, resolutions: choices)
    }

    @ViewBuilder
    private func preview(_ plan: OrganizePlan, loading: Bool) -> some View {
        if plan.items.isEmpty && plan.conflicts.isEmpty {
            ContentUnavailableView("No duplicates to move", systemImage: "checkmark.circle",
                description: Text("Skills already shared through ~/.agents/skills and protected copies stay in place."))
        } else {
            if !plan.conflicts.isEmpty {
                Text("Choose a version to keep or skip the skill. Other editable copies of selected skills go to the Trash.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(plan.conflicts) { conflict in
                        OrganizeConflictRow(conflict: conflict, selectedPath: plan.selectedResolutions[conflict.name]) { path in
                            choices.updateValue(path, forKey: conflict.name)
                        }
                    }
                    if !plan.moves.isEmpty {
                        HStack {
                            Text("Planned changes").font(.headline)
                            Spacer()
                            Button("Select all") { excluded.removeAll() }
                            Button("Deselect all") { excluded = Set(plan.moves.map(\.entry.folderName)) }
                        }
                        ForEach(plan.moves) { item in
                            HStack {
                                Toggle("Move \(item.entry.name)", isOn: Binding(
                                    get: { !excluded.contains(item.entry.folderName) },
                                    set: { if $0 { excluded.remove(item.entry.folderName) } else { excluded.insert(item.entry.folderName) } }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                OrganizeActionRow(item: item)
                                    .opacity(excluded.contains(item.entry.folderName) ? 0.55 : 1)
                            }
                        }
                    }
                    if !plan.skipped.isEmpty {
                        Text("Skipped").font(.headline)
                        ForEach(plan.skipped) { item in
                            if case .skip(let reason) = item.action {
                                Text("\(item.entry.name) · \(reason)").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.trailing, 8)
            }
            .disabled(loading)
        }
    }
}
