import Foundation
import Observation
import SwiftUI

/// Owns the single opt-in preference for exposing low-level system identifiers.
/// Collection and calculation continue to use the original field names; this
/// setting only changes how evidence is presented to the user.
@Observable
final class SystemFieldDisplaySettings {
    static let shared = SystemFieldDisplaySettings()

    private static let preferenceKey = "app.technical.showSystemFieldNames"
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var showSystemFieldNames: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showSystemFieldNames = defaults.object(forKey: Self.preferenceKey) as? Bool ?? false
    }

    func setShowSystemFieldNames(_ enabled: Bool) {
        guard showSystemFieldNames != enabled else { return }
        showSystemFieldNames = enabled
        defaults.set(enabled, forKey: Self.preferenceKey)
    }
}

/// A value environment keeps read-only consumers lightweight and gives test or
/// snapshot roots a safe default. The settings page receives the observable
/// owner separately so it can persist changes.
private struct ShowSystemFieldNamesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var showSystemFieldNames: Bool {
        get { self[ShowSystemFieldNamesKey.self] }
        set { self[ShowSystemFieldNamesKey.self] = newValue }
    }
}

/// The only presentation boundary allowed to turn raw identifiers into neutral
/// labels. Keeping this pure makes the off/on contract directly testable.
enum SystemFieldPresentation {
    static func fieldLabel(rawName: String, friendlyName: String, showRaw: Bool) -> String {
        guard !showRaw else { return rawName }
        return containsLowLevelIdentifier(friendlyName, rawFieldNames: [rawName])
            ? dashboardText("p.system_field_parameter_alias")
            : friendlyName
    }

    static func detail(meaning: String,
                       note: String,
                       recommendation: String = "",
                       rawFieldNames: [String] = []) -> String {
        let candidates = [note, recommendation, meaning]
            .filter { !$0.isEmpty }
            .filter { !containsLowLevelIdentifier($0, rawFieldNames: rawFieldNames) }
        return candidates.first ?? dashboardText("p.system_field_parameter_alias")
    }

    static func formula(_ rawFormula: String, showRaw: Bool) -> String {
        guard !showRaw else { return rawFormula }
        return containsLowLevelIdentifier(rawFormula, rawFieldNames: [])
            ? dashboardText("p.system_field_formula_alias")
            : rawFormula
    }

    static func substitution(_ rawSubstitution: String, showRaw: Bool) -> String {
        guard !showRaw else { return rawSubstitution }
        return containsLowLevelIdentifier(rawSubstitution, rawFieldNames: [])
            ? dashboardText("p.system_field_substitution_alias")
            : rawSubstitution
    }

    static func source(_ rawSource: String,
                       rawFieldNames: [String],
                       showRaw: Bool) -> String {
        guard !showRaw, containsLowLevelIdentifier(rawSource, rawFieldNames: rawFieldNames) else {
            return rawSource
        }
        return dashboardText("p.system_field_source_alias")
    }

    static func sourceName(rawName: String, friendlyKey: String, showRaw: Bool) -> String {
        showRaw ? rawName : dashboardText(friendlyKey)
    }

    /// Removes only structured implementation identifiers from explanatory
    /// prose. Ordinary product wording such as Apple, Mac, macOS, or MacBook is
    /// intentionally outside this setting and remains untouched.
    static func explanatoryText(_ rawText: String,
                                rawFieldNames: [String],
                                showRaw: Bool) -> String {
        guard !showRaw else { return rawText }
        let alias = dashboardText("p.system_field_parameter_alias")
        var result = rawText
        let patterns = [
            #"(?:BatteryData|PowerTelemetryData|LifetimeData|AdapterDetails)(?:\.[A-Za-z0-9_]+)+"#,
            #"AppleSmartBattery(?:\.[A-Za-z0-9_]+)*"#,
            #"AppleRaw[A-Za-z0-9_]*"#,
            #"IOPowerSources|IOPMCopyBatteryInfo|IORegistry|IOKit|ProcessInfo"#,
        ]
        for pattern in patterns {
            result = replacingMatches(in: result, pattern: pattern, with: alias)
        }
        let fieldIdentifiers = rawFieldNames.flatMap { rawName -> [String] in
            guard rawName.count > 3, rawName != "—" else { return [] }
            let terminalName = rawName.split(separator: ".").last.map(String.init)
            return [rawName, terminalName].compactMap { $0 }
        }
        for rawName in Set(fieldIdentifiers).sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: rawName, with: alias)
        }
        return result
    }

    static func searchableText(rawName: String,
                               visibleParts: [String],
                               showRaw: Bool) -> String {
        (showRaw ? [rawName] + visibleParts : visibleParts)
            .joined(separator: " ")
            .localizedLowercase
    }

    private static func containsLowLevelIdentifier(_ text: String,
                                                   rawFieldNames: [String]) -> Bool {
        let knownMarkers = [
            "AppleSmartBattery", "AppleRaw", "IOPowerSources",
            "IOPMCopyBatteryInfo", "ProcessInfo", "IORegistry", "IOKit",
            "PowerTelemetryData.", "BatteryData.", "LifetimeData.",
            "AdapterDetails.",
        ]
        if knownMarkers.contains(where: text.contains) { return true }
        return rawFieldNames
            .filter { !$0.isEmpty && $0 != "—" }
            .contains(where: text.contains)
    }

    private static func replacingMatches(in text: String,
                                         pattern: String,
                                         with replacement: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return text }
        var result = text
        let range = NSRange(result.startIndex..<result.endIndex, in: result)
        for match in expression.matches(in: result, range: range).reversed() {
            guard let swiftRange = Range(match.range, in: result) else { continue }
            result.replaceSubrange(swiftRange, with: replacement)
        }
        return result
    }
}
