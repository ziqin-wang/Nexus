import Foundation
import Testing

@testable import NexusCore

@Suite struct InfrastructureTests {
  let raw =
    #"{"servers":[{"name":"Test","alias":"test","host":"server.example","port":22,"user":"lab","password":"NEVER_STORE","monitoringEnabled":true}],"nodes":[{"name":"A","kind":"local"},{"name":"B","kind":"proxy","host":"node.example","port":80,"token":"NEVER_STORE","enabled":true}],"edges":[{"from":"A","to":"B"}]}"#
  func parse(_ raw: String) throws -> Infrastructure {
    try JSONDecoder().decode(Infrastructure.self, from: Data(raw.utf8))
  }
  func plan(_ text: String) throws -> ImportPlan {
    try parse(text).plan(
      servers: [], hosts: [], topology: TopologyDocument(name: "Test"), probes: [],
      skipConflicts: false)
  }
  @Test func whitelistAndDisabled() throws {
    let result = try plan(raw)
    #expect(
      result.probes.count == 1 && !result.probes[0].enabled && !result.servers[0].monitoringEnabled)
    let args = try SSHInvocation.monitoringArguments(
      server: result.servers[0], knownHostsPath: "/tmp/example")
    #expect(
      args.contains("StrictHostKeyChecking=yes") && args.contains("test")
        && !args.contains("server.example"))
    let files = JSONFileStore(directory: makeTempDirectory())
    try result.persist(to: files)
    for path in try FileManager.default.contentsOfDirectory(
      at: files.directory, includingPropertiesForKeys: nil)
    {
      #expect(try !String(contentsOf: path, encoding: .utf8).contains("NEVER_STORE"))
    }
    let duplicate = try parse(raw).plan(
      servers: result.servers, hosts: result.hosts, topology: result.topology,
      probes: result.probes, skipConflicts: true)
    #expect(duplicate.skipped == 4 && duplicate.probes.count == 1)
    #expect(throws: ValidationError.self) {
      _ = try parse(raw).plan(
        servers: result.servers, hosts: [], topology: result.topology, probes: [],
        skipConflicts: false)
    }
  }
  @Test func badInputCancelAndRollback() throws {
    #expect(throws: (any Error).self) { _ = try plan("{") }
    #expect(throws: ValidationError.self) {
      _ = try plan(raw.replacingOccurrences(of: "server.example", with: "-oBad"))
    }
    let dir = makeTempDirectory()
    let files = JSONFileStore(directory: dir)
    let preview = try plan(raw)
    #expect(!FileManager.default.fileExists(atPath: files.url("servers.json").path))
    try files.write(Data("[]".utf8), "servers.json")
    try FileManager.default.createDirectory(
      at: files.url("topology.json"), withIntermediateDirectories: false)
    #expect(throws: (any Error).self) { try preview.persist(to: files) }
    #expect(try String(contentsOf: files.url("servers.json"), encoding: .utf8) == "[]")
    #expect(!FileManager.default.fileExists(atPath: files.url("ssh-hosts.json").path))
  }
  @Test func classifiedFailures() {
    #expect(
      SSHInvocation.classify(.init(status: 255, stdout: "", stderr: "Permission denied"))
        == .authentication)
    #expect(SSHInvocation.classify(.init(status: 255, stdout: "", stderr: "Timed out")) == .timeout)
    #expect(
      SSHInvocation.classify(.init(status: 255, stdout: "", stderr: "No route"))
        == .unreachable("SSH"))
  }
}

extension InfrastructureTests {
  @Test func realBaselineDoesNotProvePath() {
    let p = ProbeConfig(
      name: "Endpoint", kind: .http, role: .endToEnd, scope: .path([UUID(), UUID()]),
      target: ProbeTarget(host: "service.example", url: "https://service.example"),
      expectations: [.matchesBaseline(path: nil)], baseline: "ok", verifiesPath: true, enabled: true
    )
    let result = ExpectationEvaluator.evaluate(
      probe: p,
      observation: ProbeObservation(statusCode: 200, body: Data("ok".utf8), method: "test"),
      scopeDescription: "test", at: .now, simulated: false)
    #expect(result.baselineMatched == true && result.observedValue == nil)
    let state = NetworkStatusEvaluator.pathStatus(
      probes: [p], results: [p.id: [result]], paused: false, now: .now)
    guard case .unverified = state.verification else {
      Issue.record("baseline alone")
      return
    }
    var changed = p
    changed.target.url = "https://different.example"
    #expect(LiveProbeProvider.secretKey(for: p) != LiveProbeProvider.secretKey(for: changed))
  }

  @Test func malformedMetrics() {
    #expect(LinuxParsers.meminfo("MemTotal: 18446744073709551615 kB") == nil)
    #expect(LinuxParsers.procStatCPU("cpu 1 2 3 18446744073709551615 1") == nil)
    #expect(LinuxParsers.uptime("inf") == nil)
    #expect(LinuxParsers.loadAverage("inf 1 2") == nil)
  }
}

extension InfrastructureTests {
  @Test func failedIPv6AndDNSProbes() {
    for (kind, failure) in [
      (ProbeKind.tcp, ProbeObservation.Failure.unreachable("IPv6")),
      (.dns, .resolutionFailed("DNS error")),
    ] {
      let probe = ProbeConfig(
        name: "Sample", kind: kind, role: .reachability, scope: .standalone,
        target: ProbeTarget(host: "device.example", port: kind == .tcp ? 80 : nil), ipFamily: .ipv6,
        failureThreshold: 1, enabled: true)
      let result = ExpectationEvaluator.evaluate(
        probe: probe,
        observation: ProbeObservation(failure: failure, method: "fixture"),
        scopeDescription: "fixture", at: .now, simulated: true)
      #expect(result.outcome == .failure && result.baselineMatched == nil)
      guard case .down = NetworkStatusEvaluator.health(of: probe, results: [result], paused: false)
      else {
        Issue.record("Failure did not reach threshold")
        return
      }
    }
  }
}
