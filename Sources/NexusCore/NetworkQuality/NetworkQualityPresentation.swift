import Foundation

// How measured quality appears on the chain, in the inspector and in compact forms.

extension NetworkStage {
    /// The passive chain, with measured latency on the router and internet stages.
    public static func chain(_ s: NetworkSnapshot, quality q: NetworkQualitySummary, redactor: NetworkRedactor) -> [NetworkStage] {
        chain(s, redactor: redactor).map { stage in
            var out = stage
            switch stage.id {
            case .router: out.apply(q.router, lane: .router, viaTunnel: false)
            case .internet: out.apply(q.internet, lane: .internet, viaTunnel: q.viaTunnel)
            default: break
            }
            return out
        }
    }

    private mutating func apply(_ reading: QualityReading, lane: QualityLane, viaTunnel: Bool) {
        switch reading {
        case .paused(.answeredOnThisMac):
            value = L("Not measurable")
            caption = L("Answered by the tunnel on this Mac")
            condition = .notChecked
        case .off, .paused:
            break
        case .measuring:
            value = L("Measuring…")
            condition = .waiting
        case .silent:
            value = L("No echo replies")
            caption = L("Many routers ignore echoes")
            condition = .notChecked
        case .measured(let stats, let grade):
            value = stats.median.map(NXFormat.milliseconds) ?? L("No answer")
            var parts = [grade.title]
            if lane == .internet, viaTunnel { parts.append(L("Via tunnel")) }
            if lane == .router {
                parts.append(L("Loss %@", NXFormat.share(stats.unansweredShare)))
            } else if stats.answered < stats.attempts {
                parts.append(L("%@ unanswered", NXFormat.share(stats.unansweredShare)))
            }
            caption = parts.joined(separator: " · ")
            condition = grade == .good ? .normal : .attention
        }
    }
}

extension NetworkFact {
    /// Inspector facts: measured quality first, then the passive readings.
    public static func facts(for stage: NetworkStage.ID, in s: NetworkSnapshot, quality q: NetworkQualitySummary, redactor: NetworkRedactor) -> [NetworkFact] {
        let passive = facts(for: stage, in: s, redactor: redactor)
        switch stage {
        case .router: return quality(.router, q) + passive
        case .internet: return quality(.internet, q) + passive
        default: return passive
        }
    }

    static func quality(_ lane: QualityLane, _ q: NetworkQualitySummary) -> [NetworkFact] {
        let every = L("one every %@ s", String(Int(q.interval)))
        switch q.reading(lane) {
        case .off:
            return [NetworkFact("q-off", L("Latency"), L("Not checked"),
                                note: lane == .router
                                    ? L("Quality checks are off. When on, NEXUS sends the router one ICMP echo every 10 seconds.")
                                    : L("Quality checks are off. When on, NEXUS completes a TCP handshake with each reference target you confirm every 10 seconds, without sending any content."))]
        case .paused(let pause):
            let note: String? = switch pause {
            case .routerBehindTunnel: L("The default route goes through a tunnel interface, so the router listed belongs to the tunnel. The router is checked only when a physical link carries the default route.")
            case .answeredOnThisMac: L("Through the tunnel, handshakes complete in under 3 ms, which means software on this Mac answers them itself. They say nothing about the internet, so they are not graded or recorded.")
            default: nil
            }
            return [NetworkFact("q-paused", L("Latency"), pause.title, note: note)]
        case .measuring:
            return [NetworkFact("q-measuring", L("Latency"), L("Measuring…"), note: L("Graded after three rounds on this network; the first runs once the network has settled."))]
        case .silent:
            return [NetworkFact("q-silent", L("Echo replies"), L("None"),
                                note: L("The router has not answered any ICMP echo on this network. Many routers ignore them; this says nothing about the internet."))]
        case .measured(let stats, let grade):
            var median = L("Median of the last 5 minutes. ")
            if lane == .internet { median += L("Each round counts the fastest reference. ") }
            var out = [NetworkFact("q-latency", L("Latency"), "\(stats.median.map(NXFormat.milliseconds) ?? L("No answer")) · \(grade.title)",
                                   note: median + QualityGrade.scale(lane))]
            if lane == .internet, q.viaTunnel {
                out.append(NetworkFact("q-tunnel", L("Route"), L("Via tunnel interface"),
                                       note: L("The default route goes through a tunnel interface, and so do these handshakes. If the tunnel completes them itself, the latency covers only the way to the tunnel.")))
            }
            out.append(NetworkFact("q-jitter", L("Jitter"), stats.jitter.map(NXFormat.milliseconds) ?? "—",
                                   note: L("Average change between consecutive answers.")))
            out.append(NetworkFact("q-p95", L("95th percentile"), stats.p95.map(NXFormat.milliseconds) ?? "—"))
            if lane == .router {
                out.append(NetworkFact("q-loss", L("Loss"), L("%@ · %@ of %@ unanswered", NXFormat.share(stats.unansweredShare), String(stats.attempts - stats.answered), String(stats.attempts)),
                                       note: L("ICMP echo to the router, %@.", every)))
            } else {
                out.append(NetworkFact("q-answered", L("Answered"), L("%@ of %@ rounds", String(stats.answered), String(stats.attempts)),
                                       note: L("A round counts as unanswered only when no reference answered. TCP handshakes, %@.", every)))
                for t in q.targets {
                    out.append(NetworkFact("q-target-\(t.id)", t.target.display,
                                           L("%@ · %@/%@", t.stats.median.map(NXFormat.milliseconds) ?? L("No answer"), String(t.stats.answered), String(t.stats.attempts))))
                }
            }
            return out
        }
    }
}

extension NXFormat {
    /// A share as a whole percentage ("0%", "12%"); below 1 % but above zero shows "<1%".
    public static func share(_ fraction: Double) -> String {
        if fraction <= 0 { return "0%" }
        if fraction < 0.01 { return "<1%" }
        return "\(Int((fraction * 100).rounded()))%"
    }
}
