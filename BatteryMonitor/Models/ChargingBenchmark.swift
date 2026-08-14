import Foundation

struct ChargingBenchmarkCatalog: Codable, Equatable {
    let schemaVersion: Int
    let cohorts: [ChargingBenchmarkCohort]

    static let minimumParticipants = 30

    static func bundled(bundle: Bundle = .main) -> ChargingBenchmarkCatalog {
        let url: URL? = {
#if BATTERYMONITOR_TESTKIT
            if let root = ProcessInfo.processInfo.environment["BATTERYMONITOR_TEST_RESOURCE_ROOT"] {
                return URL(fileURLWithPath: root, isDirectory: true)
                    .appendingPathComponent("ChargingBenchmarkCatalog.json")
            }
#endif
            return bundle.url(forResource: "ChargingBenchmarkCatalog", withExtension: "json")
        }()
        guard let url,
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Self.self, from: data) else {
            return .init(schemaVersion: 1, cohorts: [])
        }
        return catalog
    }

    func evaluate(
        estimate: ChargeSpeedEstimate?,
        modelIdentifier: String,
        currentPercent: Int,
        systemLoadWatts: Double?
    ) -> ChargingBenchmarkResult {
        guard let estimate else {
            return .init(state: .unavailable, cohortID: nil, percentile: nil)
        }
        guard estimate.source == .measured else {
            return .init(state: .estimatedLocked, cohortID: nil, percentile: nil)
        }
        guard let systemLoadWatts,
              let cohort = cohorts.first(where: {
                  $0.modelIdentifier == modelIdentifier
                    && $0.socRange.contains(Double(currentPercent))
                    && $0.systemLoadRangeWatts.contains(systemLoadWatts)
              }),
              cohort.independentParticipants >= Self.minimumParticipants,
              cohort.hasValidMetadata,
              cohort.hasValidPercentiles else {
            return .init(state: .insufficientSample, cohortID: nil, percentile: nil)
        }

        let points = cohort.percentiles.sorted { $0.percentile < $1.percentile }
        let rate = estimate.percentPerMinute
        if rate >= (points.last?.percentPerMinute ?? .infinity) {
            return .init(state: .topFive, cohortID: cohort.id, percentile: 95)
        }

        let interpolated: Double = {
            guard let upperIndex = points.firstIndex(where: { rate < $0.percentPerMinute }) else {
                return 95
            }
            guard upperIndex > 0 else { return Double(points[0].percentile) }
            let lower = points[upperIndex - 1]
            let upper = points[upperIndex]
            let span = upper.percentPerMinute - lower.percentPerMinute
            guard span > 0 else { return Double(lower.percentile) }
            let fraction = (rate - lower.percentPerMinute) / span
            return Double(lower.percentile)
                + fraction * Double(upper.percentile - lower.percentile)
        }()
        let percentile = min(95, max(5, Int((interpolated / 5).rounded()) * 5))
        let state: ChargingBenchmarkState
        if percentile < 25 {
            state = .belowCommon
        } else if percentile <= 50 {
            state = .commonRange
        } else {
            state = .exceeded(percentile)
        }
        return .init(state: state, cohortID: cohort.id, percentile: percentile)
    }
}

struct ChargingBenchmarkCohort: Codable, Equatable {
    let id: String
    let dataVersion: String
    let methodVersion: String
    /// The catalog build must collapse every participant to one session median
    /// before cohort percentiles are calculated, preventing frequent users from
    /// receiving extra weight.
    let participantAggregation: String
    let source: String
    let collectedAt: String
    let modelIdentifier: String
    let socRange: ChargingBenchmarkRange
    let systemLoadRangeWatts: ChargingBenchmarkRange
    let independentParticipants: Int
    let percentiles: [ChargingBenchmarkPercentile]

    var hasValidMetadata: Bool {
        !id.isEmpty
            && !dataVersion.isEmpty
            && !methodVersion.isEmpty
            && participantAggregation == "one-session-median-per-participant"
            && !source.isEmpty
            && !collectedAt.isEmpty
            && !modelIdentifier.isEmpty
            && socRange.isValid
            && systemLoadRangeWatts.isValid
    }

    var hasValidPercentiles: Bool {
        let sorted = percentiles.sorted { $0.percentile < $1.percentile }
        let expected = Array(stride(from: 5, through: 95, by: 5))
        guard sorted.map(\.percentile) == expected,
              sorted.allSatisfy({ $0.percentPerMinute.isFinite && $0.percentPerMinute > 0 }) else {
            return false
        }
        return zip(sorted, sorted.dropFirst()).allSatisfy {
            $0.0.percentPerMinute < $0.1.percentPerMinute
        }
    }
}

struct ChargingBenchmarkRange: Codable, Equatable {
    let lowerBound: Double
    let upperBound: Double

    var isValid: Bool {
        lowerBound.isFinite && upperBound.isFinite && lowerBound < upperBound
    }

    func contains(_ value: Double) -> Bool {
        value >= lowerBound && value < upperBound
    }
}

struct ChargingBenchmarkPercentile: Codable, Equatable {
    let percentile: Int
    let percentPerMinute: Double
}

enum ChargingBenchmarkState: Equatable {
    case unavailable
    case estimatedLocked
    case insufficientSample
    case belowCommon
    case commonRange
    case exceeded(Int)
    case topFive
}

struct ChargingBenchmarkResult: Equatable {
    let state: ChargingBenchmarkState
    let cohortID: String?
    let percentile: Int?
}
