import SwiftUI
import AppKit
import NexusCore

struct NexusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("NEXUS", id: AppScene.main) {
            RootView()
                .environment(delegate.services.container)
                .environment(delegate.services.router)
                .environment(delegate.services.toasts)
        }
        .defaultSize(width: 1320, height: 860)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands { NexusCommands(router: delegate.services.router, container: delegate.services.container) }

        MenuBarExtra(isInserted: Binding(
            get: { delegate.services.container.settings.showMenuBarExtra },
            set: { v in delegate.services.container.settingsStore.update { $0.showMenuBarExtra = v } }
        )) {
            MenuBarPanel()
                .environment(delegate.services.container)
                .environment(delegate.services.router)
                .environment(\.locale, delegate.services.container.settings.language.locale)
        } label: {
            MenuBarLabel()
                .environment(delegate.services.container)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(embedded: false)
                .environment(delegate.services.container)
                .environment(delegate.services.router)
                .environment(delegate.services.toasts)
                .environment(\.locale, delegate.services.container.settings.language.locale)
                .frame(width: 720, height: 620)
        }
    }
}

enum AppScene {
    static let main = "main"
}

/// Long-lived services shared by every scene.
@MainActor
final class AppServices {
    let container: AppContainer
    let router = Router()
    let toasts = ToastCenter()
    let launcher = SystemTerminalLauncher()
    let activity: ActivityMonitor

    init() {
        let directory = AppServices.resolveDataDirectory()
        if AppServices.isolated {
            container = AppContainer(directory: directory, secrets: InMemorySecretStore(), isolated: true)
        } else {
            container = AppContainer(directory: directory, dispatcher: UserNotificationDispatcher(), launcher: launcher,
                                     secrets: KeychainSecretStore(service: "local.nexus.NEXUS"))
        }
        activity = ActivityMonitor()
    }

    /// Development copies carry their own bundle identifier and never see real data: fictional
    /// metrics, no Keychain, no notifications, no Terminal, no Live mode.
    static let isolated = Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true || CommandLine.arguments.contains("--isolated")

    /// `--data-dir <absolute path>` isolates development runs; the shipped app uses Application Support.
    static func resolveDataDirectory() -> DataDirectory {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--data-dir"), args.indices.contains(i + 1), args[i + 1].hasPrefix("/") {
            return DataDirectory(root: URL(fileURLWithPath: args[i + 1], isDirectory: true))
        }
        if !isolated, let standard = try? DataDirectory.standard() { return standard }
        return DataDirectory(root: FileManager.default.temporaryDirectory.appendingPathComponent("NEXUS", isDirectory: true))
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let services = AppServices()
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        // Keep AppKit's own menus in step with the app language from the next launch on.
        UserDefaults.standard.set([services.container.settings.language.rawValue], forKey: "AppleLanguages")
        AppearanceController.apply(services.container.settings.appearance)
        services.activity.onChange = { [weak self] level in self?.services.container.setActivity(level) }
        services.activity.start()
        observePower()
        Task { await services.container.start() }
    }

    /// Sleep and wake reach two modules. Network records the minutes asleep as sleep, not as an outage,
    /// and writes its history before the Mac sleeps. AI usage stops reading and catches up afterwards.
    private func observePower() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.services.container.systemWillSleep() }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.services.container.systemDidWake() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !services.container.settings.showMenuBarExtra
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateNow }
        terminating = true
        Task {
            // Flush history and pending documents, but never hold up quitting for long.
            _ = try? await withTimeout(seconds: 2.5) { @MainActor [services] in await services.container.shutdown() }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

enum AppearanceController {
    @MainActor
    static func apply(_ pref: AppearancePreference) {
        switch pref {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
