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
    ///
    /// `sdk`: the SDK's own key-values Dart works out (`au_bp`, `au_sm`). A native SDK that owns
    /// these keys drops them from the app's layer, so they go to its SDK layer (`setSdkKeyValues:`);
    /// an older one has no such layer and gets them with the app's.
    static func apply(_ targeting: [String: [String]], to owner: NSObject?, clearing: Bool = false,
                      sdk: [String: [String]] = [:]) {
        guard clearing || !targeting.isEmpty || !sdk.isEmpty, let owner,
              owner.responds(to: NSSelectorFromString("slotTargeting")),
              let slot = owner.value(forKey: "slotTargeting") as? NSObject else { return }
        let replace = NSSelectorFromString("replaceWith:")
        guard slot.responds(to: replace) else { return }
        let setSdk = NSSelectorFromString("setSdkKeyValues:")
        if sdk.isEmpty || slot.responds(to: setSdk) {
            slot.perform(replace, with: targeting as NSDictionary)
            if !sdk.isEmpty {
                slot.perform(setSdk, with: sdk.compactMapValues(\.first) as NSDictionary)
            }
        } else {
            slot.perform(replace, with: targeting.merging(sdk) { $1 } as NSDictionary)
        }
    }
}
