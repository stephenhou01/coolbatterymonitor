import Foundation

/// One observed battery-capacity discharge rate. The value is expressed as
/// percentage points per minute, but it is measured from the battery gauge's mAh
/// counter rather than differenced from the rounded 0...100 user percentage.
struct BatteryDischargeRatePoint: Identifiable, Equatable {
    let timestamp: Date
    let percentPerMinute: Double
    let olderCapacityMilliampHours: Int
    let newerCapacityMilliampHours: Int
    let fullChargeCapacityMilliampHours: Int
    let windowSeconds: TimeInterval
    let segmentID: Int
    let sampleCount: Int

    var id: Date { timestamp }
}

/// Product state for the overview card. Keeping the reason alongside the value
/// lets the UI distinguish "still collecting" from a machine that is charging
/// or one whose gauge does not expose the capacity fields.
enum BatteryDischargeRateState: Equatable {
    case measured(BatteryDischargeRatePoint)
    case collecting
    case notDischarging
    case unavailable

    var measuredPoint: BatteryDischargeRatePoint? {
        guard case let .measured(point) = self else { return nil }
        return point
    }
}

/// Builds five-minute, capacity-counter-based discharge rates from the existing
/// realtime telemetry. It never falls back to current or power: that would be an
/// instantaneous estimate, not the capacity change the product promises.
enum BatteryDischargeRate {
    static let targetWindowSeconds: TimeInterval = 5 * 60
    static let minimumWindowSeconds: TimeInterval = 4 * 60
    static let maximumWindowSeconds: TimeInterval = 7 * 60

    /// The raw sampler normally arrives every ten seconds. Three-minute archive
    /// points carry `sampleCount > 1`, so they use a wider gap limit. These match
    /// the archive/state-history observation boundaries elsewhere in the app.
    static let rawObservationGap: TimeInterval = BatteryService.liveRefreshInterval * 2.5
    static let archivedObservationGap: TimeInterval = TelemetryHistoryArchive.bucketDuration * 2.1

    /// Separates a calibration jump from ordinary gauge wobble. Measured on a
    /// 4,082 mAh pack: `AppleRawMaxCapacity` read 4081 → 4082 → 4080 inside three
    /// minutes, one change per ~110 seconds. A real calibration moves tens to
    /// hundreds of milliamp-hours, so 0.5% (~20 mAh here) leaves a tenfold margin
    /// over the ±2 mAh wobble.
    static let maximumMaxCapacityDriftFraction = 0.005

    static func observationWasInterrupted(previous: Date?, current: Date) -> Bool {
        guard let previous else { return false }
        return current.timeIntervalSince(previous) > rawObservationGap
    }

    static func history(
        samples: [RealtimeDataPoint],
        fullChargeCapacity: Int
    ) -> [BatteryDischargeRatePoint] {
        guard fullChargeCapacity > 0 else { return [] }

        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        var segment: [RealtimeDataPoint] = []
        var segmentID = 0
        var result: [BatteryDischargeRatePoint] = []

        func closesSegment(before point: RealtimeDataPoint) -> Bool {
            guard let previous = segment.last else { return false }
            let gapLimit = (previous.sampleCount > 1 || point.sampleCount > 1)
                ? archivedObservationGap
                : rawObservationGap
            if point.timestamp.timeIntervalSince(previous.timestamp) > gapLimit { return true }
            // Only a calibration-sized move closes the segment. Closing on any
            // change at all reset the window every ~110 seconds on real hardware
            // — faster than `minimumWindowSeconds` could ever fill — so the card
            // published nothing while the battery was plainly draining. The rate
            // is immune to the wobble either way: `drop` comes from the two
            // `rawCurrentCapacity` endpoints and the denominator is the single
            // `fullChargeCapacity` scalar, not the per-point value.
            switch (previous.rawMaxCapacity, point.rawMaxCapacity) {
            case (nil, nil):
                break
            case let (previousMax?, currentMax?):
                let drift = Double(abs(currentMax - previousMax))
                if drift > Double(fullChargeCapacity) * maximumMaxCapacityDriftFraction {
                    return true
                }
            default:
                // The denominator appeared or vanished; the basis is not comparable.
                return true
            }
            guard let previousCapacity = previous.rawCurrentCapacity,
                  let currentCapacity = point.rawCurrentCapacity else { return true }
            // A rising counter means charging or gauge recalibration. Either way,
            // a discharge window must restart instead of turning the rise into a
            // negative discharge rate or bridging across it.
            return currentCapacity > previousCapacity
        }

        for point in sorted {
            guard point.rawCurrentCapacity != nil, isDischarging(point) else {
                if !segment.isEmpty { segmentID += 1 }
                segment.removeAll(keepingCapacity: true)
                continue
            }

            if closesSegment(before: point) {
                segmentID += 1
                segment.removeAll(keepingCapacity: true)
            }
            segment.append(point)

            guard let newerCapacity = point.rawCurrentCapacity,
                  let older = bestWindowStart(for: point, in: segment),
                  let olderCapacity = older.rawCurrentCapacity else { continue }

            let window = point.timestamp.timeIntervalSince(older.timestamp)
            let drop = olderCapacity - newerCapacity
            // `drop == 0` is a valid measured result. The counter can remain flat
            // during an idle five-minute window and that should read 0.00, not look
            // like missing data.
            guard drop >= 0 else { continue }
            let rate = Double(drop) / Double(fullChargeCapacity) * 100 / (window / 60)
            guard rate.isFinite, rate >= 0 else { continue }

            result.append(BatteryDischargeRatePoint(
                timestamp: point.timestamp,
                percentPerMinute: rate,
                olderCapacityMilliampHours: olderCapacity,
                newerCapacityMilliampHours: newerCapacity,
                fullChargeCapacityMilliampHours: fullChargeCapacity,
                windowSeconds: window,
                segmentID: segmentID,
                sampleCount: max(1, point.sampleCount)
            ))
        }

        return result
    }

    static func resolve(
        data: BatteryData,
        samples: [RealtimeDataPoint],
        now: Date = Date()
    ) -> BatteryDischargeRateState {
        let fullChargeCapacity = data.hardwareDetail.appleRawMaxCapacity
        guard fullChargeCapacity > 0,
              data.hardwareDetail.presentRawFields.contains("AppleRawCurrentCapacity"),
              data.hardwareDetail.presentRawFields.contains("AppleRawMaxCapacity") else {
            return .unavailable
        }
        guard isDischarging(data) else { return .notDischarging }

        let points = history(samples: samples, fullChargeCapacity: fullChargeCapacity)
        guard let latest = points.last,
              now.timeIntervalSince(latest.timestamp) <= rawObservationGap else {
            return .collecting
        }
        return .measured(latest)
    }

    private static func bestWindowStart(
        for end: RealtimeDataPoint,
        in segment: [RealtimeDataPoint]
    ) -> RealtimeDataPoint? {
        var best: RealtimeDataPoint?
        var bestDistance = TimeInterval.greatestFiniteMagnitude

        for candidate in segment.dropLast().reversed() {
            let span = end.timestamp.timeIntervalSince(candidate.timestamp)
            if span > maximumWindowSeconds { break }
            guard span >= minimumWindowSeconds else { continue }
            let distance = abs(span - targetWindowSeconds)
            if distance < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }

    /// Battery power is certain with the adapter absent. While connected, require
    /// the same half-watt battery-direction dead band used by the rest of the app.
    private static func isDischarging(_ point: RealtimeDataPoint) -> Bool {
        if !point.isOnAC { return true }
        let batteryWatts = point.amperage / 1000 * point.voltage
        return batteryWatts <= -DashboardMetricSnapshot.chargeDirectionDeadBandWatts
    }

    private static func isDischarging(_ data: BatteryData) -> Bool {
        if !data.isOnAC { return true }
        let snapshot = DashboardMetricSnapshot(data: data, realtimeData: [])
        guard let watts = snapshot.batteryPowerWatts else { return false }
        return watts <= -DashboardMetricSnapshot.chargeDirectionDeadBandWatts
    }
}
