import SkillShelfCore
import SwiftUI

struct DuplicateReview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var removal: SkillEntry?
    @State private var query = ""

    private var scope: String {
        if case .harness(let harness) = model.sidebar { return harness.displayName }
        return "Shareable"
    }

    var body: some View {
        @Bindable var model = model
        let sharedCount = model.duplicateGroups.count { $0.sameTarget }
        let matchingCount = model.duplicateGroups.count { $0.matchingContent }
        let conflicts = model.duplicateGroups.count - sharedCount - matchingCount
        let groups = model.duplicateGroups.filter {
            (model.showSharedFolders || !$0.sameTarget)
                && (model.showMatchingCopies || !$0.matchingContent)
                && (query.isEmpty || $0.id.localizedCaseInsensitiveContains(query))
        }
        let selected = groups.first { $0.id == model.focusedDuplicate } ?? groups.first
        let warnings = model.warnings
        VStack(spacing: 0) {
            HStack {
                Text("Duplicates in \(scope)").font(.title3.bold())
                Spacer()
                Text("\(warnings.count) open · \(conflicts - warnings.count) reviewed")
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    TextField("Filter skills", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .padding(10)
                    List(selection: Binding(
                        get: { selected?.id },
                        set: { if let id = $0 { model.focusedDuplicate = id } }
                    )) {
                        ForEach(groups) { group in
                            let reviewed = model.reviewedKeys.contains(group.reviewKey)
                            HStack {
                                if group.sameTarget {
                                    Image(systemName: "link").foregroundStyle(.secondary)
                                } else if group.matchingContent {
                                    Image(systemName: "checkmark.seal").foregroundStyle(.green)
                                } else {
                                    Image(systemName: reviewed ? "checkmark.circle" : "exclamationmark.triangle.fill")
                                        .foregroundStyle(reviewed ? Color.secondary : Color.orange)
                                }
                                Text(group.id).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(group.entries.count, format: .number).foregroundStyle(.secondary)
                            }
                            .help(group.id)
                            .tag(group.id)
                        }
                    }
                    .listStyle(.sidebar)
                    .onChange(of: selected?.id, initial: true) { _, id in model.focusedDuplicate = id }
                }
                .frame(width: 252)
                Divider()
                if let selected {
                    ScrollView {
                        details(selected)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(20)
                    }
                    .id(selected.id)
                } else if query.isEmpty && conflicts == 0 {
                    ContentUnavailableView("No conflicts", systemImage: "checkmark.circle",
                        description: Text("All paths point to the same folder or have matching contents."))
                } else {
                    ContentUnavailableView(query.isEmpty ? "No duplicates" : "No matches", systemImage: "doc.on.doc")
                }
            }
            Divider()
            HStack {
                if matchingCount > 0 {
                    Toggle("Matching copies (\(matchingCount))", isOn: $model.showMatchingCopies)
                        .toggleStyle(.checkbox)
                        .help("Show separate folders with matching instructions and supporting files.")
                }
                if sharedCount > 0 {
                    Toggle("Shared folders (\(sharedCount))", isOn: $model.showSharedFolders)
                        .toggleStyle(.checkbox)
                        .help("These paths point to the same folder and don’t need review.")
                }
                Spacer()
                if model.isScanning || model.isWorking { ProgressView().controlSize(.small) }
                Button("Move all duplicates…") {
                    model.pendingBulkMove = true
                    dismiss()
                }
                .help("Review moves across all harnesses, including skills outside this list")
                .disabled(!model.canMutate || model.isScanning)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
        }
        .frame(width: 800, height: 520)
        .interactiveDismissDisabled(model.isWorking)
        .alert("Move this link to Trash?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { entry in
            Button("Cancel", role: .cancel) {}
            Button("Move Link to Trash", role: .destructive) {
                Task { await model.removeRedundantLink(entry) }
            }
        } message: { entry in
            Text("\(model.layout.display(entry.entryPath))\n\nThe original folder stays. Each affected harness has another path to it.")
        }
        .alert("Couldn’t remove link", isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }
        )) { Button("OK") { model.errorMessage = nil } } message: { Text(model.errorMessage ?? "") }
    }

    private func details(_ group: DuplicateGroup) -> some View {
        let reviewed = model.reviewedKeys.contains(group.reviewKey)
        let canMove = !group.organizeEntries(layout: model.layout).isEmpty
        return VStack(alignment: .leading, spacing: 14) {
            Text(group.id).font(.title2.weight(.semibold)).textSelection(.enabled)
            if group.sameTarget, let folder = group.entries.first?.resolvedPath {
                Label("Same folder, multiple paths", systemImage: "link").font(.headline)
                Text(model.layout.display(folder)).textSelection(.enabled).foregroundStyle(.secondary)
                Text("These paths share one copy. Keep links needed by other harnesses.").fixedSize(horizontal: false, vertical: true)
            } else if group.matchingContent {
                Label("Matching copies", systemImage: "checkmark.seal").font(.headline)
                Text("These folders contain the same instructions and supporting files. If they differ on a future scan, SkillShelf will flag them again.")
                if group.entries.contains(where: { $0.root.plugin != nil }) {
                    Text("Plugin copies stay in place and update independently.").foregroundStyle(.secondary)
                }
            } else {
                Label("Same name, different locations", systemImage: "doc.on.doc").font(.headline)
                if let plugin = group.entries.compactMap({ $0.root.plugin }).first {
                    Text("The \(plugin.id) plugin provides a separate copy. Manage it in \(plugin.owner.displayName) settings. Removing a local link won’t remove the plugin copy.")
                } else if canMove {
                    Text("Compare copies and choose which to keep before making changes.")
                } else {
                    Text("Inspect each location in Finder. Some paths can’t be merged automatically.")
                }
            }
            if canMove {
                Text("Keep one editable copy in ~/.agents/skills and use symlinks at the original locations. Review the changes before moving.")
            }
            if group.isConflict {
                Text("Marking reviewed clears this warning in \(scope) only. Files and links stay in place.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if group.isConflict {
                    Button(reviewed ? "Restore warning" : "Mark reviewed") {
                        model.setReviewed([group], reviewed: !reviewed)
                    }
                }
                if canMove {
                    Button("Move to ~/.agents/skills and link back…") {
                        model.pendingComparison = group.reviewKey
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .disabled(!model.canMutate || model.isScanning)
            ForEach(group.entries) { entry in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(model.layout.display(entry.entryPath)).textSelection(.enabled)
                        Spacer()
                        Button { model.reveal(entry) } label: { Image(systemName: "folder") }
                            .help("Reveal in Finder")
                            .accessibilityLabel("Reveal in Finder")
                    }
                    if entry.isSymlink && !group.sameTarget {
                        Text(entry.resolvedPath.map(model.layout.display) ?? "Missing target")
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    FlowChips(items: model.snapshot.seenBy(entry))
                    if group.removableLinks.contains(entry) {
                        Button("Remove redundant link…") { removal = entry }
                            .disabled(!model.canMutate || model.isScanning)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}
