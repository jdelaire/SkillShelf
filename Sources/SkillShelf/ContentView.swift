import SkillShelfCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        @Bindable var updates = model.updates
        NavigationSplitView {
            List(selection: $model.sidebar) {
                Label("All locations", systemImage: "folder")
                    .badge(model.hasLoadedSnapshot ? model.snapshot.entries.count : 0)
                    .tag(SidebarItem.all)
                Label("Shareable", systemImage: "square.and.arrow.up.on.square")
                    .badge(model.hasLoadedSnapshot ? model.snapshot.shareableRows().count : 0)
                    .tag(SidebarItem.shareable)
                Label("Updates", systemImage: "arrow.down.circle")
                    .badge(model.updates.availableCount)
                    .tag(SidebarItem.updates)
                Label("Installations", systemImage: "square.grid.2x2")
                    .badge(model.hasLoadedSnapshot ? model.installedHarnessCount : 0)
                    .tag(SidebarItem.installations)
                Section("Harnesses") {
                    if model.hasLoadedSnapshot {
                        ForEach(model.snapshot.harnesses) { harness in
                            HarnessSidebarRow(harness: harness)
                        }
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Scanning…").foregroundStyle(.secondary)
                        }
                        .selectionDisabled()
                    }
                }
                PromptSidebarSection()
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } content: {
            Group {
                if case .prompts(let harness) = model.sidebar {
                    PromptPartList(harness: harness)
                } else if model.sidebar == .updates {
                    SkillUpdatesTable()
                } else if model.sidebar == .installations {
                    HarnessInstallationsTable()
                } else {
                    SkillTable()
                }
            }
            .navigationSplitViewColumnWidth(min: 420, ideal: 560)
        } detail: {
            if case .prompts(let harness) = model.sidebar {
                if let id = model.prompts.selection, let part = model.prompts.part(id: id), part.harness == harness {
                    PromptTextView(part: part)
                } else {
                    ContentUnavailableView("No prompt selected", systemImage: "text.alignleft")
                }
            } else if model.sidebar == .updates {
                SkillUpdateDetail()
            } else if model.sidebar == .installations {
                if let harness = model.installationSelection {
                    HarnessInstallationDetail(harness: harness)
                } else {
                    ContentUnavailableView("No harness selected", systemImage: "square.grid.2x2")
                }
            } else if model.selectedRows.count > 1 {
                MultiSkillDetail(rows: model.selectedRows)
            } else if let row = model.selectedRow {
                SkillDetail(row: row)
            } else if case .harness(let harness) = model.sidebar, model.hasLoadedSnapshot {
                HarnessInstallationDetail(harness: harness)
            } else {
                ContentUnavailableView("No skill selected", systemImage: "sparkles")
            }
        }
        .toolbar {
            ToolbarItem(placement: .status) {
                ScanStatusIndicator()
            }
            ToolbarItemGroup {
                if model.sidebar != .updates {
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .help("Refresh (⌘R)")
                    .disabled(model.isScanning)
                }
                if case .prompts = model.sidebar {
                    SearchField(text: $model.search, prompt: "Search prompts")
                        .frame(width: 220)
                } else if model.sidebar == .updates {
                    SearchField(text: $updates.query, prompt: "Search skills or sources")
                        .frame(width: 220)
                } else if model.sidebar == .installations {
                    SearchField(text: $model.search, prompt: "Search harnesses")
                        .frame(width: 220)
                } else {
                    if model.sidebar == .all {
                        Button { model.reviewingBulkMove = true } label: {
                            Label("Move all duplicates…", systemImage: "square.stack.3d.up")
                        }
                        .help("Review duplicate skills across all harnesses and move them to ~/.agents/skills")
                        .disabled(!model.canMutate || model.isScanning)
                    }
                    if !model.duplicateGroups.isEmpty {
                        Button { model.reviewDuplicates() } label: {
                            let count = model.warnings.count
                            HStack(spacing: 4) {
                                Image(systemName: count == 0 ? "checkmark.circle" : "exclamationmark.triangle")
                                if count > 0 { Text(count, format: .number).monospacedDigit() }
                            }
                            .accessibilityLabel("Review duplicates")
                        }
                        .help("Review duplicates (\(model.warnings.count) warnings)")
                    }
                    SkillActions(entries: model.selectedEntries)
                    Button {
                        model.requestOrganize()
                    } label: {
                        Label("Organize into ~/.agents/skills", systemImage: "tray.and.arrow.down")
                    }
                    .help(model.hasCompletedFullScan ? "Organize shareable skills into ~/.agents/skills" : AppModel.waitingForScanHelp)
                    .disabled(!model.canMutate)
                    SearchField(text: $model.search, prompt: "Search skills")
                        .frame(width: 220)
                }
            }
        }
        .onChange(of: model.isScanning) { _, scanning in
            if !scanning { Task { await model.updates.inventoryChanged(model) } }
        }
        .task(id: model.hasCompletedFullScan) {
            guard model.hasCompletedFullScan else { return }
            await model.updates.schedule(model)
        }
        .sheet(isPresented: $model.reviewingDuplicates, onDismiss: model.compareDuplicates) {
            DuplicateReview()
        }
        .sheet(item: $updates.review) { SkillUpdateReviewSheet(review: $0) }
        .sheet(isPresented: $updates.showingBackups) { SkillBackupsSheet() }
        .sheet(isPresented: $model.reviewingBulkMove) { BulkMoveSheet() }
        .sheet(item: $model.deleteRequest) { DeleteSheet(request: $0) }
        .sheet(item: $model.pushRequest) { PushSheet(request: $0) }
        .sheet(item: $model.organizeRequest) { OrganizeSheet(request: $0) }
        .alert("Something went wrong", isPresented: Binding(
            get: { !model.reviewingDuplicates && !model.reviewingBulkMove && model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

extension AppModel {
    static let waitingForScanHelp = "Waiting for plugin scan to finish"
}

struct HarnessSidebarRow: View {
    @Environment(AppModel.self) private var model
    let harness: HarnessID

    var body: some View {
        if let count = model.count(for: harness) {
            label
                .badge(count)
                .tag(SidebarItem.harness(harness))
        } else {
            HStack {
                label
                Spacer(minLength: 4)
                ProgressView().controlSize(.mini)
            }
            .help("Checking \(harness.displayName) skills…")
            .tag(SidebarItem.harness(harness))
        }
    }

    private var label: some View {
        Label { Text(harness.displayName) } icon: { HarnessIcon(harness: harness) }
    }
}

struct ScanStatusIndicator: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            if status != nil {
                ProgressView().controlSize(.small)
            } else {
                Color.clear.frame(width: 16, height: 16)
            }
            Text(status ?? "Refreshing…")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .opacity(status == nil ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: status)
        .accessibilityHidden(status == nil)
    }

    private var status: String? {
        if !model.hasLoadedSnapshot { return "Loading…" }
        if model.snapshot.isPartial { return "Checking plugins…" }
        if model.isScanning { return "Refreshing…" }
        return nil
    }
}

struct LoadingStateView: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SkillTableItem: Identifiable {
    let row: HarnessRow?
    let children: [SkillTableItem]?
    let name: String
    let nameSort: String
    let locationDisplay: String
    let locationSort: String
    let kindSort: String
    let sourceDisplay: String
    let sourceSort: String
    let harnessCount: Int

    var id: String { row?.id ?? "provider:\(name)" }

    static func grouped(_ items: [Self]) -> [Self] {
        let groups = Dictionary(grouping: items) { $0.row?.entry.provider }
        var roots = groups[nil] ?? []
        for (provider, skills) in groups {
            guard let provider, let first = skills.first else { continue }
            guard skills.count > 1 else {
                roots.append(first)
                continue
            }
            roots.append(Self(
                row: nil, children: skills, name: provider, nameSort: provider.localizedLowercase,
                locationDisplay: "", locationSort: first.locationSort,
                kindSort: first.kindSort, sourceDisplay: "", sourceSort: first.sourceSort,
                harnessCount: first.harnessCount
            ))
        }
        return roots
    }
}

struct SkillTable: View {
    @Environment(AppModel.self) private var model
    @State private var locationSortOrder = [KeyPathComparator(\SkillTableItem.nameSort)]
    @State private var shareableSortOrder = [KeyPathComparator(\SkillTableItem.nameSort)]

    var body: some View {
        VStack(spacing: 0) {
            if !model.hasLoadedSnapshot {
                LoadingStateView(title: "Loading skills…", subtitle: "Scanning local skill folders.")
            } else if case .harness(let harness) = model.sidebar, model.snapshot.pendingVisibility.contains(harness) {
                LoadingStateView(title: "Checking \(harness.displayName) skills…", subtitle: "Waiting for the harness to report visible skills.")
            } else if model.sidebar == .shareable {
                shareableTable
            } else {
                table
            }
            if let note = statusLine {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.bar)
            }
        }
    }

    private func sortedItems(using order: [KeyPathComparator<SkillTableItem>], includeCoverage: Bool) -> [SkillTableItem] {
        let items = model.rows.map { row in
            let location = model.layout.display(row.entry.root.path)
            let sourceDir = row.entry.resolvedPath.map { ($0 as NSString).deletingLastPathComponent } ?? row.entry.root.path
            let source = model.layout.display(sourceDir)
            let coverage = includeCoverage ? model.snapshot.sharedHarnesses(for: row.entry).filter { !$0.1 }.count : 0
            return SkillTableItem(
                row: row,
                children: nil,
                name: row.entry.name,
                nameSort: row.entry.name.localizedLowercase,
                locationDisplay: location,
                locationSort: location.localizedLowercase,
                kindSort: KindBadge.label(for: row).localizedLowercase,
                sourceDisplay: source,
                sourceSort: source.localizedLowercase,
                harnessCount: coverage
            )
        }
        let comparators = order + [KeyPathComparator(\SkillTableItem.nameSort)]
        let sorted = items.sorted(using: comparators)
        guard model.search.trimmingCharacters(in: .whitespaces).isEmpty else { return sorted }
        return SkillTableItem.grouped(sorted).sorted(using: comparators)
    }

    private func nameCell(_ item: SkillTableItem, shareable: Bool) -> some View {
        HStack(spacing: 6) {
            if let children = item.children {
                Image(systemName: "folder.fill")
                    .foregroundStyle(Color.accentColor)
                Text(item.name).fontWeight(.medium)
                Text(children.count, format: .number)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if let row = item.row {
                Text(item.name)
                if !shareable, let reason = row.entry.lockReason {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(reason)
                }
                if model.warningEntryIDs.contains(row.id) {
                    Button { model.reviewDuplicates(for: row.entry) } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Review duplicates for \(item.name)")
                    .help("Review duplicate locations for \(item.name)")
                }
            }
        }
    }

    private var skillSelection: Binding<Set<String>> {
        Binding(
            get: { model.selection },
            set: { ids in model.selection = ids.filter { !$0.hasPrefix("provider:") } }
        )
    }

    private var shareableTable: some View {
        Table(sortedItems(using: shareableSortOrder, includeCoverage: true), children: \.children, selection: skillSelection, sortOrder: $shareableSortOrder) {
            TableColumn("Name", value: \.nameSort) { item in
                nameCell(item, shareable: true)
            }
            TableColumn("Source", value: \.sourceSort) { item in
                Text(item.sourceDisplay)
                    .foregroundStyle(.secondary)
                    .help(item.row?.entry.resolvedPath ?? item.row?.entry.entryPath ?? "")
            }
            TableColumn("Harnesses", value: \.harnessCount) { item in
                if item.row != nil { SharedCoverageBadge(nativeCount: item.harnessCount) }
            }
            .width(min: 90, ideal: 110)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .contextMenu(forSelectionType: String.self) { ids in
            let entries = resolvedEntries(for: ids)
            if !entries.isEmpty {
                SkillMenuItems(entries: entries)
            }
        }
    }

    private func resolvedEntries(for ids: Set<String>) -> [SkillEntry] {
        guard !ids.isEmpty else { return [] }
        let matchingRows = model.rows.filter { ids.contains($0.id) }
        var seen = Set<String>()
        var result: [SkillEntry] = []
        for row in matchingRows where seen.insert(row.entry.id).inserted {
            result.append(row.entry)
        }
        if result.isEmpty {
            for id in ids {
                if let entry = model.snapshot.entry(id: id), seen.insert(entry.id).inserted {
                    result.append(entry)
                }
            }
        }
        return result
    }

    private var table: some View {
        Table(sortedItems(using: locationSortOrder, includeCoverage: false), children: \.children, selection: skillSelection, sortOrder: $locationSortOrder) {
            TableColumn("Name", value: \.nameSort) { item in
                nameCell(item, shareable: false)
            }
            TableColumn("Location", value: \.locationSort) { item in
                Text(item.locationDisplay)
                    .foregroundStyle(.secondary)
                    .help(item.row?.entry.entryPath ?? "")
            }
            TableColumn("Kind", value: \.kindSort) { item in
                if let row = item.row { KindBadge(row: row) }
            }
            .width(min: 90, ideal: 110)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .contextMenu(forSelectionType: String.self) { ids in
            let entries = resolvedEntries(for: ids)
            if !entries.isEmpty {
                SkillMenuItems(entries: entries)
            }
        }
    }

    private var statusLine: String? {
        let parts = [model.message] + model.snapshot.notes.map(Optional.some)
        let text = parts.compactMap { $0 }.joined(separator: "  ·  ")
        return text.isEmpty ? nil : text
    }
}

struct SharedCoverageBadge: View {
    @Environment(AppModel.self) private var model
    let nativeCount: Int

    var body: some View {
        Text(label)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color)
    }

    private var total: Int {
        model.snapshot.harnesses.count
    }

    private var label: String {
        if model.snapshot.isPartial { return "Checking…" }
        if total > 0 && nativeCount == total { return "All \(total)" }
        return "\(nativeCount) / \(total)"
    }

    private var color: Color {
        if model.snapshot.isPartial { return .secondary }
        if total > 0 && nativeCount == total { return .green }
        return .blue
    }
}

struct KindBadge: View {
    let row: HarnessRow

    var body: some View {
        Text(Self.label(for: row))
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color)
    }

    static func label(for row: HarnessRow) -> String {
        let entry = row.entry
        if entry.isBroken { return "Broken link" }
        if row.thirdParty { return "Third-party" }
        switch entry.protection {
        case .builtIn: return "Built-in"
        case .managed: return "Managed"
        case .plugin: return "Plugin"
        case .none: return entry.isSymlink ? "Link" : "Folder"
        }
    }

    private var color: Color {
        let entry = row.entry
        if entry.isBroken { return .red }
        if row.thirdParty { return .secondary }
        switch entry.protection {
        case .builtIn, .managed: return .secondary
        case .plugin: return .purple
        case .none: return entry.isSymlink ? .blue : .green
        }
    }
}

struct SkillActions: View {
    @Environment(AppModel.self) private var model
    let entries: [SkillEntry]

    private var hasDeletable: Bool {
        entries.contains(where: \.isDeletable)
    }

    private var hasOrganizable: Bool {
        entries.contains { $0.root.kind == .user && $0.protection == .none && !$0.isBroken }
    }

    private var openableEntries: [SkillEntry] {
        entries.filter { !$0.isBroken }
    }

    private var singleLockReason: String? {
        entries.count == 1 ? entries.first?.lockReason : nil
    }

    var body: some View {
        Button {
            model.requestPush(entries)
        } label: {
            Label(
                entries.count > 1 ? "Push \(entries.count) skills to all harnesses" : "Push to all harnesses",
                systemImage: "square.and.arrow.up.on.square"
            )
        }
        .help(model.hasCompletedFullScan ? (entries.count > 1 ? "Push \(entries.count) skills to all harnesses" : "Push to all harnesses") : AppModel.waitingForScanHelp)
        .disabled(entries.isEmpty || !model.canMutate)
        Button {
            model.requestDelete(entries)
        } label: {
            Label(entries.count > 1 ? "Delete \(entries.count) skills" : "Delete", systemImage: "trash")
        }
        .help(model.hasCompletedFullScan ? singleLockReason ?? (entries.count > 1 ? "Delete \(entries.count) skills (⌘⌫)" : "Delete (⌘⌫)") : AppModel.waitingForScanHelp)
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(entries.isEmpty || !hasDeletable || !model.canMutate)
        Menu {
            if !entries.isEmpty {
                if hasOrganizable {
                    Button(entries.count > 1 ? "Move \(entries.count) skills to ~/.agents/skills…" : "Move to ~/.agents/skills…") {
                        model.requestOrganize(entries: entries)
                    }
                    .disabled(!model.canMutate)
                    Divider()
                }
                Button(entries.count > 1 ? "Reveal \(entries.count) in Finder" : "Reveal in Finder") {
                    model.reveal(entries)
                }
                if openableEntries.count <= 10 {
                    Button(openableEntries.count > 1 ? "Open \(openableEntries.count) SKILL.md Files" : "Open SKILL.md") {
                        model.openSkillFiles(openableEntries)
                    }
                    .disabled(openableEntries.isEmpty)
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .help("More")
        .disabled(entries.isEmpty)
    }
}

struct SkillMenuItems: View {
    @Environment(AppModel.self) private var model
    let entries: [SkillEntry]

    private var countLabel: String {
        entries.count > 1 ? "\(entries.count) Skills" : ""
    }

    private var hasOrganizable: Bool {
        entries.contains { $0.root.kind == .user && $0.protection == .none && !$0.isBroken }
    }

    private var hasDeletable: Bool {
        entries.contains(where: \.isDeletable)
    }

    private var openableEntries: [SkillEntry] {
        entries.filter { !$0.isBroken }
    }

    var body: some View {
        Button(entries.count > 1 ? "Push \(countLabel) to All Harnesses" : "Push to All Harnesses") {
            model.requestPush(entries)
        }
        .help(model.hasCompletedFullScan ? "" : AppModel.waitingForScanHelp)
        .disabled(!model.canMutate)
        if hasOrganizable {
            Button(entries.count > 1 ? "Move \(countLabel) to ~/.agents/skills…" : "Move to ~/.agents/skills…") {
                model.requestOrganize(entries: entries)
            }
            .help(model.hasCompletedFullScan ? "" : AppModel.waitingForScanHelp)
            .disabled(!model.canMutate)
        }
        Button(entries.count > 1 ? "Delete \(countLabel)…" : "Delete…", role: .destructive) {
            model.requestDelete(entries)
        }
        .help(model.hasCompletedFullScan ? (entries.count == 1 ? entries.first?.lockReason ?? "" : "") : AppModel.waitingForScanHelp)
        .disabled(!hasDeletable || !model.canMutate)
        Divider()
        Button(entries.count > 1 ? "Reveal \(entries.count) in Finder" : "Reveal in Finder") {
            model.reveal(entries)
        }
        if openableEntries.count <= 10 {
            Button(openableEntries.count > 1 ? "Open \(openableEntries.count) SKILL.md Files" : "Open SKILL.md") {
                model.openSkillFiles(openableEntries)
            }
            .disabled(openableEntries.isEmpty)
        }
    }
}
