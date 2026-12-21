import NexusCore
import SwiftUI

struct InfrastructureSheet: View {
  @Environment(AppContainer.self) private var container
  @Environment(\.dismiss) private var dismiss
  @State private var source: Infrastructure?
  @State private var skip = true
  @State private var error: String?
  @State private var busy = false
  private var workspace: Workspace { container.workspace }
  private var plan: ImportPlan? {
    try? source?.plan(
      servers: workspace.servers.servers, hosts: workspace.ssh.hosts, skipConflicts: skip)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(L("Import servers")).font(.title2.bold())
      Text(L("Servers map to SSH and monitoring. Only listed fields are imported; monitoring starts paused."))
        .foregroundStyle(.secondary)
      HStack {
        Button(L("Choose JSON…")) {
          if let url = FilePanels.chooseFile(
            title: L("Choose infrastructure file"), allowedExtensions: ["json"])
          {
            read(url)
          }
        }
        Button(L("Load local conversion")) {
          read(container.directory.root.appendingPathComponent("Imports/Infrastructure.json"))
        }
        Spacer()
        Toggle(L("Skip conflicts and duplicates"), isOn: $skip)
      }
      let preview = plan
      if let preview {
        let servers = preview.servers.dropFirst(workspace.servers.servers.count)
        Text(L("New servers %@ · Skipped %@", servers.count, preview.skipped))
        List {
          ForEach(Array(servers)) { server in
            Label(
              "\(server.name)  ·  \(server.username)@\(server.host)  ·  \(server.port)",
              systemImage: "server.rack")
          }
        }
      } else {
        ContentUnavailableView(
          source == nil ? L("Select a file for preview") : L("Conflicting or invalid fields"),
          systemImage: "tray.and.arrow.down")
      }
      if let error { Text(error).foregroundStyle(.red) }
      HStack {
        Button(L("Cancel"), role: .cancel) { dismiss() }
        Spacer()
        Button(L("Confirm import")) {
          if let preview { apply(preview) }
        }.buttonStyle(.borderedProminent).disabled(
          preview == nil || preview?.servers.count == workspace.servers.servers.count
        )
      }
    }.padding(24).frame(width: 640, height: 540).disabled(busy).interactiveDismissDisabled(busy)
  }
  private func read(_ url: URL) {
    busy = true
    Task {
      source = try? await Task.detached { try Infrastructure.read(url) }.value
      error = source == nil ? L("Unreadable or invalid file") : nil
      busy = false
    }
  }
  private func apply(_ preview: ImportPlan) {
    guard container.mode == .live else { return }
    busy = true
    let files = JSONFileStore(directory: container.directory.workspace(.live))
    Task {
      defer { busy = false }
      await container.writer.flush()
      do {
        try await Task.detached { try preview.persist(to: files) }.value
        workspace.servers.replaceAll(preview.servers)
        workspace.ssh.replaceAll(preview.hosts)
        container.applyModuleSettings()
        dismiss()
      } catch { self.error = L("Write failed. Check permissions and free space.") }
    }
  }
}
