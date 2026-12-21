import SkillShelfCore
import SwiftUI

extension SkillUpdateStatus {
    var presentation: (title: String, icon: String, color: Color) {
        switch self {
        case .updateAvailable: ("Update available", "arrow.down.circle.fill", .blue)
        case .conflict: ("Conflict", "exclamationmark.triangle.fill", .red)
        case .modified: ("Locally modified", "pencil.circle", .orange)
        case .different: ("Different", "arrow.left.arrow.right", .orange)
        case .current: ("Up to date", "checkmark.circle.fill", .green)
        case .unavailable: ("Check failed", "exclamationmark.circle", .orange)
        case .unknown: ("Unknown source", "questionmark.circle", .secondary)
        case .managed: ("Managed", "lock", .secondary)
        }
    }

    static let order: [Self] = [.updateAvailable, .conflict, .different, .modified, .unavailable, .current, .unknown, .managed]
}

@MainActor
@Observable
final class SkillUpdateState {
    private struct Report: Codable {
        let date: Date
        let rows: [SkillUpdate]
        var failures: [String: String]?
    }

    private let defaults: UserDefaults
    private var report: Report?
    private(set) var checking = false
    var review: UpdateReview?
    var showingBackups = false
    var query = ""
    var filter: SkillUpdateStatus?
    var selection: String?
    var automatic: Bool {
        didSet { defaults.set(automatic, forKey: "automaticSkillChecks") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        automatic = defaults.object(forKey: "automaticSkillChecks") as? Bool ?? true
        if let data = defaults.data(forKey: "skillUpdateReport") {
            report = try? JSONDecoder().decode(Report.self, from: data)
        }
    }

    var lastChecked: Date? { report?.date }
    var rows: [SkillUpdate] { report?.rows ?? [] }
    var failures: [String: String] { report?.failures ?? [:] }
    var availableCount: Int { rows.count { $0.status == .updateAvailable } }
    var filtered: [SkillUpdate] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter {
            (filter == nil || filter == $0.status) && (text.isEmpty ||
                $0.name.localizedCaseInsensitiveContains(text) ||
                $0.source?.localizedCaseInsensitiveContains(text) == true)
        }
    }

    func canInstall(_ row: SkillUpdate, layout: SkillShelfCore.Layout) -> Bool {
        failures[row.id] == nil && SkillInstaller.eligible(row, layout: layout)
    }

    func schedule(_ model: AppModel) async {
        while !Task.isCancelled {
            let interval: TimeInterval = failures.isEmpty ? 86400 : 3600
            if automatic && (lastChecked?.timeIntervalSinceNow ?? -.infinity) <= -interval {
                await check(model, rescan: lastChecked != nil)
            }
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
        }
    }

    func inventoryChanged(_ model: AppModel) async {
        guard automatic, !checking, let lastChecked, model.hasCompletedFullScan else { return }
        let ids = Set(model.snapshot.entries.map { $0.resolvedPath ?? $0.entryPath })
        let attributes = try? FileManager.default.attributesOfItem(atPath: model.layout.agentsLock)
        let modified = attributes?[.modificationDate] as? Date ?? .distantPast
        if modified > lastChecked || ids != Set(rows.map(\.id)) {
            await check(model, rescan: false)
        }
    }

    func check(_ model: AppModel, rescan: Bool = true, invalidating: Set<String> = []) async {
        guard !checking, model.hasCompletedFullScan, !model.isWorking, !model.isScanning else { return }
        checking = true
        defer { checking = false }
        if rescan { await model.refresh() }
        let snapshot = model.snapshot
        let results = await SkillUpdateChecker.check(snapshot: snapshot, layout: model.layout)
        let enriched = await PluginUpdateCheck.enrich(results, snapshot: snapshot, layout: model.layout)
        guard !Task.isCancelled else { return }
        record(enriched, invalidating: invalidating)
    }

    func record(_ enriched: [SkillUpdate], invalidating: Set<String> = []) {
        let previous = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        var failures: [String: String] = [:]
        let merged = enriched.map { row in
            guard row.status == .unavailable else { return row }
            failures[row.id] = row.detail
            guard !invalidating.contains(row.id), let prior = previous[row.id], prior.source == row.source,
                  prior.installedRevision != nil, prior.latestRevision != nil else { return row }
            return prior
        }
        let groups = Dictionary(grouping: merged, by: \.status)
        let sorted = SkillUpdateStatus.order.flatMap { status in
            (groups[status] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        let result = Report(date: Date(), rows: sorted, failures: failures)
        report = result
        defaults.set(try? JSONEncoder().encode(result), forKey: "skillUpdateReport")
        if !filtered.contains(where: { $0.id == selection }) { selection = nil }
    }
}

struct SkillUpdatesTable: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var state = model.updates
        let rows = state.filtered
        let eligible = rows.filter { state.canInstall($0, layout: model.layout) }
        VStack(spacing: 0) {
            HStack {
                Picker("Status", selection: $state.filter) {
                    Text("All skills (\(state.rows.count))").tag(nil as SkillUpdateStatus?)
                    ForEach(SkillUpdateStatus.order, id: \.self) { status in
                        let count = state.rows.count { $0.status == status }
                        Text("\(status.presentation.title) (\(count))").tag(Optional(status))
                    }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                if state.checking { ProgressView().controlSize(.small) }
                Button(state.checking ? "Checking…" : "Check now") {
                    Task { await state.check(model) }
                }
                .disabled(state.checking || model.isScanning || !model.canMutate)
            }
            .padding(12)
            Divider()
            HStack {
                Button {
                    state.showingBackups = true
                } label: {
                    Label("Backups…", systemImage: "clock.arrow.circlepath")
                }
                Spacer()
                Button(eligible.isEmpty ? "Review updates…" : "Review updates (\(eligible.count))…") {
                    state.review = UpdateReview(rows: eligible)
                }
                .buttonStyle(.borderedProminent)
                .disabled(eligible.isEmpty || state.checking || model.isScanning || !model.canMutate)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if !state.failures.isEmpty {
                Label("Check failed for \(state.failures.count) skills. Previous results shown where available.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).padding(10)
            }
            if rows.isEmpty {
                ContentUnavailableView(state.checking ? "Checking skill sources…" : state.lastChecked == nil ? "No checks yet" : "No matching skills",
                                       systemImage: "arrow.triangle.2.circlepath")
            } else {
                List(rows, selection: $state.selection) { row in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.name).fontWeight(.medium)
                            Text(row.source ?? model.layout.display((row.id as NSString).deletingLastPathComponent))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer()
                        if state.failures[row.id] != nil && row.status != .unavailable {
                            Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
                        }
                        UpdateLabel(status: row.status)
                    }
                    .padding(.vertical, 4)
                    .tag(row.id)
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                Toggle("Check daily", isOn: $state.automatic).toggleStyle(.checkbox)
                Spacer()
                if let date = state.lastChecked {
                    Text("Checked \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
        }
    }
}

private struct UpdateLabel: View {
    let status: SkillUpdateStatus

    var body: some View {
        let style = status.presentation
        Label(style.title, systemImage: style.icon)
            .font(.callout.weight(.medium)).foregroundStyle(style.color)
    }
}

struct SkillUpdateDetail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let state = model.updates
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let row = state.filtered.first(where: { $0.id == state.selection }) {
                    Text(row.name).font(.title2.bold()).textSelection(.enabled)
                    UpdateLabel(status: row.status)
                    if let error = state.failures[row.id], row.status != .unavailable {
                        Text("Showing a previous result. " + error).foregroundStyle(.orange)
                    }
                    Text(row.detail).textSelection(.enabled)
                    if state.canInstall(row, layout: model.layout) {
                        Button("Review update…") {
                            state.review = UpdateReview(rows: [row])
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(state.checking || model.isScanning || !model.canMutate)
                    } else if row.status == .updateAvailable && state.failures[row.id] == nil {
                        Text("Use the original installer to update this skill. SkillShelf can update verified GitHub skills in ~/.agents/skills.")
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        if let source = row.source { PathRow(label: "Source", value: source) }
                        PathRow(label: "Folder", value: model.layout.display(row.id))
                        if let local = row.installedRevision { PathRow(label: "Installed", value: local) }
                        if let remote = row.latestRevision { PathRow(label: "Upstream", value: remote) }
                    }
                    HStack {
                        Button("Reveal in Finder") { model.revealPath(row.id) }
                        if let url = row.url { Link("View source", destination: url) }
                    }
                } else {
                    Text("Skill updates").font(.title2.bold())
                    Text("Review updates to choose which skills to install. Each update creates a backup. Linked copies share the change.")
                        .foregroundStyle(.secondary)
                    ForEach(SkillUpdateStatus.order, id: \.self) { status in
                        let count = state.rows.count { $0.status == status }
                        if count > 0 {
                            Button {
                                state.filter = status
                                state.selection = nil
                            } label: {
                                HStack {
                                    UpdateLabel(status: status)
                                    Spacer()
                                    Text(count, format: .number).monospacedDigit()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    Divider()
                    Text("Checks compare local files with GitHub repositories and available plugin information. Skill files stay on this Mac.")
                        .foregroundStyle(.secondary)
                    Text("Without an installation record, a difference could be a local edit or a change upstream.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }
}
