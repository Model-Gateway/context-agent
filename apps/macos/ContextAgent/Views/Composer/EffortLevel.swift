import SwiftUI

/// One reasoning-effort level a model offers (`model.reasoning_effort`).
struct EffortLevel: Identifiable, Equatable {
    /// The config value; "" is Auto (no value sent, the model decides).
    let value: String
    let title: String
    let description: String

    var id: String { value }
    var isUltra: Bool { value == "ultra" }

    static let auto = EffortLevel(value: "", title: "Auto", description: "The model decides")
    static let ultra = EffortLevel(value: "ultra", title: "Ultra", description: "The model's strongest effort, plus sub-agents in parallel")
    /// Offered for a model models.dev does not know.
    static let standard = ["low", "medium", "high"]

    /// The values models.dev lists, weakest first, with a few words each.
    private static let known: [EffortLevel] = [
        EffortLevel(value: "none", title: "None", description: "No reasoning"),
        EffortLevel(value: "minimal", title: "Minimal", description: "Barely any reasoning"),
        EffortLevel(value: "low", title: "Low", description: "Fastest replies"),
        EffortLevel(value: "medium", title: "Medium", description: "Balanced"),
        EffortLevel(value: "high", title: "High", description: "Deeper reasoning"),
        EffortLevel(value: "xhigh", title: "Extra high", description: "Deeper still"),
        EffortLevel(value: "max", title: "Max", description: "The model's maximum"),
    ]

    /// Auto, the effort values the model accepts as models.dev lists them
    /// (`standard` when it does not know the model), then Ultra.
    static func levels(for values: [String]?) -> [EffortLevel] {
        [auto] + (values ?? standard).filter { $0 != ultra.value && !$0.isEmpty }.map { level(for: $0) } + [ultra]
    }

    /// The effort slider's stops, weakest first: every level but Auto, which
    /// is a switch. A value in use that the model does not offer (set in
    /// config.toml, or for another model) keeps a stop of its own.
    static func stops(for values: [String]?, current: String) -> [EffortLevel] {
        var stops = levels(for: values).filter { $0 != auto }
        let current = level(for: current)
        if current != auto, !stops.contains(current) { stops.append(current) }
        return stops.sorted { $0.rank < $1.rank }
    }

    private var rank: Int {
        isUltra ? Int.max : Self.known.firstIndex(of: self) ?? Self.known.count
    }

    /// The level for a config value; an unknown value gets a plain name of its own.
    static func level(for value: String?) -> EffortLevel {
        let value = value ?? ""
        return ([auto, ultra] + known).first { $0.value == value }
            ?? EffortLevel(value: value, title: value.prefix(1).uppercased() + value.dropFirst(), description: "The model's own setting")
    }
}
