import Foundation

/// Narrow input schema. Unknown JSON keys (including credentials and commands, and the `nodes` and
/// `edges` of the retired topology) never reach stores.
public struct Infrastructure: Decodable, Sendable {
  struct Machine: Decodable, Sendable {
    let name, host, user: String
    let port: Int
    let alias, gpu: String?
    let tags: [String]?
    let interval: Double?
  }
  let servers: [Machine]
  public static func read(_ url: URL) throws -> Infrastructure {
    guard url.isFileURL,
      (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 2_000_000
    else { throw ValidationError.invalidPath }
    return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
  }

  public func plan(
    servers existing: [ServerConfig], hosts: [SSHHost], skipConflicts: Bool
  ) throws -> ImportPlan {
    guard servers.count <= 200, !servers.isEmpty else { throw ValidationError.invalidPath }
    var result = ImportPlan(servers: existing, hosts: hosts)
    for m in servers {
      var server = ServerConfig(
        name: m.name, host: m.host, port: m.port, username: m.user, pollInterval: m.interval ?? 90,
        tags: m.tags ?? [], notes: m.gpu ?? "")
      server.sshAlias = m.alias
      server.useSystemAlias = m.alias != nil
      let valid = try server.validated()
      guard m.alias == nil || valid.sshAlias != nil else { throw ValidationError.invalidPath }
      let h = try SSHHost(
        name: m.name, host: m.host, port: m.port, username: m.user, group: "Infrastructure",
        tags: m.tags ?? [], alias: m.alias, connectViaAlias: m.alias != nil
      ).validated()
      if result.servers.contains(where: {
        $0.name == valid.name
          || ($0.host == valid.host && $0.port == valid.port && $0.username == valid.username)
      })
        || result.hosts.contains(where: {
          $0.configName == h.configName
            || ($0.host == h.host && $0.port == h.port && $0.username == h.username)
        })
      {
        guard skipConflicts else { throw ValidationError.invalidPath }
        result.skipped += 1
        continue
      }
      result.servers.append(valid)
      result.hosts.append(h)
    }
    return result
  }
}

public struct ImportPlan: Sendable {
  public fileprivate(set) var servers: [ServerConfig]
  public fileprivate(set) var hosts: [SSHHost]
  public fileprivate(set) var skipped = 0

  public func persist(to files: JSONFileStore) throws {
    let docs = try [
      ("servers.json", files.encode(servers)), ("ssh-hosts.json", files.encode(hosts)),
    ]
    var previous = [(String, Data?)]()
    do {
      for (name, content) in docs {
        try Task.checkCancellation()
        let url = files.url(name)
        let data =
          FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        try files.write(content, name)
        previous.append((name, data))
      }
    } catch {
      for (name, old) in previous.reversed() {
        if let old { try files.write(old, name) } else { files.remove(name) }
      }
      throw error
    }
  }
}
