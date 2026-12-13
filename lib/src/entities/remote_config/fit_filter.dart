/// Ad config `config.fitFilter`: request only the sizes that fit the slot.
/// The backend sends the block only when it is on.
class FitFilter {
  const FitFilter({this.maxHeightRatio, this.minWidthRatio});

  /// Lenient: a block that is not an object is `null` (off); a ratio outside
  /// its range or not a number is dropped, which turns that one check off.
  static FitFilter? fromJson(Object? json) {
    if (json is! Map) return null;
    double? ratio(Object? value) =>
        value is num && value.isFinite ? value.toDouble() : null;
    final maxHeight = ratio(json['maxHeightRatio']);
    final minWidth = ratio(json['minWidthRatio']);
    return FitFilter(
      maxHeightRatio: maxHeight != null && maxHeight > 0 && maxHeight <= 1
          ? maxHeight
          : null,
      minWidthRatio:
          minWidth != null && minWidth >= 0 && minWidth < 1 ? minWidth : null,
    );
  }

  /// A size is kept only if its height is at most this share of the viewport
  /// height. (0, 1].
  final double? maxHeightRatio;

  /// Sizes narrower than this share of the slot width are dropped, as long as
  /// a wider one remains. [0, 1).
  final double? minWidthRatio;

  Map<String, dynamic> toJson() => {
        if (maxHeightRatio != null) 'maxHeightRatio': maxHeightRatio,
        if (minWidthRatio != null) 'minWidthRatio': minWidthRatio,
      };

  @override
  bool operator ==(Object other) =>
      other is FitFilter &&
      other.maxHeightRatio == maxHeightRatio &&
      other.minWidthRatio == minWidthRatio;

  @override
  int get hashCode => Object.hash(maxHeightRatio, minWidthRatio);
}
