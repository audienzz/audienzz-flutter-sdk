import 'dart:ui' as ui;

import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/fit_filter.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/size_mapping.dart';
import 'package:audienzz_sdk_flutter/src/utils/ad_size_mapper.dart';

/// The space a slot has, in logical pixels (dp/pt).
class FitSpace {
  const FitSpace({required this.width, required this.viewportHeight});

  final double width;
  final double viewportHeight;

  /// The app window (split screen and Stage Manager included). Flutter builds
  /// the ad before its widget is laid out, so the window width stands in for
  /// the slot width: a slot with side padding is treated as full width.
  static FitSpace current() {
    final view = ui.PlatformDispatcher.instance.implicitView ??
        (ui.PlatformDispatcher.instance.views.isEmpty
            ? null
            : ui.PlatformDispatcher.instance.views.first);
    if (view == null || view.devicePixelRatio <= 0) {
      return const FitSpace(width: 0, viewportHeight: 0);
    }
    final size = view.physicalSize / view.devicePixelRatio;
    return FitSpace(width: size.width, viewportHeight: size.height);
  }

  @override
  String toString() => '${width.round()}x${viewportHeight.round()}';
}

/// Keeps only the configured ad sizes that fit a slot (ad config
/// `config.fitFilter`). Same rules as the native SDKs (iOS `AUSizeFitFilter`,
/// Android `SizeFitFilter`):
///
/// A size is kept when it is no wider than the slot and, with
/// `maxHeightRatio`, no taller than that share of the viewport height.
/// `minWidthRatio` then drops sizes narrower than that share of the slot
/// width, but only when at least one wider size remains. The order of the
/// configured list is kept. With the filter off (or nothing to measure) the
/// list is returned unchanged.
class SizeFitFilter {
  SizeFitFilter._();

  static List<AdSize> filter(
    Iterable<AdSize> sizes,
    FitFilter? settings,
    FitSpace space,
  ) {
    final all = sizes.toList();
    if (settings == null || space.width <= 0) return all;
    final maxHeight = settings.maxHeightRatio;
    final fitting = all.where((size) {
      if (size.width > space.width) return false;
      if (maxHeight != null &&
          space.viewportHeight > 0 &&
          size.height > maxHeight * space.viewportHeight) {
        return false;
      }
      return true;
    }).toList();
    final minWidth = settings.minWidthRatio;
    if (minWidth == null || minWidth <= 0) return fitting;
    final wideEnough =
        fitting.where((size) => size.width >= minWidth * space.width).toList();
    return wideEnough.isEmpty ? fitting : wideEnough;
  }

  /// The `au_bp` key-value: the slot width rounded down to 10.
  static String breakpointValue(FitSpace space) =>
      ((space.width ~/ 10) * 10).toString();
}

/// The sizes a remote banner requests: the size-mapping rule for the space
/// (if any) replaces the top-level lists, then the fit filter runs on them.
/// Same order as the native SDKs.
class SizePlan {
  const SizePlan({
    required this.googleSizes,
    required this.prebidSizes,
    this.matchedRule,
  });

  /// GAM sizes, in configured order. Empty: no request.
  final List<AdSize> googleSizes;

  /// Prebid sizes, in configured order (unsorted). Empty: GAM only.
  final List<AdSize> prebidSizes;

  /// The size-mapping rule that matched, or `null`.
  final SizeMappingRule? matchedRule;

  static SizePlan resolve({
    required List<String> googleAdSizes,
    required List<String> prebidAdSizes,
    SizeMapping? sizeMapping,
    FitFilter? fitFilter,
    required FitSpace space,
  }) {
    // Nothing measured: no rule can be chosen reliably; top-level lists.
    final rule = space.width > 0
        ? sizeMapping?.match(space.width, space.viewportHeight)
        : null;
    final google = rule?.googleAdSizes ?? googleAdSizes;
    final prebid = rule?.prebidAdSizes ?? prebidAdSizes;
    return SizePlan(
      googleSizes:
          SizeFitFilter.filter(AdSizeMapper.map(google), fitFilter, space),
      prebidSizes:
          SizeFitFilter.filter(AdSizeMapper.map(prebid), fitFilter, space),
      matchedRule: rule,
    );
  }

  /// Remote key-values for the plan: `au_bp` (slot width rounded down to 10)
  /// when the fit filter or the size mapping is on and the width was
  /// measured; `au_sm` (the matched rule's `minWidthDp`) when a rule matched.
  static Map<String, List<String>> keyValues({
    required FitFilter? fitFilter,
    required SizeMapping? sizeMapping,
    required SizeMappingRule? matchedRule,
    required FitSpace space,
  }) =>
      {
        if ((fitFilter != null || sizeMapping != null) && space.width > 0)
          'au_bp': [SizeFitFilter.breakpointValue(space)],
        if (matchedRule != null) 'au_sm': ['${matchedRule.minWidthDp}'],
      };
}
