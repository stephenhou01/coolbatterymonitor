import Foundation

private struct DatasetDefinition {
    let name: String
    let relativePath: String
    let primary: Bool
}

private struct ReplayRow {
    let index: Int
    let observedAt: Date
    let externalConnected: Bool?
    let rawExternalConnected: Bool?
    let gaugeAt: Date?
    let rawCurrentCapacity: Int?
    let rawMaxCapacity: Int?
    let correctedCapacity: Int?
    let voltage: Double?
    let currentMilliamps: Int?
    let directInput: Double?
    let voltageCurrentInput: Double?
    let systemPower: Double?
    let systemLoad: Double?
    let assessment: PowerAssessment
}

private enum SegmentTruth: String, Codable {
    case charging
    case discharging
    case indeterminate
}

private struct SegmentSummary: Codable {
    let index: Int
    let connected: Bool
    let startSample: Int
    let endSample: Int
    let durationSeconds: Double
    let distinctGaugeFrames: Int
    let correctedCapacityDelta: Int?
    let truth: SegmentTruth
    let leftCensored: Bool
    let firstChargingObservationSeconds: Double?
    let firstDirectionConfirmationSeconds: Double?
    let firstStablePowerSeconds: Double?
}

private struct DatasetSummary: Codable {
    let name: String
    let primary: Bool
    let sourcePath: String
    let samples: Int
    let durationSeconds: Double
    let distinctGaugeFrames: Int
    let connectionTransitions: Int
    let connectionTransitionAgreementSamples: Int
    let connectionAgreementSamples: Int
    let connectionComparableSamples: Int
    let connectionUnknownSamples: Int
    let connectionOppositeSamples: Int
    let connectionConflictSamples: Int
    let rawConnectionMismatchSamples: Int
    let eligibleDirectionSamples: Int
    let confirmedDirectionSamples: Int
    let correctConfirmedDirectionSamples: Int
    let earlyChargingSamples: Int
    let correctEarlyChargingSamples: Int
    let stablePowerSamples: Int
    let correctStableDirectionSamples: Int
    let positiveAcceptedPowerSamples: Int
    let acceptedPowerOnNetDischargingSamples: Int
    let zeroInputAcceptedSamples: Int
    let adapterComparableSamples: Int
    let adapterAcceptedSamples: Int
    let adapterMeanAbsoluteErrorWatts: Double?
    let adapterMeanAbsolutePercentageError: Double?
    let systemLoadComparableSamples: Int
    let systemLoadAcceptedSamples: Int
    let systemLoadConflictSamples: Int
    let capacityRecalibrationFrames: Int
    let capacityRecalibrationBlockedFrames: Int
    let rollingFormulaComparableSamples: Int
    let rollingFormulaMatchedSamples: Int
    let rollingFormulaMeanAbsoluteErrorWatts: Double?
    let capacityPowerComparableSamples: Int
    let capacityPowerMeanAbsoluteErrorWatts: Double?
    let capacityPowerMeanAbsolutePercentageError: Double?
    let maximumAcceptedChargingPowerWatts: Double?
    let stageCounts: [String: Int]
    let segments: [SegmentSummary]
}

private struct AggregateSummary: Codable {
    let generatedAt: String
    let resolver: String
    let truthRule: String
    let datasets: [DatasetSummary]
}

private let datasets = [
    DatasetDefinition(
        name: "10分钟",
        relativePath: "QATests/Run/Telemetry/ChargingDirection10m/Run-2026-08-12-2107/raw_samples.ndjson",
        primary: true
    ),
    DatasetDefinition(
        name: "20分钟（额外历史集）",
        relativePath: "QATests/Run/Telemetry/ChargingDirection20m/Run-2026-08-12-213713/raw_samples.ndjson",
        primary: false
    ),
    DatasetDefinition(
        name: "1小时",
        relativePath: "QATests/Run/Telemetry/ChargingDirection1h/Run-2026-08-13-014229/raw_samples.ndjson",
        primary: true
    ),
    DatasetDefinition(
        name: "2小时",
        relativePath: "QATests/Run/Telemetry/ChargingDirection2h/Run-2026-08-13-102302/raw_samples.ndjson",
        primary: true
    ),
]

private let dateFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

private func number(_ value: Any?) -> NSNumber? {
    value as? NSNumber
}

private func int(_ value: Any?) -> Int? {
    if let value = value as? Int { return value }
    return number(value)?.intValue
}

private func int64(_ value: Any?) -> Int64? {
    if let value = value as? Int64 { return value }
    return number(value)?.int64Value
}

private func bool(_ value: Any?) -> Bool? {
    if let value = value as? Bool { return value }
    return number(value)?.boolValue
}

private func double(_ value: Any?) -> Double? {
    if let value = value as? Double { return value }
    return number(value)?.doubleValue
}

private func mean(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    return values.reduce(0, +) / Double(values.count)
}

private func rounded(_ value: Double?) -> Double? {
    value.map { ($0 * 10_000).rounded() / 10_000 }
}

private func loadRows(root: URL, dataset: DatasetDefinition) throws -> [ReplayRow] {
    let url = root.appendingPathComponent(dataset.relativePath)
    let text = try String(contentsOf: url, encoding: .utf8)
    var resolver = PowerAssessmentResolver()
    var previousDetail: BatteryHardwareDetail?
    var result: [ReplayRow] = []

    for line in text.split(whereSeparator: \.isNewline) {
        guard let data = String(line).data(using: .utf8),
              let rootObject = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = rootObject["apple_smart_battery"] as? [String: Any],
              let observedText = rootObject["observed_at"] as? String,
              let observedAt = dateFormatter.date(from: observedText) else {
            throw NSError(domain: "HistoryReplay", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法解析 \(dataset.name) 的 NDJSON 行"])
        }

        let fallbackCycleCount = int(info["CycleCount"]) ?? 0
        let detail = BatteryService.parseHardwareDetail(
            info, fallbackCycleCount: fallbackCycleCount, previous: previousDetail
        )
        previousDetail = detail
        let external = bool(info["ExternalConnected"])
        let batteryCurrent: Int? = {
            if detail.presentRawFields.contains("InstantAmperage") { return detail.instantAmperage }
            if detail.presentRawFields.contains("Amperage") { return detail.smoothedAmperage }
            return nil
        }()
        let voltage = detail.packVoltage > 0 ? Double(detail.packVoltage) / 1_000 : nil
        let directInput = detail.presentRawFields.contains("PowerTelemetryData.SystemPowerIn")
            ? Double(detail.systemPowerIn) / 1_000 : nil
        let inputVoltage = detail.presentRawFields.contains("PowerTelemetryData.VoltageIn")
            || detail.presentRawFields.contains("PowerTelemetryData.SystemVoltageIn")
            ? Double(detail.systemVoltageIn) / 1_000 : nil
        let inputCurrent = detail.presentRawFields.contains("PowerTelemetryData.CurrentIn")
            || detail.presentRawFields.contains("PowerTelemetryData.SystemCurrentIn")
            ? Double(detail.systemCurrentIn) / 1_000 : nil
        let viInput = inputVoltage.flatMap { voltage in inputCurrent.map { voltage * $0 } }
        let systemPower = detail.presentRawFields.contains("BatteryData.SystemPower")
            ? detail.systemPowerWatts : nil
        let systemLoad = detail.presentRawFields.contains("PowerTelemetryData.SystemLoad")
            ? Double(detail.systemLoad) / 1_000 : nil
        let assessment = resolver.resolve(PowerAssessmentInput(
            externalConnected: external,
            rawExternalConnected: detail.appleRawExternalConnected,
            adapterDetailsPresent: detail.adapterWatts > 0 || !detail.adapterDescription.isEmpty,
            adapterRatedWatts: detail.adapterWatts > 0 ? detail.adapterWatts : nil,
            isCharging: bool(info["IsCharging"]) ?? false,
            isFullyCharged: bool(info["FullyCharged"]) ?? false,
            gaugeUpdateTime: detail.gaugeUpdateTime,
            learnedGaugeInterval: detail.gaugePublishInterval,
            currentPercent: int(info["CurrentCapacity"]) ?? 0,
            fullChargeCapacity: detail.appleRawMaxCapacity > 0
                ? detail.appleRawMaxCapacity : nil,
            avgTimeToFullMinutes: detail.avgTimeToFull.flatMap {
                RuntimeSample.isValid(minutes: $0) ? $0 : nil
            },
            rawCurrentCapacity: detail.presentRawFields.contains("AppleRawCurrentCapacity")
                ? detail.appleRawCurrentCapacity : nil,
            rawMaxCapacity: detail.presentRawFields.contains("AppleRawMaxCapacity")
                ? detail.appleRawMaxCapacity : nil,
            batteryCurrentMilliamps: batteryCurrent,
            batteryVoltageVolts: voltage,
            systemPowerInWatts: directInput,
            systemVoltageInVolts: inputVoltage,
            systemCurrentInAmps: inputCurrent,
            systemPowerInAccumulatorCount: detail.systemPowerInAccumulatorCount,
            systemPowerWatts: systemPower,
            systemLoadWatts: systemLoad,
            portControllers: detail.portControllers,
            polledAt: observedAt
        ))
        result.append(ReplayRow(
            index: int(rootObject["sample_index"]) ?? result.count,
            observedAt: observedAt,
            externalConnected: external,
            rawExternalConnected: detail.appleRawExternalConnected,
            gaugeAt: detail.gaugeUpdateTime,
            rawCurrentCapacity: detail.presentRawFields.contains("AppleRawCurrentCapacity")
                ? detail.appleRawCurrentCapacity : nil,
            rawMaxCapacity: detail.presentRawFields.contains("AppleRawMaxCapacity")
                ? detail.appleRawMaxCapacity : nil,
            correctedCapacity: detail.presentRawFields.contains("AppleRawCurrentCapacity")
                && detail.presentRawFields.contains("AppleRawMaxCapacity")
                ? detail.appleRawCurrentCapacity - detail.appleRawMaxCapacity : nil,
            voltage: voltage,
            currentMilliamps: batteryCurrent,
            directInput: directInput,
            voltageCurrentInput: viInput,
            systemPower: systemPower,
            systemLoad: systemLoad,
            assessment: assessment
        ))
    }
    return result
}

private func segmentRanges(_ rows: [ReplayRow]) -> [Range<Int>] {
    guard !rows.isEmpty else { return [] }
    var ranges: [Range<Int>] = []
    var start = 0
    for index in 1..<rows.count where rows[index].externalConnected != rows[index - 1].externalConnected {
        ranges.append(start..<index)
        start = index
    }
    ranges.append(start..<rows.count)
    return ranges
}

private func uniqueGaugeRows(in range: Range<Int>, rows: [ReplayRow]) -> [ReplayRow] {
    var last: Date?
    return range.compactMap { index in
        let row = rows[index]
        guard let gauge = row.gaugeAt, gauge != last else { return nil }
        last = gauge
        return row
    }
}

private func summarize(root: URL, dataset: DatasetDefinition) throws -> (DatasetSummary, [String]) {
    let rows = try loadRows(root: root, dataset: dataset)
    guard let first = rows.first, let last = rows.last else {
        throw NSError(domain: "HistoryReplay", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "\(dataset.name) 没有样本"])
    }

    let ranges = segmentRanges(rows)
    var truthByRow: [SegmentTruth?] = Array(repeating: nil, count: rows.count)
    var segmentSummaries: [SegmentSummary] = []
    var segmentCapacityPowers: [Int: Double] = [:]

    for (segmentIndex, range) in ranges.enumerated() {
        let segmentRows = Array(rows[range])
        let gauges = uniqueGaugeRows(in: range, rows: rows)
        let duration = segmentRows.last!.observedAt.timeIntervalSince(segmentRows.first!.observedAt)
        let delta = gauges.first?.correctedCapacity.flatMap { initial in
            gauges.last?.correctedCapacity.map { $0 - initial }
        }
        let connected = segmentRows.first?.externalConnected == true
        let truth: SegmentTruth
        if duration >= PowerMeasurementProgress.targetCapacitySpan,
           gauges.count >= 2, let delta, abs(delta) >= 5 {
            truth = delta > 0 ? .charging : .discharging
        } else {
            truth = .indeterminate
        }
        if connected, truth != .indeterminate {
            for rowIndex in range { truthByRow[rowIndex] = truth }
        }
        if duration > 0, let delta,
           let startVoltage = gauges.first?.voltage,
           let endVoltage = gauges.last?.voltage {
            segmentCapacityPowers[segmentIndex] = Double(delta) * 3.6 / duration
                * ((startVoltage + endVoltage) / 2)
        }
        func firstDelay(where predicate: (ReplayRow) -> Bool) -> Double? {
            segmentRows.first(where: predicate).map {
                $0.observedAt.timeIntervalSince(segmentRows.first!.observedAt)
            }
        }
        let firstCharging = firstDelay {
            [.stabilizing, .directionConfirmed, .stable].contains($0.assessment.measurementProgress.stage)
                && ($0.assessment.batteryFlow.observedPowerWatts ?? 0) > PowerAssessmentResolver.flowDeadBandWatts
        }
        let firstConfirmed = firstDelay {
            $0.assessment.measurementProgress.stage == .directionConfirmed
                || $0.assessment.measurementProgress.stage == .stable
        }
        let firstStable = firstDelay { $0.assessment.measurementProgress.stage == .stable }
        segmentSummaries.append(SegmentSummary(
            index: segmentIndex,
            connected: connected,
            startSample: segmentRows.first!.index,
            endSample: segmentRows.last!.index,
            durationSeconds: rounded(duration)!,
            distinctGaugeFrames: gauges.count,
            correctedCapacityDelta: delta,
            truth: truth,
            leftCensored: range.lowerBound == 0,
            firstChargingObservationSeconds: rounded(firstCharging),
            firstDirectionConfirmationSeconds: rounded(firstConfirmed),
            firstStablePowerSeconds: rounded(firstStable)
        ))
    }

    var connectionComparable = 0
    var connectionAgreement = 0
    var connectionConflicts = 0
    var rawConnectionMismatches = 0
    var transitionAgreement = 0
    var connectionUnknown = 0
    var connectionOpposite = 0
    var eligibleDirection = 0
    var confirmedDirection = 0
    var correctConfirmedDirection = 0
    var earlyCharging = 0
    var correctEarlyCharging = 0
    var stablePower = 0
    var correctStableDirection = 0
    var positiveAcceptedPower = 0
    var acceptedOnDischarging = 0
    var zeroInputAccepted = 0
    var adapterComparable = 0
    var adapterAccepted = 0
    var adapterErrors: [Double] = []
    var adapterPercentageErrors: [Double] = []
    var loadComparable = 0
    var loadAccepted = 0
    var loadConflicts = 0
    var stageCounts: [String: Int] = [:]
    var maximumAccepted: Double?
    var rollingFormulaComparable = 0
    var rollingFormulaMatched = 0
    var rollingFormulaErrors: [Double] = []
    var capacityComparable = 0
    var capacityErrors: [Double] = []
    var capacityPercentageErrors: [Double] = []
    var trace: [String] = [
        "dataset,sample,observed_at,external,raw_external,epoch,connection_phase,stage,flow,supply,accepted_charge_w,accepted_input_w,system_load_origin"
    ]

    for (index, row) in rows.enumerated() {
        let assessment = row.assessment
        stageCounts[assessment.measurementProgress.stage.rawValue, default: 0] += 1
        if let external = row.externalConnected {
            connectionComparable += 1
            let expected: ConnectionTarget = external ? .connected : .disconnected
            if assessment.connection.target == expected { connectionAgreement += 1 }
            else if assessment.connection.target == .unknown { connectionUnknown += 1 }
            else { connectionOpposite += 1 }
        }
        if index > 0, row.externalConnected != rows[index - 1].externalConnected,
           let external = row.externalConnected {
            let expected: ConnectionTarget = external ? .connected : .disconnected
            if assessment.connection.target == expected { transitionAgreement += 1 }
        }
        if assessment.connection.phase == .conflict { connectionConflicts += 1 }
        if row.externalConnected != nil, row.rawExternalConnected != nil,
           row.externalConnected != row.rawExternalConnected {
            rawConnectionMismatches += 1
        }
        if let truth = truthByRow[index] {
            eligibleDirection += 1
            if assessment.batteryFlow.phase == .stable,
               assessment.batteryFlow.state == .charging || assessment.batteryFlow.state == .discharging {
                confirmedDirection += 1
                if (truth == .charging && assessment.batteryFlow.state == .charging)
                    || (truth == .discharging && assessment.batteryFlow.state == .discharging) {
                    correctConfirmedDirection += 1
                }
            }
            let isEarlyCharging = [.stabilizing, .directionConfirmed, .stable]
                .contains(assessment.measurementProgress.stage)
                && (assessment.batteryFlow.observedPowerWatts ?? 0) > PowerAssessmentResolver.flowDeadBandWatts
            if isEarlyCharging {
                earlyCharging += 1
                if truth == .charging { correctEarlyCharging += 1 }
            }
            if assessment.measurementProgress.stage == .stable {
                stablePower += 1
                if (truth == .charging && assessment.batteryFlow.state == .charging)
                    || (truth == .discharging && assessment.batteryFlow.state == .discharging) {
                    correctStableDirection += 1
                }
                if let accepted = assessment.chargingPower.acceptedValue, accepted > 0.5 {
                    positiveAcceptedPower += 1
                    if truth == .discharging { acceptedOnDischarging += 1 }
                    maximumAccepted = max(maximumAccepted ?? accepted, accepted)
                    let segmentIndex = ranges.firstIndex(where: { $0.contains(index) })!
                    if let reference = segmentCapacityPowers[segmentIndex], abs(reference) > 0.5 {
                        capacityComparable += 1
                        let error = abs(accepted - max(0, reference))
                        capacityErrors.append(error)
                        capacityPercentageErrors.append(error / abs(reference) * 100)
                    }
                    if let latestGauge = row.gaugeAt,
                       let baseline = assessment.measurementProgress.capacityBaselineGaugeAt {
                        var gaugeRows: [ReplayRow] = []
                        var lastGauge: Date?
                        for candidate in rows[0...index]
                        where candidate.assessment.epochID == assessment.epochID
                            && candidate.gaugeAt != lastGauge
                            && candidate.gaugeAt.map({ $0 >= baseline && $0 <= latestGauge }) == true {
                            gaugeRows.append(candidate)
                            lastGauge = candidate.gaugeAt
                        }
                        if let latest = gaugeRows.last,
                           let latestAt = latest.gaugeAt,
                           let earlier = gaugeRows.reversed().first(where: {
                               guard let at = $0.gaugeAt else { return false }
                               return latestAt.timeIntervalSince(at) >= PowerMeasurementProgress.targetCapacitySpan
                           }),
                           let earlierAt = earlier.gaugeAt,
                           let latestCapacity = latest.correctedCapacity,
                           let earlierCapacity = earlier.correctedCapacity,
                           let latestVoltage = latest.voltage,
                           let earlierVoltage = earlier.voltage {
                            let span = latestAt.timeIntervalSince(earlierAt)
                            let reference = Double(latestCapacity - earlierCapacity) * 3.6 / span
                                * ((latestVoltage + earlierVoltage) / 2)
                            let error = abs(accepted - max(0, reference))
                            rollingFormulaComparable += 1
                            rollingFormulaErrors.append(error)
                            if error <= 0.01 { rollingFormulaMatched += 1 }
                        }
                    }
                }
            }
        }
        if (row.directInput ?? 0) <= 0.5, (row.voltageCurrentInput ?? 0) <= 0.5,
           assessment.adapterInput.acceptedValue != nil {
            zeroInputAccepted += 1
        }
        if let direct = row.directInput, direct > 0.5,
           let vi = row.voltageCurrentInput, vi > 0.5 {
            adapterComparable += 1
            if let accepted = assessment.adapterInput.acceptedValue {
                adapterAccepted += 1
                let reference = (direct + vi) / 2
                let error = abs(accepted - reference)
                adapterErrors.append(error)
                adapterPercentageErrors.append(error / reference * 100)
            }
        }
        if row.systemPower != nil, row.systemLoad != nil {
            loadComparable += 1
            if assessment.systemLoad.acceptedValue != nil { loadAccepted += 1 }
            if assessment.systemLoad.phase == .conflict { loadConflicts += 1 }
        }
        trace.append([
            dataset.name,
            String(row.index),
            dateFormatter.string(from: row.observedAt),
            row.externalConnected.map(String.init) ?? "",
            row.rawExternalConnected.map(String.init) ?? "",
            String(assessment.epochID),
            assessment.connection.phase.rawValue,
            assessment.measurementProgress.stage.rawValue,
            assessment.batteryFlow.state.rawValue,
            assessment.supply.state.rawValue,
            assessment.chargingPower.acceptedValue.map { String(format: "%.4f", $0) } ?? "",
            assessment.adapterInput.acceptedValue.map { String(format: "%.4f", $0) } ?? "",
            assessment.systemLoad.origin?.rawValue ?? "",
        ].joined(separator: ","))
    }

    var recalibrationFrames = 0
    var recalibrationBlocked = 0
    var previousGaugeRow: ReplayRow?
    for row in rows where row.gaugeAt != previousGaugeRow?.gaugeAt {
        defer { previousGaugeRow = row }
        guard let previous = previousGaugeRow,
              let previousCurrent = previous.rawCurrentCapacity,
              let previousMax = previous.rawMaxCapacity,
              let current = row.rawCurrentCapacity,
              let currentMax = row.rawMaxCapacity else { continue }
        let currentDelta = current - previousCurrent
        let maxDelta = currentMax - previousMax
        let threshold = max(20, Int((Double(max(previousMax, 0)) * 0.005).rounded()))
        let recalibrated = abs(maxDelta) >= threshold
            && currentDelta.signum() == maxDelta.signum()
            && abs(currentDelta - maxDelta)
                <= max(5, Int((Double(abs(maxDelta)) * 0.15).rounded()))
        if recalibrated {
            recalibrationFrames += 1
            if (row.assessment.chargingPower.acceptedValue ?? 0) <= 0.5 {
                recalibrationBlocked += 1
            }
        }
    }

    let distinctGaugeFrames = Set(rows.compactMap { $0.gaugeAt }).count
    let transitions = zip(rows, rows.dropFirst()).filter {
        $0.externalConnected != $1.externalConnected
    }.count
    return (DatasetSummary(
        name: dataset.name,
        primary: dataset.primary,
        sourcePath: dataset.relativePath,
        samples: rows.count,
        durationSeconds: rounded(last.observedAt.timeIntervalSince(first.observedAt))!,
        distinctGaugeFrames: distinctGaugeFrames,
        connectionTransitions: transitions,
        connectionTransitionAgreementSamples: transitionAgreement,
        connectionAgreementSamples: connectionAgreement,
        connectionComparableSamples: connectionComparable,
        connectionUnknownSamples: connectionUnknown,
        connectionOppositeSamples: connectionOpposite,
        connectionConflictSamples: connectionConflicts,
        rawConnectionMismatchSamples: rawConnectionMismatches,
        eligibleDirectionSamples: eligibleDirection,
        confirmedDirectionSamples: confirmedDirection,
        correctConfirmedDirectionSamples: correctConfirmedDirection,
        earlyChargingSamples: earlyCharging,
        correctEarlyChargingSamples: correctEarlyCharging,
        stablePowerSamples: stablePower,
        correctStableDirectionSamples: correctStableDirection,
        positiveAcceptedPowerSamples: positiveAcceptedPower,
        acceptedPowerOnNetDischargingSamples: acceptedOnDischarging,
        zeroInputAcceptedSamples: zeroInputAccepted,
        adapterComparableSamples: adapterComparable,
        adapterAcceptedSamples: adapterAccepted,
        adapterMeanAbsoluteErrorWatts: rounded(mean(adapterErrors)),
        adapterMeanAbsolutePercentageError: rounded(mean(adapterPercentageErrors)),
        systemLoadComparableSamples: loadComparable,
        systemLoadAcceptedSamples: loadAccepted,
        systemLoadConflictSamples: loadConflicts,
        capacityRecalibrationFrames: recalibrationFrames,
        capacityRecalibrationBlockedFrames: recalibrationBlocked,
        rollingFormulaComparableSamples: rollingFormulaComparable,
        rollingFormulaMatchedSamples: rollingFormulaMatched,
        rollingFormulaMeanAbsoluteErrorWatts: rounded(mean(rollingFormulaErrors)),
        capacityPowerComparableSamples: capacityComparable,
        capacityPowerMeanAbsoluteErrorWatts: rounded(mean(capacityErrors)),
        capacityPowerMeanAbsolutePercentageError: rounded(mean(capacityPercentageErrors)),
        maximumAcceptedChargingPowerWatts: rounded(maximumAccepted),
        stageCounts: stageCounts,
        segments: segmentSummaries
    ), trace)
}

guard CommandLine.arguments.count == 2 else {
    fputs("用法：BatteryMonitor-UserTest <project-root>\n", stderr)
    exit(2)
}

do {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let outputDirectory = root.appendingPathComponent(
        "QATests/Run/Telemetry/PowerMeasurementBacktest", isDirectory: true
    )
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    var summaries: [DatasetSummary] = []
    var traceLines: [String] = []
    for dataset in datasets {
        let (summary, trace) = try summarize(root: root, dataset: dataset)
        summaries.append(summary)
        if traceLines.isEmpty { traceLines.append(trace[0]) }
        traceLines.append(contentsOf: trace.dropFirst())
        print("  ✓ \(dataset.name)：\(summary.samples) 帧，\(summary.distinctGaugeFrames) 个Gauge帧")
    }
    let generatedAt = ISO8601DateFormatter().string(from: Date())
    let aggregate = AggregateSummary(
        generatedAt: generatedAt,
        resolver: "PowerAssessmentResolver (current production source)",
        truthRule: "Within each unchanged connection segment lasting >=110s, sign of delta(AppleRawCurrentCapacity-AppleRawMaxCapacity), abs(delta)>=5mAh",
        datasets: summaries
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(aggregate).write(
        to: outputDirectory.appendingPathComponent("report.json"), options: .atomic
    )
    try traceLines.joined(separator: "\n").appending("\n").write(
        to: outputDirectory.appendingPathComponent("trace.csv"), atomically: true, encoding: .utf8
    )
    print("✅ 历史回放完成：\(summaries.reduce(0) { $0 + $1.samples }) 帧")
    print("REPORT_JSON=\(outputDirectory.appendingPathComponent("report.json").path)")
    print("TRACE_CSV=\(outputDirectory.appendingPathComponent("trace.csv").path)")
} catch {
    fputs("❌ 历史回放失败：\(error.localizedDescription)\n", stderr)
    exit(1)
}
