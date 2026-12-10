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
