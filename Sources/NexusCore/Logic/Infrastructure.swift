import Foundation

/// Narrow input schema. Unknown JSON keys (including credentials and commands) never reach stores.
public struct Infrastructure: Decodable, Sendable {
  struct Machine: Decodable, Sendable {
    let name, host, user: String
    let port: Int
    let alias, gpu: String?
    let tags: [String]?
    let interval: Double?
  }
  struct Node: Decodable, Sendable {
    let name, kind: String
    let host: String?
    let port: Int?
    let tags: [String]?
  }
  struct Link: Decodable, Sendable { let from, to: String }
  let servers: [Machine]
  let nodes: [Node]
  let edges: [Link]
  public static func read(_ url: URL) throws -> Infrastructure {
    guard url.isFileURL,
      (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 2_000_000
    else { throw ValidationError.invalidPath }
    return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
  }

  public func plan(
    servers existing: [ServerConfig], hosts: [SSHHost], topology: TopologyDocument,
    probes: [ProbeConfig], skipConflicts: Bool
  ) throws -> ImportPlan {
    guard servers.count <= 200, nodes.count <= 500, edges.count <= 2000,
      !servers.isEmpty || !nodes.isEmpty
    else { throw ValidationError.invalidPath }
    var result = ImportPlan(servers: existing, hosts: hosts, topology: topology, probes: probes)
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
    var ids = [String: UUID]()
    for n in nodes {
      let name = try InputValidator.displayName(n.name, field: "Node", maxLength: 40)
      guard name == n.name else { throw ValidationError.invalidPath }
      if result.topology.nodes.contains(where: { $0.name == name }) {
        guard skipConflicts else { throw ValidationError.invalidPath }
        result.skipped += 1
        continue
      }
      let kinds: [String: NodeKind] = [
        "local": .localDevice, "host": .remoteHost, "service": .networkService, "proxy": .endpoint,
        "custom": .custom(""),
      ]
      guard let kind = kinds[n.kind] else { throw ValidationError.invalidPath }
      let tags = try (n.tags ?? []).map(InputValidator.tag)
      let node = TopologyNode(
        name: name, kind: kind, tint: kind == .endpoint ? .violet : .blue,
        zone: tags.joined(separator: ", "))
      ids[name] = node.id
      result.topology.nodes.append(node)
      if n.host != nil || n.port != nil {
        let check = ProbeConfig(
          name: "TCP · " + name, kind: .tcp, role: .service, scope: .node(node.id),
          target: ProbeTarget(host: n.host ?? "", port: n.port), interval: 120)
        result.probes.append(try check.validated())
      }
    }
    for edge in edges {
      guard edge.from != edge.to else { throw ValidationError.invalidPath }
      guard let from = ids[edge.from], let to = ids[edge.to],
        result.topology.connect(from, to) != nil
      else {
        guard skipConflicts, nodes.contains(where: { $0.name == edge.from }),
          nodes.contains(where: { $0.name == edge.to })
        else { throw ValidationError.invalidPath }
        result.skipped += 1
        continue
      }
    }
    let layout = TopologyLayout.apply(to: result.topology)
    let offset = (topology.nodes.map { $0.position.y }.max() ?? -160) + 160
    for var node in layout.nodes.dropFirst(topology.nodes.count) {
      node.position.y += offset
      if let i = result.topology.nodes.firstIndex(where: { $0.id == node.id }) {
        result.topology.nodes[i] = node
      }
    }
    return result
  }
}

public struct ImportPlan: Sendable {
  public fileprivate(set) var servers: [ServerConfig]
  public fileprivate(set) var hosts: [SSHHost]
  public fileprivate(set) var topology: TopologyDocument
  public fileprivate(set) var probes: [ProbeConfig]
  public fileprivate(set) var skipped = 0

  public func persist(to files: JSONFileStore) throws {
    let docs = try [
      ("servers.json", files.encode(servers)), ("ssh-hosts.json", files.encode(hosts)),
      ("topology.json", files.encode(topology)), ("probes.json", files.encode(probes)),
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
