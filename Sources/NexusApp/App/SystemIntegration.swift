import SwiftUI
import AppKit
import UserNotifications
import NexusCore

/// Delivers notifications through UserNotifications. Only active inside a proper .app bundle;
/// it never asks for permission until the user enables system notifications in Settings.
final class UserNotificationDispatcher: NotificationDispatcher {
    private var available: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func requestAuthorization() async -> Bool {
        guard available else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func authorization() async -> NotificationAuthorization {
        guard available else { return .unavailable }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return .authorized
        case .denied: return .denied
        default: return .notDetermined
        }
    }

    func deliver(_ event: NexusEvent) async {
        guard available, await authorization() == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = event.simulated ? L("%@ · Simulated", event.displayTitle) : event.displayTitle
        content.body = event.displayMessage
        content.threadIdentifier = event.category.rawValue
        content.sound = event.severity == .critical ? .default : nil
        let request = UNNotificationRequest(identifier: event.id.uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

/// Opens SSH sessions in Terminal. Called only after an explicit user click in Live mode.
@MainActor
final class SystemTerminalLauncher: TerminalLauncher {
    func launch(_ request: TerminalLaunchRequest) throws {
        switch request {
        case .url(let url):
            guard url.scheme == "ssh" else { throw ValidationError.unsupportedScheme }
            NSWorkspace.shared.open(url)
        case .script(let contents):
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NEXUS-ssh", isDirectory: true)
            try DataDirectory.ensureDirectory(dir)
            let file = dir.appendingPathComponent("\(UUID().uuidString).command")
            try Data(contents.utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// Watches window visibility and app activation to set the sampling cadence.
@MainActor
final class ActivityMonitor {
    var onChange: ((ActivityLevel) -> Void)?
    private(set) var menuPanelOpen = false
    private var observers: [NSObjectProtocol] = []

    static let shared = ActivityMonitorHandle()

    func start() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.evaluate() }
            })
        }
        ActivityMonitor.shared.monitor = self
        evaluate()
    }

    func setMenuPanelOpen(_ open: Bool) {
        menuPanelOpen = open
        evaluate()
    }

    func evaluate() {
        let mainVisible = NSApp.windows.contains { w in
            w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible) && w.identifier?.rawValue.contains(AppScene.main) == true
        }
        let level: ActivityLevel
        if mainVisible && NSApp.isActive { level = .foreground }
        else if mainVisible { level = .visible }
        else if menuPanelOpen { level = .menuPanel }
        else { level = .background }
        onChange?(level)
    }
}

@MainActor
final class ActivityMonitorHandle {
    weak var monitor: ActivityMonitor?
}

enum Pasteboard {
    @MainActor
    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

enum FilePanels {
    @MainActor
    static func chooseFile(title: String, allowedExtensions: [String]? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if let exts = allowedExtensions { panel.allowedContentTypes = exts.compactMap { .init(filenameExtension: $0) } }
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor
    static func save(data: Data, suggestedName: String) -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try data.write(to: url, options: .atomic)
            DataDirectory.restrictFile(url)
            return true
        } catch {
            return false
        }
    }
}
