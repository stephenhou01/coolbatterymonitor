import Foundation
import Observation

/// Owns only the user's per-group overview ordering. Metric membership remains
/// canonical in `DashboardOverviewMetricGroup.defaultMetrics` and cannot be
/// changed by drag and drop.
@Observable
final class DashboardOverviewSettings {
    static let shared = DashboardOverviewSettings()

    private static let orderKeyPrefix = "dashboard.overview.metricOrder."

    @ObservationIgnored private let defaults: UserDefaults
    private var orderedMetrics: [DashboardOverviewMetricGroup: [DashboardOverviewMetric]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        orderedMetrics = Dictionary(uniqueKeysWithValues: DashboardOverviewMetricGroup.allCases.map { group in
            let savedIDs = defaults.array(forKey: Self.orderKey(for: group)) as? [String]
            return (group, Self.normalized(savedIDs: savedIDs, for: group))
        })
    }

    func metrics(in group: DashboardOverviewMetricGroup) -> [DashboardOverviewMetric] {
        orderedMetrics[group] ?? group.defaultMetrics
    }

    /// Moving onto a metric places the dragged metric in that metric's current
    /// slot. Both values must belong to the same canonical group.
    @discardableResult
    func move(
        _ metric: DashboardOverviewMetric,
        onto target: DashboardOverviewMetric,
        in group: DashboardOverviewMetricGroup
    ) -> Bool {
        guard let metrics = Self.orderByMoving(
            metric,
            onto: target,
            in: self.metrics(in: group),
            allowed: group.defaultMetrics
        ) else { return false }
        return commit(metrics, in: group)
    }

    /// Pure target-card reorder retained for settings tests and non-gesture
    /// callers. The live drag path below uses the centre-line destination index.
    static func orderByMoving(
        _ metric: DashboardOverviewMetric,
        onto target: DashboardOverviewMetric,
        in metrics: [DashboardOverviewMetric],
        allowed: [DashboardOverviewMetric]
    ) -> [DashboardOverviewMetric]? {
        guard metric != target,
              allowed.contains(metric),
              allowed.contains(target),
              let targetIndex = metrics.firstIndex(of: target) else { return nil }

        return orderByMoving(
            metric,
            to: targetIndex,
            in: metrics,
            allowed: allowed
        )
    }

    /// Returns the slot occupied by the dragged card after its centre crosses
    /// the fixed centre line of another card. Equality does not reorder; only a
    /// real left/right relationship change completes the squeeze transition.
    static func destinationIndex(
        forDraggedCenterX centerX: Double,
        comparedWith otherCenterXs: [Double]
    ) -> Int {
        otherCenterXs.filter { centerX > $0 }.count
    }

    /// Pure index-based reorder used by the centre-line drag interaction.
    static func orderByMoving(
        _ metric: DashboardOverviewMetric,
        to destinationIndex: Int,
        in metrics: [DashboardOverviewMetric],
        allowed: [DashboardOverviewMetric]
    ) -> [DashboardOverviewMetric]? {
        guard allowed.contains(metric),
              let sourceIndex = metrics.firstIndex(of: metric),
              metrics.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return nil }

        var result = metrics
        let moved = result.remove(at: sourceIndex)
        result.insert(moved, at: min(destinationIndex, result.count))
        return result
    }

    /// Commits an already-previewed order only when it is an exact permutation
    /// of the group's canonical members. Cross-group or partial payloads cannot
    /// use this path to change membership.
    @discardableResult
    func commit(
        _ metrics: [DashboardOverviewMetric],
        in group: DashboardOverviewMetricGroup
    ) -> Bool {
        guard metrics.count == group.defaultMetrics.count,
              Set(metrics) == Set(group.defaultMetrics) else { return false }
        let changed = metrics != self.metrics(in: group)
        orderedMetrics[group] = metrics
        defaults.set(metrics.map(\.rawValue), forKey: Self.orderKey(for: group))
        return changed
    }

    private static func orderKey(for group: DashboardOverviewMetricGroup) -> String {
        orderKeyPrefix + group.rawValue
    }

    private static func normalized(
        savedIDs: [String]?,
        for group: DashboardOverviewMetricGroup
    ) -> [DashboardOverviewMetric] {
        guard let savedIDs else { return group.defaultMetrics }
        let allowed = Set(group.defaultMetrics)
        var seen = Set<DashboardOverviewMetric>()
        var result = savedIDs.compactMap(DashboardOverviewMetric.init(rawValue:)).filter {
            allowed.contains($0) && seen.insert($0).inserted
        }
        result.append(contentsOf: group.defaultMetrics.filter { seen.insert($0).inserted })
        return result
    }
}
