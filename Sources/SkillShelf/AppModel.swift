import AppKit
import Observation
import SkillShelfCore

enum SidebarItem: Hashable {
    case all
    case shareable
    case installations
    case harness(HarnessID)
    case prompts(HarnessID)
}

struct DeleteRequest: Identifiable {
    let entry: SkillEntry
    let result: DeletePlanner.Result
    var id: String { entry.id }
}

struct PushRequest: Identifiable {
    let entry: SkillEntry
    let result: PushPlanner.Result
    var id: String { entry.id }
}

struct OrganizeRequest: Identifiable {
    let id: String
    let targetEntry: SkillEntry?
    let keepRedundantLinks: Bool
    let resolutions: [String: String?]
    let plan: OrganizePlan
}

@MainActor
@Observable
final class AppModel {
    let layout: Layout
    private let runner: any CommandRunning
    private let mutator: Mutator
    let prompts: PromptState

    var snapshot = Snapshot.empty
    var sidebar: SidebarItem? = .all {
        didSet { if sidebar != oldValue { selection = nil } }
    }
    var selection: String?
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
        case .installations, .prompts: base = []
        case .all, nil: base = snapshot.allRows()
        }
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return base }
        return base.filter {
            $0.entry.name.localizedCaseInsensitiveContains(query)
                || $0.entry.description.localizedCaseInsensitiveContains(query)
                || $0.entry.entryPath.localizedCaseInsensitiveContains(query)
        }
    }

    var selectedRow: HarnessRow? {
        guard let selection else { return nil }
        return rows.first { $0.id == selection }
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
        await refresh()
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
        if let selection {
            let stillVisible: Bool
            switch sidebar {
            case .harness(let harness):
                stillVisible = snapshot.rows(for: harness).contains { $0.id == selection }
            case .shareable:
                stillVisible = snapshot.shareableRows().contains { $0.id == selection }
            case .installations, .prompts:
                stillVisible = false
            case .all, nil:
                stillVisible = snapshot.entry(id: selection) != nil
            }
            if !stillVisible { self.selection = nil }
        }
        if let request = deleteRequest {
            deleteRequest = snapshot.entry(id: request.entry.id).map {
                DeleteRequest(entry: $0, result: DeletePlanner.plan(for: $0, in: snapshot, layout: layout))
            }
        }
        if let request = pushRequest {
            pushRequest = snapshot.entry(id: request.entry.id).map {
                PushRequest(entry: $0, result: PushPlanner.plan(for: $0, in: snapshot, layout: layout))
            }
        }
        if let request = organizeRequest {
            if let target = request.targetEntry {
                organizeRequest = snapshot.entry(id: target.id).map {
                    OrganizeRequest(
                        id: request.id, targetEntry: $0, keepRedundantLinks: request.keepRedundantLinks,
                        resolutions: request.resolutions,
                        plan: OrganizePlanner.plan(
                            in: snapshot, layout: layout, entries: [$0],
                            keepRedundantLinks: request.keepRedundantLinks, resolutions: request.resolutions
                        )
                    )
                }
            } else {
                organizeRequest = OrganizeRequest(
                    id: request.id, targetEntry: nil, keepRedundantLinks: request.keepRedundantLinks,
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
        guard canMutate else { return }
        deleteRequest = DeleteRequest(entry: entry, result: DeletePlanner.plan(for: entry, in: snapshot, layout: layout))
    }

    func requestPush(_ entry: SkillEntry) {
        guard canMutate else { return }
        pushRequest = PushRequest(entry: entry, result: PushPlanner.plan(for: entry, in: snapshot, layout: layout))
    }

    func requestOrganize(entry: SkillEntry? = nil, keepRedundantLinks: Bool = true) {
        guard canMutate else { return }
        let entries = entry.map { [$0] }
        let plan = OrganizePlanner.plan(in: snapshot, layout: layout, entries: entries, keepRedundantLinks: keepRedundantLinks)
        organizeRequest = OrganizeRequest(
            id: entry?.id ?? "all", targetEntry: entry, keepRedundantLinks: keepRedundantLinks,
            resolutions: [:], plan: plan
        )
    }

    func updateOrganize(keepRedundantLinks: Bool) {
        guard let request = organizeRequest else { return }
        let entries = request.targetEntry.map { [$0] }
        let plan = OrganizePlanner.plan(
            in: snapshot, layout: layout, entries: entries,
            keepRedundantLinks: keepRedundantLinks, resolutions: request.resolutions
        )
        organizeRequest = OrganizeRequest(
            id: request.id, targetEntry: request.targetEntry, keepRedundantLinks: keepRedundantLinks,
            resolutions: request.resolutions, plan: plan
        )
    }

    func setOrganizeResolution(name: String, path: String?) {
        guard let request = organizeRequest else { return }
        var resolutions = request.resolutions
        resolutions[name] = path
        let entries = request.targetEntry.map { [$0] }
        let plan = OrganizePlanner.plan(
            in: snapshot, layout: layout, entries: entries,
            keepRedundantLinks: request.keepRedundantLinks, resolutions: resolutions
        )
        organizeRequest = OrganizeRequest(
            id: request.id, targetEntry: request.targetEntry, keepRedundantLinks: request.keepRedundantLinks,
            resolutions: resolutions, plan: plan
        )
    }

    func organize(_ plan: OrganizePlan) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let outcome = try await mutator.perform(plan)
            organizeRequest = nil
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
}
