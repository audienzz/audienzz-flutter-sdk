import 'dart:ui' as ui;

import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/fit_filter.dart';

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
