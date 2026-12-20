import Foundation

/// Applies a probe's expectations to a raw observation and produces a result with an
/// explicit outcome, failed-expectation list and baseline evidence.
public enum ExpectationEvaluator {
    public static let maxObservedLength = 300

    public static func evaluate(probe: ProbeConfig, observation: ProbeObservation, scopeDescription: String, at timestamp: Date, simulated: Bool) -> ProbeResult {
        var result = ProbeResult(probeID: probe.id, timestamp: timestamp, method: observation.method, scopeDescription: scopeDescription,
                                 outcome: .success, latencyMs: observation.latencyMs, statusCode: observation.statusCode, simulated: simulated)
        if let failure = observation.failure {
            result.outcome = failure == .timeout ? .timeout : (failure == .permissionDenied ? .error : .failure)
            result.error = failure.text
            return result
        }

        let json: Any? = observation.body.flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }
        let bodyText: String? = observation.body.map { String(decoding: $0.prefix(256 * 1_024), as: UTF8.self) }
        var failed: [LocalizedText] = []

        // Default HTTP success criterion when the user did not specify status codes.
        if probe.kind == .http, !probe.expectations.contains(where: { if case .statusCodeIn = $0 { return true }; return false }) {
            if observation.statusCode == nil { failed.append(LocalizedText("No HTTP status")) }
            if let code = observation.statusCode, !(200..<400).contains(code) { failed.append(LocalizedText("HTTP %@", raw: "\(code)")) }
        }

        for expectation in probe.expectations {
            switch expectation {
            case .statusCodeIn(let codes):
                if let code = observation.statusCode, !codes.contains(code) { failed.append(LocalizedText("Status %@ not in %@", raw: "\(code)", codes.map(String.init).joined(separator: ","))) }
                if observation.statusCode == nil { failed.append(LocalizedText("No HTTP status")) }
            case .latencyBelow(let ms):
                if let l = observation.latencyMs, l >= ms { failed.append(LocalizedText("Latency %@ ms ≥ %@ ms", raw: "\(Int(l))", "\(Int(ms))")) }
            case .bodyContains(let needle):
                if !(bodyText?.contains(needle) ?? false) { failed.append(LocalizedText("Body lacks “%@”", raw: String(needle.prefix(40)))) }
            case .jsonField(let path, let comparison, let expected):
                let actual = json.flatMap { JSONPath.value(in: $0, path: path) }
                if !compare(actual, comparison, expected) {
                    if let shown = JSONPath.stringify(actual).map({ String($0.prefix(60)) }) {
                        failed.append(LocalizedText("%@ = %@", raw: path, simulated ? shown : "•••"))
                    } else {
                        failed.append(LocalizedText("%@ is missing", raw: path))
                    }
                }
            case .matchesBaseline(let path):
                let observed: String?
                if probe.kind == .dns {
                    observed = observation.answer
                } else if let path {
                    observed = json.flatMap { JSONPath.stringify(JSONPath.value(in: $0, path: path)) }
                } else {
                    observed = bodyText?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                result.observedValue = simulated ? observed.map { String($0.prefix(maxObservedLength)) } : nil
                result.baselineChecked = true
                if let baseline = probe.baseline {
                    if let observed {
                        let matched = observed.trimmingCharacters(in: .whitespacesAndNewlines) == baseline.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.baselineMatched = matched
                        if !matched { failed.append(LocalizedText("Differs from baseline")) }
                    } else {
                        // Nothing to compare: neither a match nor a mismatch.
                        result.baselineMatched = nil
                        failed.append(LocalizedText("Evidence unavailable in response"))
                    }
                } else {
                    result.baselineMatched = nil
                    failed.append(LocalizedText("No baseline configured"))
                }
            case .resolves:
                if observation.answer?.isEmpty ?? true { failed.append(LocalizedText("No addresses returned")) }
            }
        }
        if probe.kind == .dns, result.observedValue == nil { result.observedValue = observation.answer.map { String($0.prefix(maxObservedLength)) } }

        result.failures = failed
        result.outcome = failed.isEmpty ? .success : .failure
        return result
    }

    static func compare(_ actual: Any?, _ comparison: Comparison, _ expected: String) -> Bool {
        let actualString = JSONPath.stringify(actual)
        switch comparison {
        case .exists: return actual != nil && !(actual is NSNull)
        case .equals: return actualString == expected
        case .notEquals: return actualString != expected
        case .contains: return actualString?.contains(expected) ?? false
        case .greaterThan, .lessThan:
            guard let a = actualString.flatMap(Double.init), let e = Double(expected) else { return false }
            return comparison == .greaterThan ? a > e : a < e
        }
    }
}
