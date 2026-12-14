import 'dart:developer';

import 'package:audienzz_sdk_flutter/src/ads/implementation/banner_ad.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_error.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_configuration.dart';
import 'package:audienzz_sdk_flutter/src/entities/slot_targeting.dart';
import 'package:audienzz_sdk_flutter/src/remote_config/audienzz_remote_config.dart';
import 'package:audienzz_sdk_flutter/src/utils/size_fit_filter.dart';

final class RemoteBannerAd extends BannerAd {
  RemoteBannerAd({
    required this.configId,
    required super.onAdLoaded,
    required super.onAdFailedToLoad,
    super.adFormat,
    super.apiParameters,
    super.protocols,
    super.placement,
    super.playbackMethods,
    super.videoBitrate,
    super.videoDuration,
    super.pbAdSlot,
    super.gpId,
    super.impOrtbConfig,
    super.onAdClicked,
    super.onAdClosed,
    super.onAdOpened,
    super.onAdImpression,
    super.onAdSizeChanged,
    super.onAdRendered,
    // Lazy loading and the prefetch margin are deliberately not arguments:
    // they come from the ad config's `lazyLoad` and `prefetchDistanceDp`
    // alone, so a placement behaves the same in every app and on every
    // platform.
    super.pageKey,
    super.startPublisherPaused,
    Map<String, List<String>>? slotTargeting,
  })  : _sizeKeyValues = _getSizeKeyValues(configId),
        super(
          slotTargeting: SlotTargeting.merge(
            _getConfig(configId)?.targeting,
            slotTargeting,
          ),
          // GAM gets the GAM slot's sizes and Prebid gets Prebid's, the split
          // the native remote banners make. Feeding Prebid the GAM list asked
          // bidders for sizes the publisher kept out of header bidding.
          sizes: _getSizes(configId),
          prebidSizes: _getPrebidSizes(configId),
          // No Prebid sizes means the placement is sold through GAM alone.
          headerBidding: _getPrebidSizes(configId) != null,
          adUnitId: _getAdUnitId(configId),
          auConfigId: _getAuConfigId(configId),
          refreshTimeInterval: _getRefreshTime(configId),
          isAdaptiveSize: _getIsAdaptive(configId),
          adaptiveBannerConfig:
              _getConfig(configId)?.gamConfig.adaptiveBannerConfig,
          // Ad config -> SDK default, for both delivery settings.
          isLazyLoad: _getLazyLoad(configId),
          prefetchMargin: _getPrefetchMargin(configId),
          // Backend-only, like the delivery settings: off unless the ad
          // config turns it on for this placement.
          resizeToPrebidCreative:
              _getConfig(configId)?.config.resizeToPrebidCreative ?? true,
          includeFluid: _getConfig(configId)?.gamConfig.includeFluid ?? false,
          // Backend-only and off unless the ad config turns it on, so it can
          // be compared against today's loading per placement.
          scrollAwareLoading:
              _getConfig(configId)?.config.scrollAwareLoading ?? false,
          scrollMinDwellMs: _getScrollMinDwellMs(configId),
          // Always enable smart refresh for remote-config banners: count refresh time only
          // while eligible, pausing off-screen and resuming the remainder on return.
          smartRefresh: true,
        );

  /// A banner for `AudienzzGalleryAds`: everything comes from the ad config
  /// exactly as for the public constructor, except that it always loads
  /// eagerly. A gallery slot is requested ahead of time, while its tile is not
  /// built, so there is no view for a viewport trigger to watch; the gallery's
  /// page distance is the lazy rule instead.
  RemoteBannerAd._preload({
    required this.configId,
    required super.onAdLoaded,
    required super.onAdFailedToLoad,
    super.onAdSizeChanged,
    super.onAdRendered,
    super.pageKey,
  })  : _sizeKeyValues = _getSizeKeyValues(configId),
        super(
          slotTargeting: SlotTargeting.merge(_getConfig(configId)?.targeting, null),
          sizes: _getSizes(configId),
          prebidSizes: _getPrebidSizes(configId),
          headerBidding: _getPrebidSizes(configId) != null,
          adUnitId: _getAdUnitId(configId),
          auConfigId: _getAuConfigId(configId),
          refreshTimeInterval: _getRefreshTime(configId),
          isAdaptiveSize: _getIsAdaptive(configId),
          adaptiveBannerConfig:
              _getConfig(configId)?.gamConfig.adaptiveBannerConfig,
          isLazyLoad: false,
          prefetchMargin: _getPrefetchMargin(configId),
          resizeToPrebidCreative:
              _getConfig(configId)?.config.resizeToPrebidCreative ?? true,
          includeFluid: _getConfig(configId)?.gamConfig.includeFluid ?? false,
          smartRefresh: true,
          // A reader leaves an ePaper for an article and comes back: the ad
          // they had is still the right one, and reloading it would cost the
          // slot its creative every time — unless the ad config asks for a
          // fresh one (`config.refreshOnBack`).
          keepsAdAcrossPages:
              !(_getConfig(configId)?.config.refreshOnBack ?? false),
          galleryMode: true,
        );

  final String configId;

  /// Error code passed to `onAdFailedToLoad` when the ad config's size
  /// mapping or fit filter leaves no GAM size for this slot: nothing is
  /// requested. Same code as the native SDKs (iOS
  /// `AURemoteConfigBannerView.noFittingSizeErrorCode`, Android
  /// `AudienzzRemoteBannerView.NO_FITTING_SIZE_ERROR_CODE`).
  static const noFittingSizeErrorCode = 1001;

  final Map<String, List<String>> _sizeKeyValues;

  /// `au_bp` / `au_sm` for this slot (see [SizePlan.keyValues]). SDK-owned:
  /// sent through the native SDK's own layer, never from the app or the ad
  /// config's `targeting` (see [SlotTargeting.sdkOwnedKeys]).
  @override
  Map<String, List<String>> get sdkSlotTargeting => _sizeKeyValues;

  static RemoteAdConfiguration? _getConfig(String configId) {
    return AudienzzRemoteConfig.instance.remoteConfigFor(configId);
  }

  /// The sizes for the current window: the ad config's size-mapping rule
  /// (if any) replaces the top-level lists, then the fit filter cuts them
  /// (see [SizePlan]).
  static SizePlan _getPlan(String configId) {
    final config = _getConfig(configId);
    return SizePlan.resolve(
      googleAdSizes: config?.gamConfig.adSizes ?? const [],
      prebidAdSizes: config?.prebidConfig.adSizes ?? const [],
      sizeMapping: config?.config.sizeMapping,
      fitFilter: config?.config.fitFilter,
      space: FitSpace.current(),
    );
  }

  /// GAM sizes of the plan (see [_getPlan]).
  static Set<AdSize> _getSizes(String configId) =>
      _getPlan(configId).googleSizes.toSet();

  /// `au_bp` (the slot width, rounded down to 10) when the fit filter or the
  /// size mapping is on, and `au_sm` (the matched rule's `minWidthDp`) when a
  /// size-mapping rule matched.
  static Map<String, List<String>> _getSizeKeyValues(String configId) {
    final config = _getConfig(configId);
    return SizePlan.keyValues(
      fitFilter: config?.config.fitFilter,
      sizeMapping: config?.config.sizeMapping,
      matchedRule: _getPlan(configId).matchedRule,
      space: FitSpace.current(),
    );
  }

  /// Prebid sizes of the plan, largest first — the order the native remote
  /// banners use, and the one that decides Prebid's primary size.
  ///
  /// `null` when none remain. The banner then serves GAM-only
  /// (`headerBidding: false`), as the native remote banners do; the plugins
  /// still build their Prebid ad unit from [sizes], which is never sent.
  static Set<AdSize>? _getPrebidSizes(String configId) {
    final sizes = _getPlan(configId).prebidSizes.toList()
      ..sort((a, b) => (b.width * b.height).compareTo(a.width * a.height));
    return sizes.isEmpty ? null : sizes.toSet();
  }

  static String _getAdUnitId(String configId) {
    return _getConfig(configId)?.gamConfig.adUnitPath ?? '';
  }

  static String _getAuConfigId(String configId) {
    return _getConfig(configId)?.prebidConfig.placementId ?? '';
  }

  /// Lazy when the ad config says nothing, like every other platform.
  ///
  /// Flutter's lazy path needs the platform view to exist and be sized before
  /// a viewport verdict can be produced, so an integration must mount its
  /// `AdWidget` (or a sized placeholder around it) before `load()` completes.
  /// One that mounts it only after `onAdLoaded` never loads: no widget, no
  /// viewport, no load, no callback. See the lazy-loading note in the README.
  static const _defaultLazyLoad = true;

  static bool _getLazyLoad(String configId) {
    return _getConfig(configId)?.config.lazyLoad ?? _defaultLazyLoad;
  }

  /// The ad config's refresh interval, in milliseconds.
  ///
  /// A missing or `null` `refreshTimeSeconds` means **no periodic refresh** for
  /// this placement, the same as an explicit `0`. It is sent to native as an
  /// explicit `0` rather than omitted, so neither plugin can fall back to a
  /// default interval of its own.
  static int _getRefreshTime(String configId) {
    final seconds = _getConfig(configId)?.config.refreshTimeSeconds ?? 0;
    return seconds * 1000;
  }

  /// The ad config's `prefetchDistanceDp`. Absent or `null` means **no
  /// prefetch**: the first request starts when the slot enters the viewport,
  /// as in the native SDKs (it used to mean a hidden 200). Maps to
  /// `prefetchMarginDp` on Android and `prefetchMarginPoints` on iOS.
  static int _getPrefetchMargin(String configId) {
    return _getConfig(configId)?.config.prefetchDistanceDp ?? 0;
  }

  static int _getScrollMinDwellMs(String configId) {
    final ms = _getConfig(configId)?.config.scrollMinDwellMs;
    return ms != null && ms > 0 ? ms : 1000;
  }

  static bool _getIsAdaptive(String configId) {
    return _getConfig(configId)?.gamConfig.adaptiveBannerConfig?.enabled ??
        false;
  }

  @override
  Future<void> load() async {
    if (_getConfig(configId) == null) {
      log('Config with id $configId not found');
      onAdFailedToLoad(
        this,
        AdError(code: -1, message: 'Config with id $configId not found'),
      );
      return;
    }
    // Config-derived fields (adUnitId, sizes, …) are resolved once at
    // construction. If this ad was built before remote config was available,
    // they were baked empty even though the config exists now — that would be
    // a silent no-fill. Surface it instead of loading an unusable request.
    if (adUnitId.isEmpty ||
        (sizes.isEmpty &&
            _getConfig(configId)?.config.fitFilter == null &&
            _getConfig(configId)?.config.sizeMapping == null)) {
      log('RemoteBannerAd "$configId" was constructed before remote config '
          'was available; its ad unit/sizes are empty.');
      onAdFailedToLoad(
        this,
        AdError(
          code: -1,
          message: 'RemoteBannerAd "$configId" was constructed before remote '
              'config was available. Construct it after awaiting '
              'initializeRemote().',
        ),
      );
      return;
    }
    // With the fit filter on, no configured GAM size may fit the slot, and a
    // size-mapping rule may list no GAM size: nothing is requested then (as
    // the native SDKs skip the request).
    if (sizes.isEmpty) {
      log('RemoteBannerAd $configId: no configured size fits '
          '${FitSpace.current()} — not requesting');
      onAdFailedToLoad(
        this,
        const AdError(
          code: noFittingSizeErrorCode,
          message: 'No configured ad size fits the slot',
        ),
      );
      return;
    }
    return super.load();
  }
}

/// Creates the eager [RemoteBannerAd] an `AudienzzGalleryAds` slot preloads.
/// SDK-internal: hidden from the package's public exports.
RemoteBannerAd preloadRemoteBannerAd({
  required String configId,
  required void Function(BannerAd ad) onAdLoaded,
  required void Function(BannerAd ad, AdError? error) onAdFailedToLoad,
  void Function(BannerAd ad, AdSize size)? onAdSizeChanged,
  void Function(BannerAd ad, AdSize size)? onAdRendered,
  String? pageKey,
}) =>
    RemoteBannerAd._preload(
      configId: configId,
      onAdLoaded: onAdLoaded,
      onAdFailedToLoad: onAdFailedToLoad,
      onAdSizeChanged: onAdSizeChanged,
      onAdRendered: onAdRendered,
      pageKey: pageKey,
    );
