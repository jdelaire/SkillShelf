import SkillShelfCore
import SwiftUI

struct SkillDetail: View {
    @Environment(AppModel.self) private var model
    let row: HarnessRow

    var body: some View {
        let entry = row.entry
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.name).font(.title2.weight(.semibold))
                    KindBadge(row: row)
                }
                if row.duplicate {
                    Button { model.reviewDuplicates(for: entry) } label: {
                        if model.reviewedEntryIDs.contains(row.id) {
                            Label("Duplicate reviewed", systemImage: "checkmark.circle")
                        } else if model.warningEntryIDs.contains(row.id) {
                            Label("Review duplicate locations…", systemImage: "exclamationmark.triangle")
                        } else if model.duplicateGroups.contains(where: { $0.matchingContent && $0.entries.contains(entry) }) {
                            Label("View matching copies…", systemImage: "checkmark.seal")
                        } else {
                            Label("View shared paths…", systemImage: "link")
                        }
                    }
                }
                if let reason = entry.lockReason {
                    Label(reason, systemImage: "lock.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !entry.description.isEmpty {
                    Text(entry.description)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    PathRow(label: "Path", value: model.layout.display(entry.entryPath))
                    if let destination = entry.linkDestination {
                        PathRow(label: "Links to", value: destination)
                    }
                    if entry.resolvedPath != entry.entryPath {
                        PathRow(label: "Folder", value: entry.resolvedPath.map(model.layout.display) ?? "Missing")
                    }
                    if case .plugin(let plugin) = entry.protection {
                        PathRow(label: "Plugin", value: plugin.id)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Seen by").font(.headline)
                    FlowChips(items: model.sidebar == .shareable ? model.snapshot.sharedHarnesses(for: entry) : model.snapshot.seenBy(entry))
                }
                if let folder = entry.resolvedPath {
                    SkillFileView(folder: folder)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MultiSkillDetail: View {
    @Environment(AppModel.self) private var model
    let rows: [HarnessRow]

    private var entries: [SkillEntry] {
        var seen = Set<String>()
        var result: [SkillEntry] = []
        for row in rows where seen.insert(row.entry.id).inserted {
            result.append(row.entry)
        }
        return result
    }

    private var hasOrganizable: Bool {
        entries.contains { $0.root.kind == .user && $0.protection == .none && !$0.isBroken }
    }

    private var hasDeletable: Bool {
        entries.contains(where: \.isDeletable)
    }

    private var lockedCount: Int {
        entries.filter { !$0.isDeletable }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(entries.count) skills selected")
                            .font(.title2.weight(.semibold))
                        if lockedCount > 0 {
                            Text("\(lockedCount) locked · \(entries.count - lockedCount) editable")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Clear selection") {
                        model.selection.removeAll()
                    }
                    .buttonStyle(.borderless)
                }

                ChipFlowLayout(spacing: 8) {
                    Button {
                        model.requestPush(entries)
                    } label: {
                        Label("Push to all harnesses", systemImage: "square.and.arrow.up.on.square")
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                    .disabled(!model.canMutate)

                    if hasOrganizable {
                        Button {
                            model.requestOrganize(entries: entries)
                        } label: {
                            Label("Organize", systemImage: "tray.and.arrow.down")
                        }
                        .fixedSize()
                        .disabled(!model.canMutate)
                    }

                    Button(role: .destructive) {
                        model.requestDelete(entries)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .fixedSize()
                    .disabled(!hasDeletable || !model.canMutate)

                    Button {
                        model.reveal(entries)
                    } label: {
                        Label("Reveal", systemImage: "folder")
                    }
                    .fixedSize()
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(rows) { row in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(row.entry.name).fontWeight(.medium)
                                    if row.entry.lockReason != nil {
                                        Image(systemName: "lock.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(model.layout.display(row.entry.resolvedPath ?? row.entry.entryPath))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            if model.sidebar == .shareable {
                                let count = model.snapshot.sharedHarnesses(for: row.entry).filter { !$0.1 }.count
                                SharedCoverageBadge(nativeCount: count)
                            } else {
                                KindBadge(row: row)
                            }
                            Button {
                                model.selection.remove(row.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove from selection")
                        }
                        .padding(10)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct PathRow: View {
    let label: String
    let value: String

    var body: some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
                .font(.callout.monospaced())
                .textSelection(.enabled)
        }
    }
}

struct FlowChips: View {
    let items: [(HarnessID, Bool)]

    var body: some View {
        if items.isEmpty {
            Text("No harness").font(.caption).foregroundStyle(.secondary)
        } else {
            ChipFlowLayout(spacing: 6) {
                ForEach(items, id: \.0) { harness, thirdParty in
                    HStack(spacing: 5) {
                        HarnessIcon(harness: harness, size: 13)
                        Text(thirdParty ? "\(harness.displayName)*" : harness.displayName)
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
                    .help(thirdParty ? "Only if third-party skills are turned on in \(harness.displayName)." : "")
                }
            }
        }
    }
}

private struct ChipFlowLayout: SwiftUI.Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
