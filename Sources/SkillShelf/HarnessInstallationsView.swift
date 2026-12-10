import SkillShelfCore
import SwiftUI

private struct InstallationTableItem: Identifiable {
    let info: HarnessInstallation
    let nameSort: String
    let statusSort: Int
    let cliDisplay: String
    let appDisplay: String

    var id: HarnessID { info.harness }
}

struct HarnessInstallationsTable: View {
    @Environment(AppModel.self) private var model
    @State private var sortOrder = [KeyPathComparator(\InstallationTableItem.nameSort)]

    var body: some View {
        if !model.hasLoadedSnapshot {
            LoadingStateView(title: "Checking harnesses…", subtitle: "Scanning installed apps and CLI tools.")
        } else {
            table
        }
    }

    private var items: [InstallationTableItem] {
        let query = model.search.trimmingCharacters(in: .whitespaces)
        let mapped = HarnessID.allCases.map { harness -> InstallationTableItem in
            let info = model.installation(for: harness)
            let cliText = info.cliPath.map(model.layout.display) ?? (model.snapshot.isPartial ? "Checking…" : "—")
            let appText = info.appPath.map(model.layout.display) ?? "—"
            return InstallationTableItem(
                info: info,
                nameSort: harness.displayName.localizedLowercase,
                statusSort: info.installed ? 0 : 1,
                cliDisplay: cliText,
                appDisplay: appText
            )
        }
        let filtered = query.isEmpty ? mapped : mapped.filter {
            $0.info.harness.displayName.localizedCaseInsensitiveContains(query)
                || $0.cliDisplay.localizedCaseInsensitiveContains(query)
                || $0.appDisplay.localizedCaseInsensitiveContains(query)
        }
        return filtered.sorted(using: sortOrder + [KeyPathComparator(\InstallationTableItem.nameSort)])
    }

    private var table: some View {
        @Bindable var model = model
        return Table(items, selection: $model.installationSelection, sortOrder: $sortOrder) {
            TableColumn("Harness", value: \.nameSort) { item in
                HStack(spacing: 8) {
                    HarnessIcon(harness: item.info.harness, size: 16)
                    Text(item.info.harness.displayName)
                }
            }
            TableColumn("Status", value: \.statusSort) { item in
                InstallStatusBadge(installed: item.info.installed)
            }
            .width(min: 95, ideal: 110)
            TableColumn("CLI", value: \.cliDisplay) { item in
                Text(item.cliDisplay)
                    .font(.callout.monospaced())
                    .foregroundStyle(item.info.cliPath == nil ? .tertiary : .secondary)
                    .help(item.info.cliPath ?? "")
            }
            TableColumn("App", value: \.appDisplay) { item in
                Text(item.appDisplay)
                    .font(.callout.monospaced())
                    .foregroundStyle(item.info.appPath == nil ? .tertiary : .secondary)
                    .help(item.info.appPath ?? "")
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
    }
}

struct InstallStatusBadge: View {
    let installed: Bool

    var body: some View {
        Text(installed ? "Installed" : "Not installed")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((installed ? Color.green : Color.secondary).opacity(0.2), in: Capsule())
            .foregroundStyle(installed ? .green : .secondary)
    }
}

struct HarnessInstallationDetail: View {
    @Environment(AppModel.self) private var model
    let harness: HarnessID

    var body: some View {
        let info = model.installation(for: harness)
        let roots = model.snapshot.harnessRoots[harness] ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    HarnessIcon(harness: harness, size: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(harness.displayName).font(.title2.weight(.semibold))
                        InstallStatusBadge(installed: info.installed)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("CLI executable").font(.headline)
                    if let cli = info.cliPath {
                        LocationActionRow(
                            path: cli,
                            exists: true,
                            subtitle: info.cliResolvedPath.flatMap { $0 != cli ? "Links to \(model.layout.display($0))" : nil }
                        )
                    } else if model.snapshot.isPartial {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Checking login PATH…").foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Not found on login PATH (looked for \(harness.cliNames.joined(separator: ", "))).")
                            .foregroundStyle(.secondary)
                    }
                }

                if !harness.appNames.isEmpty || info.appPath != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Desktop app").font(.headline)
                        if let app = info.appPath {
                            LocationActionRow(path: app, exists: true, subtitle: nil)
                        } else {
                            Text("Not installed (\(harness.appNames.joined(separator: " or "))).")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Config & data folders").font(.headline)
                    ForEach(info.detectionLocations) { loc in
                        LocationActionRow(path: loc.path, exists: loc.exists, subtitle: nil)
                    }
                }

                if !roots.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Skill folders").font(.headline)
                        ForEach(roots, id: \.root.path) { harnessRoot in
                            let exists = FileManager.default.fileExists(atPath: harnessRoot.root.path)
                            LocationActionRow(
                                path: harnessRoot.root.path,
                                exists: exists,
                                subtitle: rootTag(harnessRoot)
                            )
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func rootTag(_ harnessRoot: HarnessRoot) -> String {
        if harnessRoot.thirdParty { return "Third-party" }
        switch harnessRoot.root.kind {
        case .user: return "User"
        case .builtIn: return "Built-in"
        case .managed: return "Managed"
        case .plugin: return harnessRoot.root.plugin.map { "Plugin · \($0.id)" } ?? "Plugin"
        }
    }
}

private struct LocationActionRow: View {
    @Environment(AppModel.self) private var model
    let path: String
    let exists: Bool
    let subtitle: String?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: exists ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(exists ? .green : .secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.layout.display(path))
                    .font(.callout.monospaced())
                    .foregroundStyle(exists ? .primary : .secondary)
                    .textSelection(.enabled)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if exists {
                Button("Copy") { model.copyPath(path) }
                    .buttonStyle(.borderless)
                    .font(.caption)
                Button("Reveal") { model.revealPath(path) }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
        .padding(.vertical, 3)
    }
}
