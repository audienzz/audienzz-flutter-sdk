/// Per-ad key-values, e.g. `{'position': ['wideboard_3']}`: sent with every
/// auction of that ad to GAM and Prebid, next to the global
/// `AudienzzTargeting` ones.
///
/// GAM: over the global key-values (a slot key wins for that ad), under the
/// SDK's own keys. Prebid: in `app.content.keywords`, combined with the global
/// key-values, e.g. `department=accueil,position=wideboard_3`. Needs a native
/// SDK with per-slot key-values; an older one ignores them.
abstract final class SlotTargeting {
  /// Keys only the SDK sets on a slot: `au_bp` (slot width, rounded down to
  /// 10) and `au_sm` (the matched size-mapping rule). Dropped from the app's
  /// and the ad config's key-values; the SDK sends its own values separately.
  static const sdkOwnedKeys = {'au_bp', 'au_sm'};

  /// Every value a list, blank keys and values dropped, and SDK-owned keys
  /// ([sdkOwnedKeys]) too.
  static Map<String, List<String>> normalize(Map<String, List<String>>? raw) {
    final result = <String, List<String>>{};
    raw?.forEach((key, values) {
      if (sdkOwnedKeys.contains(key.trim())) return;
      final cleaned = values
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty)
          .toSet()
          .toList();
      if (key.trim().isNotEmpty && cleaned.isNotEmpty) {
        result[key.trim()] = cleaned;
      }
    });
    return result;
  }

  /// The ad config's `targeting` and the app's key-values added up: a key
  /// both set gets the values of both, each once, the ad config's first
  /// (`{'position': ['wideboard_3']}` + `{'position': ['top']}` →
  /// `{'position': ['wideboard_3', 'top']}`). Neither overrides the other.
  static Map<String, List<String>> merge(
    Map<String, List<String>>? fromConfig,
    Map<String, List<String>>? fromApp,
  ) {
    final result = normalize(fromConfig);
    normalize(fromApp).forEach((key, values) {
      result[key] = {...?result[key], ...values}.toList();
    });
    return result;
  }

  /// The ad config's `targeting` object: each value a string or a list of
  /// strings. Anything else is dropped; a malformed field yields `null`, never
  /// an error.
  static Map<String, List<String>>? fromJson(Object? json) {
    if (json is! Map) return null;
    final result = <String, List<String>>{};
    json.forEach((key, value) {
      if (key is! String) return;
      final values = switch (value) {
        String v => [v],
        List<Object?> l => l.whereType<String>().toList(),
        _ => <String>[],
      };
      if (values.isNotEmpty) result[key] = values;
    });
    final normalized = normalize(result);
    return normalized.isEmpty ? null : normalized;
  }
}
