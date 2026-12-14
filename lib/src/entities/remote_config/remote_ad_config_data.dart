import 'package:audienzz_sdk_flutter/src/entities/remote_config/fit_filter.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/size_mapping.dart';

class RemoteAdConfigData {
  const RemoteAdConfigData({
    required this.adType,
    this.refreshTimeSeconds,
    this.prefetchDistanceDp,
    this.lazyLoad,
    this.resizeToPrebidCreative,
    this.scrollAwareLoading,
    this.scrollMinDwellMs,
    this.stickyMaxHeight,
    this.stickyTopOffset,
    this.preloadDistancePages,
    this.refreshOnBack = false,
    this.fitFilter,
    this.sizeMapping,
    this.clearDistanceDp,
    this.refreshOnReturnMinSeconds,
    this.refreshOnReturnDistanceDp,
  });

  factory RemoteAdConfigData.fromJson(Map<String, dynamic> json) {
    return RemoteAdConfigData(
      adType: json['adType'] as String,
      // decodeIfPresent equivalent: returns null for both absent keys and JSON null,
      // so callers apply a default via the null-coalescing operator.
      refreshTimeSeconds: json['refreshTimeSeconds'] as int?,
      prefetchDistanceDp: json['prefetchDistanceDp'] as int?,
      lazyLoad: json['lazyLoad'] as bool?,
      resizeToPrebidCreative: json['resizeToPrebidCreative'] as bool?,
      scrollAwareLoading: json['scrollAwareLoading'] as bool?,
      scrollMinDwellMs: json['scrollMinDwellMs'] as int?,
      stickyMaxHeight: json['stickyMaxHeight'] as int?,
      stickyTopOffset: json['stickyTopOffset'] as int?,
      // Lenient: anything but a non-negative whole number is treated as absent
      // and never fails the ad config, so a malformed value only costs the
      // backend override, not the placement.
      preloadDistancePages: _nonNegativeInt(json['preloadDistancePages']),
      // Only a JSON boolean `true` turns it on.
      refreshOnBack: json['refreshOnBack'] == true,
      fitFilter: FitFilter.fromJson(json['fitFilter']),
      sizeMapping: SizeMapping.fromJson(json['sizeMapping']),
      // Lenient like preloadDistancePages: anything but a non-negative whole
      // number is off, as in the native SDKs.
      clearDistanceDp: _nonNegativeInt(json['clearDistanceDp']),
      refreshOnReturnMinSeconds:
          _nonNegativeInt(json['refreshOnReturnMinSeconds']),
      refreshOnReturnDistanceDp:
          _nonNegativeInt(json['refreshOnReturnDistanceDp']),
    );
  }

  final String adType;

  /// Seconds between auto-refresh cycles. `null` when absent or null in the remote payload.
  final int? refreshTimeSeconds;

  /// Prefetch margin in logical pixels (dp). `null` when absent or null in the remote payload,
  /// which means no prefetch (0). Maps to `prefetchMarginDp` on Android and
  /// `prefetchMarginPoints` on iOS.
  final int? prefetchDistanceDp;

  /// Whether the banner defers its auction until it approaches the viewport.
  /// `null` when absent or null in the remote payload; the SDK default applies.
  final bool? lazyLoad;

  /// Whether a banner whose Prebid creative rendered is sized to the winning
  /// Prebid bid (`hb_size`) instead of the GAM creative it was rendered in,
  /// e.g. a 300x250 Prebid ad that GAM placed in a 300x600 creative, or a
  /// 300x600 one placed in a 300x250 creative. A creative GAM served itself
  /// keeps GAM's size. `null` (absent) means on; `false` opts the placement
  /// out.
  final bool? resizeToPrebidCreative;

  /// Scroll-aware loading: hold requests while the reader scrolls past the
  /// slot too fast to see it, drop a request whose slot left the prefetch zone
  /// before GAM is asked, and keep a delivered `AudienzzBanner` ad alive while
  /// a list recycles its slot. Lazy banners only. `null` (absent) means off.
  final bool? scrollAwareLoading;

  /// Minimum time (ms) the slot must be able to stay on screen to be worth a
  /// request while scroll-aware loading is on. `null` falls back to 1000.
  final int? scrollMinDwellMs;

  /// Reserved height (dp/pt) for [AudienzzStickyAdWrapper].
  /// `null` falls back to the SDK default (600).
  final int? stickyMaxHeight;

  /// Y offset (dp/pt) from the scroll viewport top where the sticky ad pins.
  /// `null` falls back to 0 (or the scroll view's safe-area padding on iOS).
  final int? stickyTopOffset;

  /// How many pages (ePaper tiles) before the reader reaches it an
  /// `AudienzzGalleryAd` slot requests its ad. `null` when absent, negative or
  /// not a whole number; `AudienzzGalleryAds` then uses its local default (2).
  final int? preloadDistancePages;

  /// Gallery ads: reload the slot's ad when the reader comes back to the
  /// gallery (an article closed, the app back from the background), like every
  /// other banner. `false` (the default, and anything but a JSON `true`) keeps
  /// the ad across leaving and returning.
  final bool refreshOnBack;

  /// Fit filter: request only the sizes that fit the slot. `null` (off, all
  /// configured sizes) when absent or not an object.
  final FitFilter? fitFilter;

  /// Size mapping: per slot width (and window height) the sizes that replace
  /// the top-level lists, before the fit filter. `null` (off) when absent,
  /// empty or without a valid rule.
  final SizeMapping? sizeMapping;

  /// `AudienzzBanner`: farther than this (dp/pt) from the visible area, the
  /// slot's ad is destroyed and the slot keeps its height; back within the
  /// prefetch distance, a new auction runs in the same slot. `null` (absent,
  /// negative or not a whole number) is off. Needs lazy loading and a value
  /// above both the prefetch and the return distance, otherwise it is ignored.
  final int? clearDistanceDp;

  /// `AudienzzBanner`: a slot that still shows its ad refreshes when it comes
  /// back within [refreshOnReturnDistanceDp], if the ad is at least this many
  /// seconds old. `null` is off.
  final int? refreshOnReturnMinSeconds;

  /// The distance (dp/pt) that counts as "back" for
  /// [refreshOnReturnMinSeconds]; `null` uses the prefetch distance. With `0`
  /// the slot has to be on screen and refresh-eligible for 1 s first.
  final int? refreshOnReturnDistanceDp;

  /// Same bounds as the native SDKs (a 32-bit Int): a larger number, or a
  /// non-finite one (`1e309` decodes to infinity), is treated as absent.
  static const _maxInt32 = 2147483647;

  static int? _nonNegativeInt(Object? value) {
    if (value is int) {
      return value >= 0 && value <= _maxInt32 ? value : null;
    }
    if (value is double &&
        value.isFinite &&
        value >= 0 &&
        value <= _maxInt32 &&
        value == value.roundToDouble()) {
      return value.toInt();
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'adType': adType,
        if (refreshTimeSeconds != null)
          'refreshTimeSeconds': refreshTimeSeconds,
        if (prefetchDistanceDp != null)
          'prefetchDistanceDp': prefetchDistanceDp,
        if (lazyLoad != null) 'lazyLoad': lazyLoad,
        if (resizeToPrebidCreative != null)
          'resizeToPrebidCreative': resizeToPrebidCreative,
        if (scrollAwareLoading != null)
          'scrollAwareLoading': scrollAwareLoading,
        if (scrollMinDwellMs != null) 'scrollMinDwellMs': scrollMinDwellMs,
        if (stickyMaxHeight != null) 'stickyMaxHeight': stickyMaxHeight,
        if (stickyTopOffset != null) 'stickyTopOffset': stickyTopOffset,
        if (preloadDistancePages != null)
          'preloadDistancePages': preloadDistancePages,
        if (refreshOnBack) 'refreshOnBack': true,
        if (fitFilter != null) 'fitFilter': fitFilter!.toJson(),
        if (sizeMapping != null) 'sizeMapping': sizeMapping!.toJson(),
        if (clearDistanceDp != null) 'clearDistanceDp': clearDistanceDp,
        if (refreshOnReturnMinSeconds != null)
          'refreshOnReturnMinSeconds': refreshOnReturnMinSeconds,
        if (refreshOnReturnDistanceDp != null)
          'refreshOnReturnDistanceDp': refreshOnReturnDistanceDp,
      };
}
