import Foundation

/// Permanent, local-only telemetry is stored as one three-minute aggregate per
/// bucket. Daily files stay small (at most 480 rows) and are never pruned; only
/// the trailing 24 hours are loaded into memory for today's charts.
enum TelemetryHistoryArchive {
    static let bucketDuration: TimeInterval = 3 * 60

    static func bucketStart(for date: Date) -> Date {
        Date(timeIntervalSince1970:
            floor(date.timeIntervalSince1970 / bucketDuration) * bucketDuration)
    }

    static func appending(
        _ sample: RealtimeDataPoint,
        to archive: [RealtimeDataPoint]
    ) -> [RealtimeDataPoint] {
        let bucket = bucketStart(for: sample.timestamp)
        var result = archive
        if let last = result.last, last.timestamp == bucket {
            result[result.count - 1] = merged(last, with: sample, timestamp: bucket)
        } else {
            result.append(RealtimeDataPoint(
                timestamp: bucket,
                voltage: sample.voltage,
                amperage: sample.amperage,
                power: sample.power,
                temperature: sample.temperature,
                percent: sample.percent,
                inputPower: sample.inputPower,
                adapterVoltage: sample.adapterVoltage,
                adapterCurrent: sample.adapterCurrent,
                isOnAC: sample.isOnAC,
                rawCurrentCapacity: sample.rawCurrentCapacity,
                adapterRatedPower: sample.adapterRatedPower,
                adapterDescription: sample.adapterDescription,
                adapterOutputPower: sample.adapterOutputPower,
                batteryPower: sample.batteryPower,
                chargingPower: sample.chargingPower,
                cycleCount: sample.cycleCount,
                healthPercent: sample.healthPercent,
                sampleCount: sample.sampleCount,
                powerEpochID: sample.powerEpochID,
                connectionPhase: sample.connectionPhase,
                connectionConfidence: sample.connectionConfidence,
                batteryFlowState: sample.batteryFlowState,
                batteryFlowPhase: sample.batteryFlowPhase,
                batteryFlowConfidence: sample.batteryFlowConfidence,
                supplyState: sample.supplyState,
                supplyConfidence: sample.supplyConfidence,
                gaugeFrameAt: sample.gaugeFrameAt,
                rawMaxCapacity: sample.rawMaxCapacity,
                appleRawBatteryVoltage: sample.appleRawBatteryVoltage,
                instantAmperage: sample.instantAmperage,
                systemVoltageIn: sample.systemVoltageIn,
                systemCurrentIn: sample.systemCurrentIn,
                systemLoad: sample.systemLoad,
                observedAdapterInputPower: sample.observedAdapterInputPower,
                observedChargingPower: sample.observedChargingPower,
                systemPowerQuality: sample.systemPowerQuality,
                adapterInputQuality: sample.adapterInputQuality,
                batteryPowerQuality: sample.batteryPowerQuality,
                chargingPowerQuality: sample.chargingPowerQuality,
                systemPowerOrigin: sample.systemPowerOrigin,
                adapterInputOrigin: sample.adapterInputOrigin,
                batteryPowerOrigin: sample.batteryPowerOrigin,
                chargingPowerOrigin: sample.chargingPowerOrigin,
                measurementStage: sample.measurementStage,
                measurementConnectionStartedAt: sample.measurementConnectionStartedAt,
                measurementBaselineGaugeAt: sample.measurementBaselineGaugeAt,
                measurementDirectionFrames: sample.measurementDirectionFrames,
                measurementVerifiedSpan: sample.measurementVerifiedSpan,
                measurementTargetSpan: sample.measurementTargetSpan,
                measurementExpectedCompletionAt: sample.measurementExpectedCompletionAt,
                measurementGaugeFresh: sample.measurementGaugeFresh
            ))
        }
        return result
    }

    static func retainedForCharts(
        _ points: [RealtimeDataPoint],
        now: Date
    ) -> [RealtimeDataPoint] {
        let start = now.addingTimeInterval(-24 * 60 * 60 - bucketDuration)
        return points
            .filter { $0.timestamp >= start && $0.timestamp <= now.addingTimeInterval(bucketDuration) }
            .sorted { $0.timestamp < $1.timestamp }
    }

    static func mergedHistory(
        archive: [RealtimeDataPoint],
        raw: [RealtimeDataPoint]
    ) -> [RealtimeDataPoint] {
        let sortedRaw = raw.sorted { $0.timestamp < $1.timestamp }
        guard let firstRaw = sortedRaw.first?.timestamp else {
            return archive.sorted { $0.timestamp < $1.timestamp }
        }
        return archive.filter { $0.timestamp < firstRaw } + sortedRaw
    }

    private static func merged(
        _ aggregate: RealtimeDataPoint,
        with sample: RealtimeDataPoint,
        timestamp: Date
    ) -> RealtimeDataPoint {
        let oldCount = max(1, aggregate.sampleCount)
        let newCount = max(1, sample.sampleCount)
        let total = oldCount + newCount

        func mean(_ old: Double, _ new: Double) -> Double {
            (old * Double(oldCount) + new * Double(newCount)) / Double(total)
        }
        func optionalMean(_ old: Double?, _ new: Double?) -> Double? {
            switch (old, new) {
            case let (.some(lhs), .some(rhs)): return mean(lhs, rhs)
            case let (.some(lhs), .none): return lhs
            case let (.none, .some(rhs)): return rhs
            case (.none, .none): return nil
            }
        }
        func optionalIntegerMean(_ old: Int?, _ new: Int?) -> Int? {
            optionalMean(old.map(Double.init), new.map(Double.init)).map { Int($0.rounded()) }
        }
        /// Weaker of the two wins, using `PowerValueQuality`'s own ordering rather
        /// than a second definition of "weaker" here. `nil` keeps its existing
        /// meaning of "absent, so ignore it" — a bucket must not be downgraded
        /// just because one older sample predates the quality fields.
        ///
        /// The comparison replaces an `old == .stable && new == .stable` test that
        /// collapsed everything else to `.estimated`. That was not merely lossy
        /// once a third case existed: merging two `.fitted` samples produced
        /// `.estimated`, quietly promoting an inference into a measurement.
        func conservativeQuality(
            _ old: PowerValueQuality?,
            _ new: PowerValueQuality?
        ) -> PowerValueQuality? {
            guard let old, let new else { return old ?? new }
            return min(old, new)
        }

        return RealtimeDataPoint(
            timestamp: timestamp,
            voltage: mean(aggregate.voltage, sample.voltage),
            amperage: mean(aggregate.amperage, sample.amperage),
            power: mean(aggregate.power, sample.power),
            temperature: mean(aggregate.temperature, sample.temperature),
            percent: Int(mean(Double(aggregate.percent), Double(sample.percent)).rounded()),
            inputPower: sample.isOnAC
                ? sample.inputPower.flatMap {
                    optionalMean(aggregate.isOnAC ? aggregate.inputPower : nil, $0)
                }
                : nil,
            adapterVoltage: sample.isOnAC
                ? sample.adapterVoltage.flatMap {
                    optionalMean(aggregate.isOnAC ? aggregate.adapterVoltage : nil, $0)
                }
                : nil,
            adapterCurrent: sample.isOnAC
                ? sample.adapterCurrent.flatMap {
                    optionalMean(aggregate.isOnAC ? aggregate.adapterCurrent : nil, $0)
                }
                : nil,
            isOnAC: sample.isOnAC,
            rawCurrentCapacity: optionalIntegerMean(aggregate.rawCurrentCapacity, sample.rawCurrentCapacity),
            // Adapter identity is an event-driven state, not a measurement to
            // average. A 65 W -> 30 W switch must never become a fictional
            // 47.5 W charger inside a three-minute archive bucket. Keep the
            // latest connected state; unplugging clears the identity.
            adapterRatedPower: sample.isOnAC
                ? (sample.adapterRatedPower ?? aggregate.adapterRatedPower)
                : nil,
            adapterDescription: sample.isOnAC
                ? (sample.adapterDescription ?? aggregate.adapterDescription)
                : nil,
            // These values are state-scoped. A nil on the newest sample means
            // “not currently valid”, never “carry the previous AC value”.
            adapterOutputPower: sample.isOnAC
                ? sample.adapterOutputPower.flatMap {
                    optionalMean(aggregate.isOnAC ? aggregate.adapterOutputPower : nil, $0)
                }
                : nil,
            batteryPower: optionalMean(aggregate.batteryPower, sample.batteryPower),
            chargingPower: sample.isOnAC
                ? sample.chargingPower.flatMap {
                    optionalMean(aggregate.isOnAC ? aggregate.chargingPower : nil, $0)
                }
                : 0,
            cycleCount: optionalIntegerMean(aggregate.cycleCount, sample.cycleCount),
            healthPercent: optionalMean(aggregate.healthPercent, sample.healthPercent),
            sampleCount: total,
            powerEpochID: sample.powerEpochID,
            connectionPhase: sample.connectionPhase,
            connectionConfidence: sample.connectionConfidence,
            batteryFlowState: sample.batteryFlowState,
            batteryFlowPhase: sample.batteryFlowPhase,
            batteryFlowConfidence: sample.batteryFlowConfidence,
            supplyState: sample.supplyState,
            supplyConfidence: sample.supplyConfidence,
            gaugeFrameAt: sample.gaugeFrameAt,
            rawMaxCapacity: sample.rawMaxCapacity,
            appleRawBatteryVoltage: optionalMean(
                aggregate.appleRawBatteryVoltage,
                sample.appleRawBatteryVoltage
            ),
            instantAmperage: optionalMean(aggregate.instantAmperage, sample.instantAmperage),
            systemVoltageIn: sample.isOnAC
                ? sample.systemVoltageIn.flatMap {
                    optionalMean(aggregate.isOnAC ? aggregate.systemVoltageIn : nil, $0)
                }
                : nil,
            systemCurrentIn: sample.isOnAC
                ? sample.systemCurrentIn.flatMap {
                    optionalMean(aggregate.isOnAC ? aggregate.systemCurrentIn : nil, $0)
                }
                : nil,
            systemLoad: optionalMean(aggregate.systemLoad, sample.systemLoad),
            observedAdapterInputPower: sample.isOnAC
                ? sample.observedAdapterInputPower.flatMap {
                    optionalMean(aggregate.isOnAC ? aggregate.observedAdapterInputPower : nil, $0)
                }
                : nil,
            observedChargingPower: sample.observedChargingPower,
            systemPowerQuality: conservativeQuality(
                aggregate.systemPowerQuality, sample.systemPowerQuality
            ),
            adapterInputQuality: sample.isOnAC ? conservativeQuality(
                aggregate.isOnAC ? aggregate.adapterInputQuality : nil,
                sample.adapterInputQuality
            ) : nil,
            batteryPowerQuality: conservativeQuality(
                aggregate.batteryPowerQuality, sample.batteryPowerQuality
            ),
            chargingPowerQuality: sample.isOnAC ? conservativeQuality(
                aggregate.isOnAC ? aggregate.chargingPowerQuality : nil,
                sample.chargingPowerQuality
            ) : .stable,
            systemPowerOrigin: sample.systemPowerOrigin,
            adapterInputOrigin: sample.isOnAC ? sample.adapterInputOrigin : nil,
            batteryPowerOrigin: sample.batteryPowerOrigin,
            chargingPowerOrigin: sample.chargingPowerOrigin,
            measurementStage: sample.measurementStage,
            measurementConnectionStartedAt: sample.measurementConnectionStartedAt,
            measurementBaselineGaugeAt: sample.measurementBaselineGaugeAt,
            measurementDirectionFrames: sample.measurementDirectionFrames,
            measurementVerifiedSpan: sample.measurementVerifiedSpan,
            measurementTargetSpan: sample.measurementTargetSpan,
            measurementExpectedCompletionAt: sample.measurementExpectedCompletionAt,
            measurementGaugeFresh: sample.measurementGaugeFresh,
            // Monotonic counters, like adapter identity above, are state rather
            // than measurements. Averaging them would put a value inside the
            // bucket that the gauge never reported, and every later difference
            // taken against it would be wrong. Keep the newest reading.
            accumulatedSystemLoad: sample.accumulatedSystemLoad ?? aggregate.accumulatedSystemLoad,
            systemLoadAccumulatorCount: sample.systemLoadAccumulatorCount
                ?? aggregate.systemLoadAccumulatorCount
        )
    }
}

enum AdapterUsageEventKind: Equatable {
    /// The first sample in an observation segment was already connected, so the
    /// real plug-in time may predate the history currently available in memory.
    case observedConnected
    case connected
    case disconnected
    /// The adapter stayed logically connected between polls but its rating or
    /// system description changed. This usually means a charger swap happened
    /// between samples, though the system can also renegotiate a power contract.
    case changed
}

struct AdapterUsageEvent: Identifiable, Equatable {
    let timestamp: Date
    let kind: AdapterUsageEventKind
    let previousRatedPower: Double?
    let ratedPower: Double?
    let adapterDescription: String?
    /// Duration of the adapter state that just ended. For a boundary-started
    /// observation this is only a lower bound, surfaced honestly by the UI.
    let previousDuration: TimeInterval?
    let previousDurationIsMinimum: Bool

    var id: String { "\(timestamp.timeIntervalSince1970)-\(String(describing: kind))" }
}

struct AdapterUsageStatePoint: Equatable {
    let timestamp: Date
    let ratedPower: Double
    let segmentID: Int
}

struct AdapterUsageSummary: Equatable {
    let isConnected: Bool
    let currentRatedPower: Double?
    let currentDescription: String?
    let connectedSince: Date?
    /// false means observation began while already connected; the elapsed time
    /// is still useful, but must be labelled as a minimum rather than exact.
    let connectedSinceIsKnown: Bool
    let statePoints: [AdapterUsageStatePoint]
    let events: [AdapterUsageEvent]
}

/// Turns the existing telemetry stream into the adapter-focused story shown by
/// the question-mark drawer: connected, unplugged, or switched to another
/// reported rating. No extra telemetry is collected and gaps are never bridged.
enum AdapterUsageHistory {
    /// Three-minute archive buckets are the coarsest input. Raw ten-second points
    /// use a much tighter threshold: after sleep or an app stop we must not claim
    /// that a charger switch happened at the first sample on wake.
    static let archivedObservationGap: TimeInterval = TelemetryHistoryArchive.bucketDuration * 2.1
    static let rawObservationGap: TimeInterval = BatteryService.liveRefreshInterval * 2.5

    static func summarize(
        points: [RealtimeDataPoint],
        currentIsConnected: Bool,
        currentRatedPower: Double?,
        currentDescription: String?,
        now: Date
    ) -> AdapterUsageSummary {
        var observations = points
            .filter { $0.timestamp <= now }
            .map(Observation.init)
            .sorted { $0.timestamp < $1.timestamp }

        let current = Observation(
            timestamp: now,
            isConnected: currentIsConnected,
            ratedPower: positive(currentRatedPower),
            description: cleaned(currentDescription),
            sampleCount: 1
        )
        if let last = observations.last,
           abs(last.timestamp.timeIntervalSince(now)) < 0.5 {
            observations[observations.count - 1] = current.fillingMissingIdentity(from: last)
        } else {
            observations.append(current)
        }

        guard !observations.isEmpty else {
            return AdapterUsageSummary(
                isConnected: currentIsConnected,
                currentRatedPower: positive(currentRatedPower),
                currentDescription: cleaned(currentDescription),
                connectedSince: nil,
                connectedSinceIsKnown: false,
                statePoints: [],
                events: []
            )
        }

        var events: [AdapterUsageEvent] = []
        var statePoints: [AdapterUsageStatePoint] = []
        var segmentID = 0
        var previous: Observation?
        var sessionStart: Date?
        var sessionStartIsKnown = false
        var latestStateValue: Double?
        var latestStateTimestamp: Date?

        func closeState(at timestamp: Date) {
            guard let value = latestStateValue,
                  let latest = latestStateTimestamp,
                  timestamp > latest else { return }
            statePoints.append(.init(timestamp: timestamp, ratedPower: value, segmentID: segmentID))
            latestStateTimestamp = timestamp
        }

        func appendState(_ value: Double?, at timestamp: Date) {
            guard let value else {
                closeState(at: previous?.timestamp ?? timestamp)
                latestStateValue = nil
                latestStateTimestamp = nil
                return
            }
            if latestStateValue == nil || !sameRating(latestStateValue, value) {
                statePoints.append(.init(timestamp: timestamp, ratedPower: value, segmentID: segmentID))
                latestStateValue = value
                latestStateTimestamp = timestamp
            }
        }

        for rawObservation in observations {
            let hasGap = previous.map {
                let limit = ($0.sampleCount > 1 || rawObservation.sampleCount > 1)
                    ? archivedObservationGap
                    : rawObservationGap
                return rawObservation.timestamp.timeIntervalSince($0.timestamp) > limit
            } ?? false
            if hasGap, let previous {
                closeState(at: previous.timestamp)
                segmentID += 1
                latestStateValue = nil
                latestStateTimestamp = nil
                sessionStart = nil
                sessionStartIsKnown = false
            }

            var observation = rawObservation
            if !hasGap, let previous, observation.isConnected, previous.isConnected {
                observation = observation.fillingMissingIdentity(from: previous)
            }

            if hasGap || previous == nil {
                if observation.isConnected {
                    sessionStart = observation.timestamp
                    sessionStartIsKnown = false
                    events.append(AdapterUsageEvent(
                        timestamp: observation.timestamp,
                        kind: .observedConnected,
                        previousRatedPower: nil,
                        ratedPower: observation.ratedPower,
                        adapterDescription: observation.description,
                        previousDuration: nil,
                        previousDurationIsMinimum: false
                    ))
                }
            } else if let previous {
                if previous.isConnected, !observation.isConnected {
                    let duration = sessionStart.map { observation.timestamp.timeIntervalSince($0) }
                    events.append(AdapterUsageEvent(
                        timestamp: observation.timestamp,
                        kind: .disconnected,
                        previousRatedPower: previous.ratedPower,
                        ratedPower: nil,
                        adapterDescription: previous.description,
                        previousDuration: duration,
                        previousDurationIsMinimum: !sessionStartIsKnown
                    ))
                    sessionStart = nil
                    sessionStartIsKnown = false
                } else if !previous.isConnected, observation.isConnected {
                    sessionStart = observation.timestamp
                    sessionStartIsKnown = true
                    events.append(AdapterUsageEvent(
                        timestamp: observation.timestamp,
                        kind: .connected,
                        previousRatedPower: nil,
                        ratedPower: observation.ratedPower,
                        adapterDescription: observation.description,
                        previousDuration: nil,
                        previousDurationIsMinimum: false
                    ))
                } else if previous.isConnected, observation.isConnected,
                          identityChanged(from: previous, to: observation) {
                    let duration = sessionStart.map { observation.timestamp.timeIntervalSince($0) }
                    events.append(AdapterUsageEvent(
                        timestamp: observation.timestamp,
                        kind: .changed,
                        previousRatedPower: previous.ratedPower,
                        ratedPower: observation.ratedPower,
                        adapterDescription: observation.description,
                        previousDuration: duration,
                        previousDurationIsMinimum: !sessionStartIsKnown
                    ))
                    // A new reported identity starts a new adapter-use interval,
                    // even if the unplug/replug happened between two polls.
                    sessionStart = observation.timestamp
                    sessionStartIsKnown = true
                }
            }

            let stateValue = observation.isConnected ? observation.ratedPower : 0
            appendState(stateValue, at: observation.timestamp)
            previous = observation
        }

        if let last = observations.last {
            closeState(at: last.timestamp)
        }

        let last = observations.last ?? current
        return AdapterUsageSummary(
            isConnected: last.isConnected,
            currentRatedPower: last.isConnected ? last.ratedPower : nil,
            currentDescription: last.isConnected ? last.description : nil,
            connectedSince: last.isConnected ? sessionStart : nil,
            connectedSinceIsKnown: last.isConnected && sessionStartIsKnown,
            statePoints: statePoints,
            events: events
        )
    }

    private struct Observation {
        let timestamp: Date
        let isConnected: Bool
        let ratedPower: Double?
        let description: String?
        let sampleCount: Int

        init(_ point: RealtimeDataPoint) {
            timestamp = point.timestamp
            isConnected = point.isOnAC
            ratedPower = point.isOnAC ? positive(point.adapterRatedPower) : nil
            description = point.isOnAC ? cleaned(point.adapterDescription) : nil
            sampleCount = point.sampleCount
        }

        init(timestamp: Date, isConnected: Bool, ratedPower: Double?, description: String?, sampleCount: Int) {
            self.timestamp = timestamp
            self.isConnected = isConnected
            self.ratedPower = ratedPower
            self.description = description
            self.sampleCount = sampleCount
        }

        func fillingMissingIdentity(from previous: Observation) -> Observation {
            guard isConnected, previous.isConnected else { return self }
            return Observation(
                timestamp: timestamp,
                isConnected: true,
                ratedPower: ratedPower ?? previous.ratedPower,
                description: description ?? previous.description,
                sampleCount: sampleCount
            )
        }
    }

    private static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func sameRating(_ lhs: Double?, _ rhs: Double?) -> Bool {
        switch (lhs, rhs) {
        case let (.some(a), .some(b)): return abs(a - b) < 0.5
        case (.none, .none): return true
        default: return false
        }
    }

    private static func identityChanged(from previous: Observation, to current: Observation) -> Bool {
        if !sameRating(previous.ratedPower, current.ratedPower) { return true }
        guard let old = previous.description?.lowercased(),
              let new = current.description?.lowercased() else { return false }
        return old != new
    }
}
