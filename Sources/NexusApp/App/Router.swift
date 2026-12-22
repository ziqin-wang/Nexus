import SwiftUI
import NexusCore

@MainActor
@Observable
final class Router {
    var module: AppModule = .dashboard
    var selectedServer: UUID?
    var selectedHost: UUID?
    let research = ResearchPageState()
    let subscriptions = SubscriptionPageState()
    var showPalette = false
    var showCustomizeDashboard = false
    /// Whether the sidebar is on screen; it already says which mode is active.
    var sidebarVisible = true
    /// Incremented to ask the current page to create a new item (⌘N).
    var newItemRequest = 0
    var refreshRequest = 0
    /// The network page's choices (selection, range, metric), kept while moving between modules.
    let network = NetworkPageState()

    func open(_ module: AppModule) {
        self.module = module
    }

    /// Opens the network page with an episode of the last 24 hours selected.
    func openNetwork(episode id: String? = nil) {
        if let id {
            network.range = .oneDay
            network.selection = .episode(id)
        }
        module = .network
    }

    func openTask(_ task: ResearchTask, in store: ResearchStore) {
        research.scope = store.project(named: task.project).map { .project($0.id) } ?? .experiments
        research.selection = task.id
        module = .research
    }

    func openProject(_ id: UUID) {
        research.scope = .project(id)
        research.selection = nil
        module = .research
    }

    func openSubscription(_ id: UUID) {
        subscriptions.view = .list
        subscriptions.selection = id
        module = .subscriptions
    }

    func openServer(_ id: UUID) {
        selectedServer = id
        module = .servers
    }
}

/// Lightweight transient confirmations ("Copied", "Deleted · Undo").
@MainActor
@Observable
final class ToastCenter {
    struct Toast: Identifiable {
        let id = UUID()
        var tone: Tone
        var text: String
        var undo: (@MainActor () -> Void)?
    }

    private(set) var current: Toast?
    private var dismissTask: Task<Void, Never>?

    /// With `undo` the toast stays longer and offers to take the action back.
    func show(_ text: String, tone: Tone = .good, undo: (@MainActor () -> Void)? = nil) {
        current = Toast(tone: tone, text: text, undo: undo)
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            guard await Task.pause(seconds: undo == nil ? 2.4 : 8) else { return }
            self?.current = nil
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        current = nil
    }

    /// Reports a thrown error in words.
    func fail(_ error: Error) {
        show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, tone: .warning)
    }
}

struct ToastOverlay: View {
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        VStack {
            if let t = toasts.current {
                HStack(spacing: 8) {
                    Image(systemName: t.tone.symbol).foregroundStyle(t.tone.color)
                    Text(t.text).font(NX.Font.bodyMedium).lineLimit(2)
                    if let undo = t.undo {
                        Button(L("Undo")) {
                            undo()
                            toasts.dismiss()
                        }
                        .buttonStyle(.quiet(NX.accent))
                        .keyboardShortcut("z", modifiers: .command)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, t.undo == nil ? 14 : 6)
                .padding(.vertical, t.undo == nil ? 9 : 6)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(NX.hairline))
                .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(t.id)
            }
        }
        .padding(.bottom, 20)
        .animation(.spring(duration: 0.3), value: toasts.current?.id)
    }
}
