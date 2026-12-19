import SwiftUI
import NexusCore

/// Maps network status semantics to presentation. Each state has a distinct label;
/// none of them is ever shown as "verified" unless the evaluator says so.
extension ProbeHealth {
    var tone: Tone {
        switch self {
        case .passing: .good
        case .failing: .warning
        case .down: .critical
        case .unknown: .neutral
        case .paused: .paused
        }
    }
}

extension NodeReachability {
    var tone: Tone {
        switch self {
        case .online: .good
        case .unreachable: .critical
        case .unknown: .neutral
        case .paused: .paused
        }
    }

    var title: String {
        switch self {
        case .online: L("Online")
        case .unreachable: L("Unreachable")
        case .unknown: L("Unknown")
        case .paused: L("Paused")
        }
    }

    func detail(now: Date = Date()) -> String {
        switch self {
        case .online(let at): L("A reachability check passed %@.", NXFormat.relative(at, now: now))
        case .unreachable(let since, let n): since.map { L("%@ consecutive failures since %@.", n, NXFormat.relative($0, now: now)) } ?? L("%@ consecutive failures.", n)
        case .unknown(let reason): reason
        case .paused: L("Checks are paused.")
        }
    }
}

extension ServiceHealth {
    var tone: Tone {
        switch self {
        case .healthy: .good
        case .abnormal: .critical
        case .unknown: .neutral
        case .paused: .paused
        }
    }

    var title: String {
        switch self {
        case .healthy: L("Service healthy")
        case .abnormal: L("Service abnormal")
        case .unknown: L("Service unknown")
        case .paused: L("Paused")
        }
    }

    func detail(now: Date = Date()) -> String {
        switch self {
        case .healthy(let at): L("All service checks passing (last %@).", NXFormat.relative(at, now: now))
        case .abnormal(let r): r
        case .unknown(let r): r
        case .paused: L("Checks are paused.")
        }
    }
}

extension EndToEndState {
    var tone: Tone {
        switch self {
        case .succeeded: .good
        case .failed: .critical
        case .unknown: .neutral
        case .paused: .paused
        }
    }

    var title: String {
        switch self {
        case .succeeded: L("End-to-end succeeded")
        case .failed: L("End-to-end failed")
        case .unknown: L("End-to-end unknown")
        case .paused: L("Paused")
        }
    }

    func detail(now: Date = Date()) -> String {
        switch self {
        case .succeeded(let at): L("Last success %@.", NXFormat.relative(at, now: now))
        case .failed(let r, let at): "\(r) (\(NXFormat.relative(at, now: now)))"
        case .unknown(let r): r
        case .paused: L("Checks are paused.")
        }
    }
}

extension PathVerification {
    var tone: Tone {
        switch self {
        case .verified: .good
        case .unverified: .neutral
        case .unknown: .neutral
        case .paused: .paused
        }
    }

    var title: String {
        switch self {
        case .verified: L("Path verified")
        case .unverified: L("Path not verified")
        case .unknown: L("Verification pending")
        case .paused: L("Paused")
        }
    }

    var symbol: String {
        switch self {
        case .verified: "checkmark.seal.fill"
        case .unverified: "seal"
        case .unknown: "hourglass"
        case .paused: "pause.circle"
        }
    }

    func detail(now: Date = Date()) -> String {
        switch self {
        case .verified(let e, let at): L("%@ %@. This is independent evidence that traffic used the configured path.", e, NXFormat.relative(at, now: now))
        case .unverified(let r): r
        case .unknown(let r): r
        case .paused: L("Checks are paused.")
        }
    }
}

/// A labelled status row with explicit semantics, used in inspectors.
struct SemanticStatusRow: View {
    var label: String
    var tone: Tone
    var title: String
    var detail: String
    var symbol: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased()).font(.system(size: 9.5, weight: .semibold)).tracking(0.4).foregroundStyle(NX.textTertiary)
            HStack(spacing: 6) {
                Image(systemName: symbol ?? tone.symbol).foregroundStyle(tone.color).font(.system(size: 12, weight: .semibold))
                Text(title).font(NX.Font.bodyMedium)
            }
            Text(detail).font(NX.Font.caption).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(NX.track.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
