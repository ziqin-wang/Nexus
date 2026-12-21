import Foundation

/// A short report for checking real observation, generated on this Mac and shown to the user
/// before anything is shared. It holds counts and durations only: whether collection worked,
/// how timely it was, which kinds of change were recorded and when (relative to the start),
/// duplicates, stale values, cost, and whether this process held network connections.
///
/// It never contains addresses, interface or network names, channels, signal figures, server
/// counts or traffic amounts.
public enum NetworkAcceptanceSummary {
    /// Changes listed at most; earlier ones are counted but not listed.
    static let listedGroups = 40

    /// `quality`: what quality checks sent; nil when there are none to report (simulated).
    @MainActor
    public static func text(for store: NetworkObservationStore, quality: QualitySent? = nil, now: Date) -> String {
        let start = store.cost.since ?? store.firstReadingAt ?? now
        let interval = store.refreshInterval
        let late = store.lateReadThreshold
        let used = store.intervalsUsed ?? interval...interval
        let intervalText = used.lowerBound == used.upperBound ? NXFormat.seconds(interval)
            : L("%@ to %@, changed during observation", NXFormat.seconds(used.lowerBound), NXFormat.seconds(used.upperBound))
        var lines: [String] = []
        func line(_ s: String = "") { lines.append(s) }
        func secs(_ s: TimeInterval) -> String { NXFormat.seconds(s) }

        line(L("NEXUS network observation · acceptance summary"))
        line(L("Data: %@ · observed for %@ · refresh every %@",
               store.mode == .live ? L("this Mac, read passively") : L("simulated"),
               NXFormat.duration(now.timeIntervalSince(start), units: 3), intervalText))
        line(L("Counts and durations only: no addresses, interface or network names, channels, signal figures or traffic amounts."))

        // 1. Collection
        line()
        line(L("1. Collection"))
        for s in ObservationSource.allCases {
            guard let a = store.activity[s] else {
                line("  " + L("%@: no readings", s.title))
                continue
            }
            var parts = [L("pushed %@", String(a.events)), L("read %@", String(a.reads)), L("failed %@", String(a.failed))]
            if a.unavailable > 0 {
                let reasons = a.unavailableReasons.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
                    .map { "\(reasonTitle($0.key)) \($0.value)" }.joined(separator: ", ")
                parts.append(L("without a value %@", String(a.unavailable)) + (reasons.isEmpty ? "" : " (\(reasons))"))
            }
            line("  \(s.title): " + parts.joined(separator: " · "))
        }
        if let w = store.activity[.wireless], w.reads > 0 {
            line("  " + (w.partial == 0 ? L("Wi-Fi signal strength: readable") : L("Wi-Fi signal strength missing in %@ of %@ readings", String(w.partial), String(w.reads + w.events))))
        }

        // 2. Timeliness
        line()
        line(L("2. Timeliness"))
        let d = store.delivery
        if let avg = d.average {
            line("  " + L("Source to screen: average %@, longest %@ (%@ deliveries)",
                          NXFormat.milliseconds(avg * 1000), NXFormat.milliseconds(d.longest * 1000), String(d.count)))
        } else {
            line("  " + L("Source to screen: not measured (replayed or simulated history)"))
        }
        let polled = NetworkObservationStore.polledSources.compactMap { store.activity[$0] }
        let longestGap = polled.map(\.longestReadGap).max() ?? 0
        line("  " + L("Timed reads: longest gap %@ (set to %@)", secs(longestGap), intervalText))
        let w = store.wakeRefresh
        if w.wakes > 0 {
            line("  " + L("After wake: %@ of %@ wakes fully re-read, longest %@", String(w.completed), String(w.wakes), secs(w.longest)))
            let confirmed = store.log.changes.filter { if case .readyAfterWake = $0.kind { true } else { false } }.count
            line("  " + L("Network confirmed by a system report after %@ of %@ wakes", String(confirmed), String(w.wakes)))
        }

        // 3. Changes
        line()
        let groups = store.log.groups
        line(L("3. Changes (%@ changes in %@ groups)", String(store.log.changes.count), String(groups.count)))
        if groups.isEmpty { line("  " + L("None recorded")) }
        if groups.count > listedGroups { line("  " + L("(%@ earlier groups not listed)", String(groups.count - listedGroups))) }
        for g in groups.suffix(listedGroups) {
            var kinds: [String] = []
            for c in g.changes {
                let t = c.kind.plainTitle
                if !kinds.contains(t) { kinds.append(t) }
            }
            var text = "  " + offset(g.start.timeIntervalSince(start)) + "  " + kinds.joined(separator: " · ")
            if let timing = g.timing { text += " — " + timing }
            lines.append(text)
        }

        // 4. Duplicates
        line()
        line(L("4. Duplicates"))
        let dup = duplicates(in: store.log.changes)
        line("  " + L("Repeated state changes (such as two disconnects in a row): %@", String(dup.repeatedStates)))
        line("  " + L("Same kind of change twice within a second: %@", String(dup.closePairs)))
        let unchanged = ObservationSource.allCases.compactMap { s in store.activity[s].flatMap { $0.unchanged > 0 ? "\(s.title) \($0.unchanged)" : nil } }
        line("  " + L("System pushes identical to the previous reading (not recorded as changes): %@", unchanged.isEmpty ? L("none") : unchanged.joined(separator: " · ")))

        // 5. Stale data
        line()
        line(L("5. Stale data"))
        let lateReads = polled.map(\.lateReads).reduce(0, +)
        line("  " + L("Reads later than %@: %@", secs(late), String(lateReads)))
        let staleNow: [String] = store.snapshot.isAsleep || !store.isRunning ? [] : NetworkObservationStore.polledSources.sorted { $0.rawValue < $1.rawValue }.compactMap { s in
            guard let last = store.activity[s]?.lastAt else { return nil }
            return now.timeIntervalSince(last) > late ? s.title : nil
        }
        line("  " + L("Polled sources not updated for over %@ right now: %@", secs(late), staleNow.isEmpty ? L("none") : staleNow.joined(separator: ", ")))
        if w.wakes > 0 { line("  " + L("Values from before sleep stayed up to %@ after wake", secs(w.longest))) }

        // 6. Cost
        line()
        line(L("6. Collection cost"))
        let c = store.cost
        line("  " + L("Observation code CPU: %@ in total, %@ of one core", NXFormat.milliseconds(c.observationCPU * 1000),
                      c.observationCPUPercent.map { String(format: "%.3f%%", $0) } ?? "—"))
        line("  " + L("Whole process CPU: %@ of one core (window drawing included)", c.processCPUPercent.map { String(format: "%.2f%%", $0) } ?? "—"))
        line("  " + L("Memory: %@", c.memoryFootprint.map { NXFormat.bytes($0) } ?? "—"))
        line("  " + L("Wake-ups: %@ per minute", c.wakeupsPerMinute.map { String(format: "%.1f", $0) } ?? "—"))

        // 7. Network requests
        line()
        line(L("7. Network requests"))
        if let q = quality, q.checks > 0 {
            line("  " + L("Quality checks: %@ router echoes and %@ TCP handshakes, about %@ (estimated)",
                          String(q.echoes), String(q.handshakes), NXFormat.dataAmount(q.estimatedBytes)))
        } else {
            line("  " + L("Quality checks: none sent"))
        }
        let p = c.processNetwork
        if p.samples == 0 {
            line("  " + L("This process's network sockets: not sampled yet"))
        } else if p.samplesWithSockets == 0 {
            line("  " + L("This process's network sockets: none in %@ samples", String(p.samples - p.failedSamples)))
        } else {
            line("  " + L("This process's network sockets: present in %@ of %@ samples (at most %@); connected in %@ samples (at most %@)",
                          String(p.samplesWithSockets), String(p.samples - p.failedSamples), String(p.maxSockets),
                          String(p.samplesWithConnections), String(p.maxConnections)))
        }
        if p.failedSamples > 0 { line("  " + L("Socket samples that failed: %@", String(p.failedSamples))) }
        line("  " + L("Sampled at each refresh; a connection opened and closed in between can be missed."))
        return lines.joined(separator: "\n")
    }

    static func reasonTitle(_ r: UnavailableReason) -> String {
        switch r {
        case .notPresent: L("not present")
        case .awaitingSample: L("not yet available")
        default: r.title
        }
    }

    /// "+mm:ss" or "+h:mm:ss" from the start of observation.
    static func offset(_ seconds: TimeInterval) -> String {
        let t = max(0, Int(seconds.rounded()))
        return t >= 3600 ? String(format: "+%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "+%02d:%02d", t / 60, t % 60)
    }

    /// Changes that should never follow each other: a state repeated without its opposite in
    /// between, and the same kind of change twice within a second.
    static func duplicates(in changes: [NetworkChange]) -> (repeatedStates: Int, closePairs: Int) {
        var repeated = 0, close = 0
        var connection: Bool?, awake: Bool?
        var lastOfKind: [String: Date] = [:]
        for c in changes {
            switch c.kind {
            case .connected:
                if connection == true { repeated += 1 }
                connection = true
            case .disconnected:
                if connection == false { repeated += 1 }
                connection = false
            case .sleep:
                if awake == false { repeated += 1 }
                awake = false
            case .wake:
                if awake == true { repeated += 1 }
                awake = true
            default:
                break
            }
            let key = c.kind.plainTitle
            if let previous = lastOfKind[key], c.at.timeIntervalSince(previous) < 1 { close += 1 }
            lastOfKind[key] = c.at
        }
        return (repeated, close)
    }
}

extension NetworkChange.Kind {
    /// The kind of change without any value (no interface names, channels, counts or on/off
    /// states of the network itself).
    public var plainTitle: String {
        switch self {
        case .connected: L("Connected")
        case .primaryInterface(let from, let to):
            from == nil ? L("Default route appeared") : (to == nil ? L("Default route removed") : L("Default route interface changed"))
        case .familySupport(let family, _): L("%@ availability changed", family.title)
        case .metered: L("Metered state changed")
        case .lowDataMode: L("Low Data Mode changed")
        case .wifiChannel: L("Wi-Fi channel changed")
        case .activeTunnels: L("Number of active tunnel interfaces changed")
        case .readyAfterWake: L("Network ready after wake")
        default: title(NetworkRedactor())
        }
    }
}
