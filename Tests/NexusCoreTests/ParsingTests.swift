import Foundation
import Testing
@testable import NexusCore

@Suite("Linux & nvidia-smi parsing")
struct ParsingTests {
    @Test func procStatUsage() throws {
        let a = try #require(LinuxParsers.procStatCPU("cpu  100 0 100 800 0 0 0 0 0 0"))
        let b = try #require(LinuxParsers.procStatCPU("cpu  200 0 200 1000 0 0 0 0 0 0"))
        #expect(a.total == 1_000)
        let usage = try #require(LinuxParsers.cpuUsage(from: a, to: b))
        #expect(abs(usage - 0.5) < 0.0001)
    }

    @Test func procStatRejectsGarbage() {
        #expect(LinuxParsers.procStatCPU("cpu0 1 2 3 4") == nil)
        #expect(LinuxParsers.procStatCPU("garbage") == nil)
        #expect(LinuxParsers.procStatCPU("cpu a b c d") == nil)
        let a = LinuxParsers.CPUTicks(busy: 10, total: 100)
        #expect(LinuxParsers.cpuUsage(from: a, to: a) == nil, "no elapsed ticks → no fabricated value")
    }

    @Test func meminfoUsesAvailable() throws {
        let text = "MemTotal:       16384000 kB\nMemFree:         1000000 kB\nMemAvailable:    8192000 kB\nBuffers: 1 kB\n"
        let m = try #require(LinuxParsers.meminfo(text))
        #expect(m.total == 16_384_000 * 1_024)
        #expect(m.used == (16_384_000 - 8_192_000) * 1_024)
    }

    @Test func dfLoadUptimeModel() throws {
        let df = "Filesystem     1024-blocks      Used Available Capacity Mounted on\n/dev/sda1        1000000    250000    750000      25% /\n"
        let d = try #require(LinuxParsers.diskUsage(df))
        #expect(d.total == 1_000_000 * 1_024 && d.used == 250_000 * 1_024)
        let l = try #require(LinuxParsers.loadAverage("0.52 0.58 0.59 1/467 12345"))
        #expect(l.one == 0.52 && l.fifteen == 0.59)
        #expect(LinuxParsers.uptime("350735.47 234388.90") == 350_735.47)
        #expect(LinuxParsers.cpuModel("processor : 0\nmodel name\t: AMD EPYC 7763 64-Core Processor\n") == "AMD EPYC 7763 64-Core Processor")
        #expect(LinuxParsers.loadAverage("-1 2 3") == nil)
    }

    @Test func nvidiaSmiWithUnsupportedFields() {
        let csv = """
        0, NVIDIA A100-SXM4-80GB, GPU-aaa, 97, 72000, 81920, 66, 351.20, 400.00
        1, NVIDIA A100-SXM4-80GB, GPU-bbb, [N/A], 1024, 81920, [N/A], [Not Supported], 400.00
        bogus line
        """
        let gpus = LinuxParsers.nvidiaGPUs(csv)
        #expect(gpus.count == 2)
        #expect(gpus[0].utilization == 97 && gpus[0].powerDrawW == 351.2)
        #expect(gpus[1].utilization == nil, "N/A must stay unknown, not become 0")
        #expect(gpus[1].temperatureC == nil && gpus[1].powerDrawW == nil)
        let procs = LinuxParsers.nvidiaProcesses("GPU-bbb, 4242, /usr/bin/python3, 1000\nGPU-zzz, 7, x, 5", gpus: gpus)
        #expect(procs.count == 2)
        #expect(procs[0].gpuIndex == 1 && procs[0].processName == "python3")
        #expect(procs[1].gpuIndex == nil)
    }

    @Test func fullSnapshotFromSections() {
        let out = """
        @@NEXUS:CPU
        cpu  100 0 100 800 0 0 0 0
        cpu  150 0 150 900 0 0 0 0
        @@NEXUS:NPROC
        64
        @@NEXUS:MODEL
        model name : Test Xeon
        @@NEXUS:MEM
        MemTotal: 1000 kB
        MemAvailable: 250 kB
        @@NEXUS:DISK
        Filesystem 1024-blocks Used Available Capacity Mounted
        /dev/x 100 60 40 60% /
        @@NEXUS:LOAD
        1.0 2.0 3.0 1/2 3
        @@NEXUS:UPTIME
        100.0 50.0
        @@NEXUS:GPU
        NEXUS_NO_GPU
        """
        let s = LinuxParsers.snapshot(from: out, timestamp: Date(timeIntervalSince1970: 0), includeProcesses: true)
        #expect(s.cpuUsage == 0.5)
        #expect(s.cpuCores == 64 && s.cpuModel == "Test Xeon")
        #expect(s.memoryUsed == 750 * 1_024)
        #expect(s.diskFraction == 0.6)
        #expect(s.gpuAvailability == .notDetected && s.gpus.isEmpty)
        #expect(s.gpuProcesses == nil)
    }

    @Test func jsonPath() {
        let json: Any = ["data": ["items": [["name": "a"], ["name": "b"]], "ok": true, "n": 3]]
        #expect(JSONPath.stringify(JSONPath.value(in: json, path: "data.items[1].name")) == "b")
        #expect(JSONPath.stringify(JSONPath.value(in: json, path: "$.data.ok")) == "true")
        #expect(JSONPath.stringify(JSONPath.value(in: json, path: "data.n")) == "3")
        #expect(JSONPath.value(in: json, path: "data.items[9].name") == nil)
        #expect(JSONPath.parse("a..b") == nil)
        #expect(JSONPath.parse("a[x]") == nil)
    }
}
