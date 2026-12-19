import SwiftUI
import NexusCore

@MainActor
@Observable
final class Router {
    var module: AppModule = .dashboard
    var selectedServer: UUID?
    var selectedProbe: UUID?
    var selectedNode: UUID?
    var selectedHost: UUID?
    var selectedTask: UUID?
    var selectedSubscription: UUID?
    var showPalette = false
    var showCustomizeDashboard = false
    /// Incremented to ask the current page to create a new item (⌘N).
    var newItemRequest = 0
    var refreshRequest = 0

    func open(_ module: AppModule) {
        self.module = module
    }

    func openServer(_ id: UUID) {
        selectedServer = id
        module = .servers
    }
}

/// Lightweight transient confirmations ("Copied", "Saved").
@MainActor
@Observable
final class ToastCenter {
    struct Toast: Identifiable, Equatable {
        let id = UUID()
        var tone: Tone
        var text: String
    }

    private(set) var current: Toast?
    private var dismissTask: Task<Void, Never>?

    func show(_ text: String, tone: Tone = .good) {
        current = Toast(tone: tone, text: text)
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            guard await Task.pause(seconds: 2.4) else { return }
            self?.current = nil
        }
    }
}

struct ToastOverlay: View {
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        VStack {
            Spacer()
            if let t = toasts.current {
                HStack(spacing: 8) {
                    Image(systemName: t.tone.symbol).foregroundStyle(t.tone.color)
                    Text(t.text).font(NX.Font.bodyMedium)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(NX.hairline))
                .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(t.id)
            }
        }
        .padding(.bottom, 22)
        .animation(.spring(duration: 0.35), value: toasts.current)
        .allowsHitTesting(false)
    }
}
