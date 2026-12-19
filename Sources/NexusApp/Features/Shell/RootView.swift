import SwiftUI
import NexusCore

struct RootView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var router = router
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 300)
        } detail: {
            ModuleHost(module: router.module)
                .id(container.workspace.mode)
        }
        .frame(minWidth: 980, minHeight: 640)
        .overlay { ToastOverlay() }
        .overlay {
            if router.showPalette {
                CommandPalette(isPresented: $router.showPalette)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.easeOut(duration: 0.14), value: router.showPalette)
        .environment(\.locale, container.settings.language.locale)
        .onChange(of: container.settings.appearance) { _, new in AppearanceController.apply(new) }
        .onAppear { ActivityMonitor.shared.monitor?.evaluate() }
    }
}

struct ModuleHost: View {
    var module: AppModule
    @Environment(AppContainer.self) private var container

    var body: some View {
        Group {
            if !container.settings.isEnabled(module) {
                ModuleDisabledView(module: module)
            } else {
                switch module {
                case .dashboard: DashboardView()
                case .localMonitor: LocalMonitorView()
                case .servers: ServersView()
                case .network: NetworkView()
                case .ssh: SSHView()
                case .research: ResearchView()
                case .aiUsage: AIUsageView()
                case .subscriptions: SubscriptionsView()
                case .notifications: NotificationsView()
                case .settings: SettingsView(embedded: true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NX.canvas)
    }
}

struct ModuleDisabledView: View {
    var module: AppModule
    @Environment(AppContainer.self) private var container

    var body: some View {
        EmptyStateView(symbol: module.symbol, title: L("%@ is turned off", module.title),
                       message: L("This module is disabled, so it collects nothing and uses no resources.")) {
            Button(L("Turn On")) {
                container.settingsStore.update { $0.disabledModules.remove(module) }
                container.applyModuleSettings()
            }
            .buttonStyle(.borderedProminent)
        }
        .navigationTitle(module.title)
    }
}

/// Page header shared by modules: native title plus a simulation badge in the toolbar.
struct ModeToolbarBadge: ToolbarContent {
    @Environment(AppContainer.self) private var container

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if container.mode == .simulation {
                SimulatedBadge()
            }
        }
    }
}
