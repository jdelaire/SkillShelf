import AppKit
import Observation
import SkillShelfCore

enum SidebarItem: Hashable {
    case all
    case shareable
    case installations
    case updates
    case harness(HarnessID)
    case prompts(HarnessID)
}

struct DeleteRequest: Identifiable {
    enum Mode {
        case single(entry: SkillEntry, result: DeletePlanner.Result)
        case batch(entries: [SkillEntry], plan: BatchDeletePlan)
    }

    let id: String
    let mode: Mode

    var entries: [SkillEntry] {
        switch mode {
        case .single(let entry, _): [entry]
        case .batch(let entries, _): entries
        }
    }
}

struct PushRequest: Identifiable {
    enum Mode {
        case single(entry: SkillEntry, result: PushPlanner.Result)
        case batch(entries: [SkillEntry], plan: BatchPushPlan)
    }

    let id: String
    let mode: Mode

    var entries: [SkillEntry] {
        switch mode {
        case .single(let entry, _): [entry]
        case .batch(let entries, _): entries
        }
    }
}

struct OrganizeRequest: Identifiable {
    let id: String
    let targetEntries: [SkillEntry]?
    let keepRedundantLinks: Bool
    let resolutions: [String: String?]
    let plan: OrganizePlan
    var duplicateKey: String?
}

@MainActor
@Observable
final class AppModel {
    let layout: Layout
    private let runner: any CommandRunning
    private let mutator: Mutator
    let prompts: PromptState
    let updates = SkillUpdateState()

    var snapshot = Snapshot.empty {
        didSet { updateDuplicates() }
    }
    private(set) var duplicateGroups: [DuplicateGroup] = []
    private(set) var reviewedKeys = Set(UserDefaults.standard.stringArray(forKey: "reviewedDuplicates") ?? [])
    var reviewingDuplicates = false
    var showSharedFolders = false
    var showMatchingCopies = false
    var focusedDuplicate: String?
    var pendingComparison: String?
    var pendingBulkMove = false
    var reviewingBulkMove = false

    private(set) var reviewedEntryIDs: Set<String> = []

    private(set) var warningEntryIDs: Set<String> = []

    private func updateReviewedEntries() {
        reviewedEntryIDs = Set(duplicateGroups.filter { $0.isConflict && reviewedKeys.contains($0.reviewKey) }
            .flatMap { $0.entries.map(\.id) })
        warningEntryIDs = Set(warnings.flatMap { $0.entries.map(\.id) })
    }

    private func updateDuplicates() {
        switch sidebar {
        case .harness(let harness): duplicateGroups = snapshot.duplicateGroups(for: harness)
        case .shareable: duplicateGroups = snapshot.duplicateGroups(for: nil)
        default: duplicateGroups = []
        }
        updateReviewedEntries()
    }

    var warnings: [DuplicateGroup] {
        duplicateGroups.filter { $0.isConflict && !reviewedKeys.contains($0.reviewKey) }
    }

    func reviewDuplicates(for entry: SkillEntry? = nil) {
        let focused = entry.flatMap { skill in
            duplicateGroups.first { $0.entries.contains(skill) }
        } ?? warnings.first
            ?? duplicateGroups.first(where: \.isConflict)
            ?? duplicateGroups.first(where: \.matchingContent)
            ?? duplicateGroups.first
        focusedDuplicate = focused?.id
        showSharedFolders = focused?.sameTarget == true
        showMatchingCopies = focused?.matchingContent == true
        reviewingDuplicates = true
    }

    func setReviewed(_ groups: [DuplicateGroup], reviewed: Bool) {
        let keys = groups.filter { $0.isConflict }.map(\.reviewKey)
        if reviewed { reviewedKeys.formUnion(keys) } else { reviewedKeys.subtract(keys) }
        updateReviewedEntries()
        UserDefaults.standard.set(Array(reviewedKeys), forKey: "reviewedDuplicates")
    }

    func compareDuplicates() {
        if pendingBulkMove {
            pendingBulkMove = false
            pendingComparison = nil
            reviewingBulkMove = true
            return
        }
        defer { pendingComparison = nil }
        guard let pendingComparison else { return }
        organizeRequest = sharedMoveRequest(key: pendingComparison)
    }

    private func sharedMoveRequest(key: String, resolutions: [String: String?] = [:]) -> OrganizeRequest? {
        guard let group = duplicateGroups.first(where: { $0.reviewKey == key }) else { return nil }
        let entries = group.organizeEntries(layout: layout)
        guard !entries.isEmpty else { return nil }
        let plan = OrganizePlanner.plan(
            in: snapshot, layout: layout, entries: entries, keepRedundantLinks: true,
            resolutions: resolutions, allowExternalMove: true, requireVersionChoice: true
        )
        return OrganizeRequest(
            id: key, targetEntries: entries, keepRedundantLinks: true,
            resolutions: resolutions, plan: plan, duplicateKey: key
        )
    }

    func removeRedundantLink(_ entry: SkillEntry) async {
        guard canMutate, !isScanning else { return }
        await refresh()
        guard canMutate, duplicateGroups.contains(where: { $0.removableLinks.contains(entry) }),
              case .options(let options) = DeletePlanner.plan(for: entry, in: snapshot, layout: layout),
              let option = options.first(where: {
                  guard case .trash(let items, nil) = $0.action else { return false }
                  return items.count == 1 && items[0].path == entry.entryPath && items[0].linkDestination != nil
              }) else {
            errorMessage = "The link or its alternatives changed. Review the updated locations."
            return
        }
        await perform(option)
    }

    var sidebar: SidebarItem? = .all {
        didSet {
            if sidebar != oldValue {
                selection.removeAll()
                updateDuplicates()
            }
        }
    }
    var selection: Set<String> = []
    var installationSelection: HarnessID?
    var search = ""
    var isScanning = false
    var isWorking = false
    var deleteRequest: DeleteRequest?
    var pushRequest: PushRequest?
    var organizeRequest: OrganizeRequest?
    var message: String?
    var errorMessage: String?
    private var generation = 0
    private var rescanRequested = false
    private var hasStarted = false
    private var didResignActive = false

    init(layout: Layout = Layout(), runner: (any CommandRunning)? = nil, prompts: PromptState? = nil) {
        self.layout = layout
        let runner = runner ?? LoginShellRunner(home: layout.home)
        self.runner = runner
        mutator = Mutator(layout: layout, runner: runner)
        self.prompts = prompts ?? PromptState(layout: layout, runner: runner)
    }

    var hasLoadedSnapshot: Bool {
        snapshot.generation > 0
    }

    var hasCompletedFullScan: Bool {
        snapshot.generation > 0 && !snapshot.isPartial
    }

    var canMutate: Bool {
        hasCompletedFullScan && !isWorking
    }

    var rows: [HarnessRow] {
        let base: [HarnessRow]
        switch sidebar {
        case .harness(let harness): base = snapshot.rows(for: harness)
        case .shareable: base = snapshot.shareableRows()
        case .updates, .installations, .prompts: base = []
        case .all, nil: base = snapshot.allRows()
        }
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return base }
        return base.filter {
            $0.entry.name.localizedCaseInsensitiveContains(query)
                || $0.entry.provider?.localizedCaseInsensitiveContains(query) == true
                || $0.entry.description.localizedCaseInsensitiveContains(query)
                || $0.entry.entryPath.localizedCaseInsensitiveContains(query)
        }
    }

    var selectedRows: [HarnessRow] {
        guard !selection.isEmpty else { return [] }
        return rows.filter { selection.contains($0.id) }
    }

    var selectedRow: HarnessRow? {
        let selected = selectedRows
        return selected.count == 1 ? selected.first : nil
    }

    var selectedEntries: [SkillEntry] {
        var seen = Set<String>()
        var result: [SkillEntry] = []
        for row in selectedRows where seen.insert(row.entry.id).inserted {
            result.append(row.entry)
        }
        return result
    }

    var installedHarnessCount: Int {
        HarnessID.allCases.filter { installation(for: $0).installed }.count
    }

    func installation(for harness: HarnessID) -> HarnessInstallation {
        let base = snapshot.installations[harness] ?? HarnessInstallation(
            harness: harness, installed: false, cliPath: nil, cliResolvedPath: nil, appPath: nil, detectionLocations: []
        )
        if base.appPath != nil { return base }
        guard layout.applications == "/Applications",
              let url = harness.appBundleIDs.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first
        else { return base }
        return HarnessInstallation(
            harness: harness,
            installed: true,
            cliPath: base.cliPath,
            cliResolvedPath: base.cliResolvedPath,
            appPath: url.path,
            detectionLocations: base.detectionLocations
        )
    }

    func count(for harness: HarnessID) -> Int? {
        if snapshot.pendingVisibility.contains(harness) { return nil }
        return snapshot.rows(for: harness).count
    }

    func startIfNeeded() async {
        guard !hasStarted else { return }
        hasStarted = true
        async let captures: Void = prompts.loadAllCaptures()
        await refresh()
        await captures
    }

    func handleDidResignActive() {
        didResignActive = true
    }

    func handleDidBecomeActive() async {
        guard didResignActive else { return }
        didResignActive = false
        if !isWorking { await refresh() }
    }

    func refresh() async {
        guard !isScanning else {
            rescanRequested = true
            return
        }
        isScanning = true
        defer { isScanning = false }
        repeat {
            rescanRequested = false
            generation += 1
            let current = generation
            let needsProgressive = !hasLoadedSnapshot && SkillScanner.needsExternalDiscovery(layout: layout)
            if needsProgressive {
                let local = await SkillScanner.scanLocal(layout: layout, generation: current)
                if current == generation {
                    apply(local, bumpPrompts: true)
                }
            }
            let result = await SkillScanner.scan(layout: layout, runner: runner, generation: current)
            guard current == generation else { continue }
            apply(result, bumpPrompts: !needsProgressive)
        } while rescanRequested
    }

    private func apply(_ result: Snapshot, bumpPrompts: Bool) {
        snapshot = result
        let promptsChanged = prompts.instructions != result.prompts
        prompts.instructions = result.prompts
        if bumpPrompts || promptsChanged {
            prompts.contentGeneration += 1
        }
        if let selection = prompts.selection, prompts.part(id: selection) == nil { prompts.selection = nil }
        if !selection.isEmpty {
            let visibleIDs: Set<String>
            switch sidebar {
            case .harness(let harness):
                visibleIDs = Set(snapshot.rows(for: harness).map(\.id))
            case .shareable:
                visibleIDs = Set(snapshot.shareableRows().map(\.id))
            case .updates, .installations, .prompts:
                visibleIDs = []
            case .all, nil:
                visibleIDs = Set(snapshot.entries.map(\.id))
            }
            selection.formIntersection(visibleIDs)
        }
        if let request = deleteRequest {
            let refreshed = request.entries.compactMap { snapshot.entry(id: $0.id) }
            if refreshed.isEmpty {
                deleteRequest = nil
            } else if refreshed.count == 1, let single = refreshed.first {
                deleteRequest = DeleteRequest(id: single.id, mode: .single(entry: single, result: DeletePlanner.plan(for: single, in: snapshot, layout: layout)))
            } else {
                deleteRequest = DeleteRequest(id: request.id, mode: .batch(entries: refreshed, plan: DeletePlanner.batchPlan(for: refreshed, in: snapshot, layout: layout)))
            }
        }
        if let request = pushRequest {
            let refreshed = request.entries.compactMap { snapshot.entry(id: $0.id) }
            if refreshed.isEmpty {
                pushRequest = nil
            } else if refreshed.count == 1, let single = refreshed.first {
                pushRequest = PushRequest(id: single.id, mode: .single(entry: single, result: PushPlanner.plan(for: single, in: snapshot, layout: layout)))
            } else {
                pushRequest = PushRequest(id: request.id, mode: .batch(entries: refreshed, plan: PushPlanner.batchPlan(for: refreshed, in: snapshot, layout: layout)))
            }
        }
        if let request = organizeRequest {
            if let key = request.duplicateKey {
                organizeRequest = sharedMoveRequest(key: key, resolutions: request.resolutions)
            } else if let targets = request.targetEntries {
                let refreshed = targets.compactMap { snapshot.entry(id: $0.id) }
                organizeRequest = refreshed.isEmpty ? nil : OrganizeRequest(
                    id: request.id, targetEntries: refreshed, keepRedundantLinks: request.keepRedundantLinks,
                    resolutions: request.resolutions,
                    plan: OrganizePlanner.plan(
                        in: snapshot, layout: layout, entries: refreshed,
                        keepRedundantLinks: request.keepRedundantLinks, resolutions: request.resolutions
                    )
                )
            } else {
                organizeRequest = OrganizeRequest(
                    id: request.id, targetEntries: nil, keepRedundantLinks: request.keepRedundantLinks,
                    resolutions: request.resolutions,
                    plan: OrganizePlanner.plan(
                        in: snapshot, layout: layout,
                        keepRedundantLinks: request.keepRedundantLinks, resolutions: request.resolutions
                    )
                )
            }
        }
    }

    func requestDelete(_ entry: SkillEntry) {
        requestDelete([entry])
    }

    func requestDelete(_ entries: [SkillEntry]) {
        guard canMutate, !entries.isEmpty else { return }
        if entries.count == 1, let entry = entries.first {
            deleteRequest = DeleteRequest(id: entry.id, mode: .single(entry: entry, result: DeletePlanner.plan(for: entry, in: snapshot, layout: layout)))
        } else {
            let id = entries.map(\.id).sorted().joined(separator: ",")
            deleteRequest = DeleteRequest(id: id, mode: .batch(entries: entries, plan: DeletePlanner.batchPlan(for: entries, in: snapshot, layout: layout)))
        }
    }

    func requestPush(_ entry: SkillEntry) {
        requestPush([entry])
    }

    func requestPush(_ entries: [SkillEntry]) {
        guard canMutate, !entries.isEmpty else { return }
        if entries.count == 1, let entry = entries.first {
            pushRequest = PushRequest(id: entry.id, mode: .single(entry: entry, result: PushPlanner.plan(for: entry, in: snapshot, layout: layout)))
        } else {
            let id = entries.map(\.id).sorted().joined(separator: ",")
            pushRequest = PushRequest(id: id, mode: .batch(entries: entries, plan: PushPlanner.batchPlan(for: entries, in: snapshot, layout: layout)))
        }
    }

    func requestOrganize(entry: SkillEntry, keepRedundantLinks: Bool = true) {
        requestOrganize(entries: [entry], keepRedundantLinks: keepRedundantLinks)
    }

    func requestOrganize(entries: [SkillEntry]? = nil, keepRedundantLinks: Bool = true) {
        guard canMutate else { return }
        if let entries, entries.isEmpty { return }
        let plan = OrganizePlanner.plan(in: snapshot, layout: layout, entries: entries, keepRedundantLinks: keepRedundantLinks)
        let id = entries.map { $0.map(\.id).sorted().joined(separator: ",") } ?? "all"
        organizeRequest = OrganizeRequest(
            id: id, targetEntries: entries, keepRedundantLinks: keepRedundantLinks,
            resolutions: [:], plan: plan
        )
    }

    func updateOrganize(keepRedundantLinks: Bool) {
        guard let request = organizeRequest else { return }
        let plan = OrganizePlanner.plan(
            in: snapshot, layout: layout, entries: request.targetEntries,
            keepRedundantLinks: keepRedundantLinks, resolutions: request.resolutions
        )
        organizeRequest = OrganizeRequest(
            id: request.id, targetEntries: request.targetEntries, keepRedundantLinks: keepRedundantLinks,
            resolutions: request.resolutions, plan: plan
        )
    }

    func setOrganizeResolution(name: String, path: String?) {
        guard let request = organizeRequest else { return }
        var resolutions = request.resolutions
        resolutions.updateValue(path, forKey: name)
        if let key = request.duplicateKey {
            organizeRequest = sharedMoveRequest(key: key, resolutions: resolutions)
            return
        }
        let plan = OrganizePlanner.plan(
            in: snapshot, layout: layout, entries: request.targetEntries,
            keepRedundantLinks: request.keepRedundantLinks, resolutions: resolutions
        )
        organizeRequest = OrganizeRequest(
            id: request.id, targetEntries: request.targetEntries, keepRedundantLinks: request.keepRedundantLinks,
            resolutions: resolutions, plan: plan
        )
    }

    func organize(_ plan: OrganizePlan) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let outcome = try await mutator.perform(plan)
            organizeRequest = nil
            reviewingBulkMove = false
            var parts: [String] = []
            if outcome.moved > 0 { parts.append("Moved \(outcome.moved) skill\(outcome.moved == 1 ? "" : "s") to ~/.agents/skills") }
            if outcome.trashedDuplicates > 0 { parts.append("trashed \(outcome.trashedDuplicates) duplicate\(outcome.trashedDuplicates == 1 ? "" : "s")") }
            if outcome.linked > 0 { parts.append("created \(outcome.linked) link\(outcome.linked == 1 ? "" : "s")") }
            if outcome.retargeted > 0 { parts.append("retargeted \(outcome.retargeted) link\(outcome.retargeted == 1 ? "" : "s")") }
            message = (parts.isEmpty ? "Nothing changed" : parts.joined(separator: ", ")) + "."
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    func perform(_ option: DeleteOption) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await mutator.perform(option)
            deleteRequest = nil
            message = "\(option.title): done."
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    func performBatchDelete(_ option: BatchDeleteOption) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await mutator.perform(option)
            deleteRequest = nil
            message = "\(option.title): done."
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    func push(_ steps: [PushStep]) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let created = try await mutator.perform(steps)
            pushRequest = nil
            message = "Created \(created) link\(created == 1 ? "" : "s")."
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    func reveal(_ entry: SkillEntry) {
        revealPath(entry.entryPath)
    }

    func reveal(_ entries: [SkillEntry]) {
        let urls = entries.map { URL(fileURLWithPath: $0.entryPath) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func revealPath(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    func openSkillFile(_ entry: SkillEntry) {
        guard let resolved = entry.resolvedPath else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: resolved + "/SKILL.md"))
    }

    func openSkillFiles(_ entries: [SkillEntry]) {
        for entry in entries {
            openSkillFile(entry)
        }
    }
}
