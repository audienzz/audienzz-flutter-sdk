/// One rule of the ad config's `config.sizeMapping`: from a slot width (and
/// optionally a window height) on, these sizes replace the top-level lists.
class SizeMappingRule {
  const SizeMappingRule({
    required this.minWidthDp,
    this.minHeightDp,
    this.googleAdSizes = const [],
    this.prebidAdSizes = const [],
  });

  final int minWidthDp;

  /// `null`: no height condition.
  final int? minHeightDp;

  /// `"WxH"` strings. Empty: no GAM sizes (no request) for this rule.
  final List<String> googleAdSizes;

  /// `"WxH"` strings. Empty: GAM only for this rule.
  final List<String> prebidAdSizes;

  static final _size = RegExp(r'^(\d+)x(\d+)$');

  static bool _validSize(Object? value) {
    if (value is! String) return false;
    final match = _size.firstMatch(value);
    if (match == null) return false;
    final w = int.tryParse(match.group(1)!);
    final h = int.tryParse(match.group(2)!);
    return w != null && h != null && w > 0 && h > 0;
  }

  static List<String> _sizes(Object? json) =>
      json is List ? json.where(_validSize).cast<String>().toList() : const [];

  static int? _wholeNumber(Object? value) {
    if (value is int) return value;
    if (value is double &&
        value.isFinite &&
        value == value.roundToDouble() &&
        value.abs() <= 2147483647) {
      return value.toInt();
    }
    return null;
  }

  /// Lenient: `null` when the rule is malformed (not an object, `minWidthDp`
  /// not a non-negative whole number, or no valid size in either list). An
  /// unparsable size (anything but `WxH` with positive integers) is dropped;
  /// a present but invalid `minHeightDp` drops the rule (`null` = absent).
  static SizeMappingRule? fromJson(Object? json) {
    if (json is! Map) return null;
    final minWidth = _wholeNumber(json['minWidthDp']);
    if (minWidth == null || minWidth < 0) return null;
    // Present (non-null) but not a positive whole number: drop the rule, so
    // a broken height limit can't let a large-size rule match everywhere.
    final rawHeight = json['minHeightDp'];
    final minHeight = rawHeight == null ? null : _wholeNumber(rawHeight);
    if (rawHeight != null && (minHeight == null || minHeight <= 0)) {
      return null;
    }
    final google = _sizes(json['googleAdSizes']);
    final prebid = _sizes(json['prebidAdSizes']);
    if (google.isEmpty && prebid.isEmpty) return null;
    return SizeMappingRule(
      minWidthDp: minWidth,
      minHeightDp: minHeight,
      googleAdSizes: google,
      prebidAdSizes: prebid,
    );
  }

  /// Whether the rule applies to a slot this wide in a window this tall.
  bool matches(double slotWidth, double windowHeight) =>
      slotWidth >= minWidthDp &&
      (minHeightDp == null || windowHeight >= minHeightDp!);

  Map<String, dynamic> toJson() => {
        'minWidthDp': minWidthDp,
        if (minHeightDp != null) 'minHeightDp': minHeightDp,
        'googleAdSizes': googleAdSizes,
        'prebidAdSizes': prebidAdSizes,
      };
}

/// Ad config `config.sizeMapping`. Absent, empty or without a valid rule:
/// `null` (off). The rules are kept sorted by `minWidthDp`, descending,
/// whatever order the backend sent.
class SizeMapping {
  SizeMapping._(this.rules);

  final List<SizeMappingRule> rules;

  static SizeMapping? fromJson(Object? json) {
    if (json is! List) return null;
    final rules = json
        .map(SizeMappingRule.fromJson)
        .whereType<SizeMappingRule>()
        .toList()
      ..sort((a, b) => b.minWidthDp.compareTo(a.minWidthDp));
    return rules.isEmpty ? null : SizeMapping._(rules);
  }

  /// The first (widest) rule that applies, or `null`.
  SizeMappingRule? match(double slotWidth, double windowHeight) {
    for (final rule in rules) {
      if (rule.matches(slotWidth, windowHeight)) return rule;
    }
    return null;
  }

  List<Map<String, dynamic>> toJson() => [for (final r in rules) r.toJson()];
}
