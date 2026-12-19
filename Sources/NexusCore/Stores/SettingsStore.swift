import Foundation
import Observation

@MainActor
@Observable
public final class SettingsStore {
    public private(set) var settings: AppSettings
    @ObservationIgnored private let directory: DataDirectory
    @ObservationIgnored private let writer: DocumentWriter

    public init(directory: DataDirectory, writer: DocumentWriter) {
        self.directory = directory
        self.writer = writer
        let store = JSONFileStore(directory: directory.root)
        do {
            settings = try store.load(AppSettings.self, "settings.json") ?? AppSettings()
        } catch {
            NXLog.storage.error("Settings unreadable; using defaults")
            settings = AppSettings()
        }
        NXLocalization.shared.language = settings.language
    }

    public func update(_ mutate: (inout AppSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        guard copy != settings else { return }
        settings = copy
        if NXLocalization.shared.language != copy.language { NXLocalization.shared.language = copy.language }
        persist()
    }

    public func persist() {
        guard let data = try? JSONFileStore.encoder().encode(settings) else { return }
        let url = directory.settingsURL, writer = self.writer
        Task { await writer.enqueue(data, to: url) }
    }

    public func resetToDefaults() {
        var fresh = AppSettings()
        fresh.mode = .simulation
        fresh.language = settings.language
        settings = fresh
        persist()
    }
}
