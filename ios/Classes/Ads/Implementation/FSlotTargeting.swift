import Foundation

/// The `slotTargeting` load argument: per-ad key-values for the native ad's `AUSlotTargeting`.
///
/// Called dynamically, so the plugin builds and runs against a native SDK without per-slot
/// key-values; there it does nothing.
enum FSlotTargeting {
    /// key -> list of strings from the method-channel arguments; anything else is dropped.
    static func read(_ raw: Any?) -> [String: [String]] {
        guard let map = raw as? [String: Any] else { return [:] }
        var result: [String: [String]] = [:]
        for (key, value) in map {
            let values = (value as? [Any])?.compactMap { $0 as? String } ?? (value as? String).map { [$0] } ?? []
            if !values.isEmpty { result[key] = values }
        }
        return result
    }

    /// Replaces the app's slot key-values on `owner` (any original ad view). Before its first load;
    /// `clearing` also sends an empty map, to drop keys set before (an anchor's live update).
    static func apply(_ targeting: [String: [String]], to owner: NSObject?, clearing: Bool = false) {
        guard clearing || !targeting.isEmpty, let owner,
              owner.responds(to: NSSelectorFromString("slotTargeting")),
              let slot = owner.value(forKey: "slotTargeting") as? NSObject else { return }
        let replace = NSSelectorFromString("replaceWith:")
        guard slot.responds(to: replace) else { return }
        slot.perform(replace, with: targeting as NSDictionary)
    }
}
