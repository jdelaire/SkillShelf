import AppKit
import SwiftUI

@main
struct SkillShelfApp: App {
    @State private var model = AppModel()
    @StateObject private var updater = Updater()
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("SkillShelf") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 560)
                .task {
                    appDelegate.bind(model)
                    await model.startIfNeeded()
                }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
            CommandGroup(after: .toolbar) {
                Button("Refresh") {
                    Task {
                        if model.sidebar == .updates { await model.updates.check(model) }
                        else { await model.refresh() }
                    }
                }
                    .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    private weak var model: AppModel?

    func bind(_ model: AppModel) {
        self.model = model
    }

    func applicationDidResignActive(_ notification: Notification) {
        model?.handleDidResignActive()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard let model else { return }
        Task { await model.handleDidBecomeActive() }
    }
}
