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
    try parse(text).plan(servers: [], hosts: [], skipConflicts: false)
  }
  @Test func whitelistAndDisabled() throws {
    let result = try plan(raw)
    #expect(result.servers.count == 1 && !result.servers[0].monitoringEnabled)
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
    let duplicate = try parse(raw).plan(servers: result.servers, hosts: result.hosts, skipConflicts: true)
    #expect(duplicate.skipped == 1)
    #expect(throws: ValidationError.self) {
      _ = try parse(raw).plan(servers: result.servers, hosts: [], skipConflicts: false)
    }
    // Files from before the network redesign still list topology nodes; they are ignored.
    #expect(throws: ValidationError.self) {
      _ = try plan(#"{"servers":[],"nodes":[{"name":"A","kind":"local"}],"edges":[]}"#)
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
      at: files.url("ssh-hosts.json"), withIntermediateDirectories: false)
    #expect(throws: (any Error).self) { try preview.persist(to: files) }
    #expect(try String(contentsOf: files.url("servers.json"), encoding: .utf8) == "[]")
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
  @Test func malformedMetrics() {
    #expect(LinuxParsers.meminfo("MemTotal: 18446744073709551615 kB") == nil)
    #expect(LinuxParsers.procStatCPU("cpu 1 2 3 18446744073709551615 1") == nil)
    #expect(LinuxParsers.uptime("inf") == nil)
    #expect(LinuxParsers.loadAverage("inf 1 2") == nil)
  }
}
