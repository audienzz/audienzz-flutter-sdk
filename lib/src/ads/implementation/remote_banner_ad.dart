import 'dart:developer';

import 'package:audienzz_sdk_flutter/src/ads/implementation/banner_ad.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_error.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_configuration.dart';
import 'package:audienzz_sdk_flutter/src/entities/slot_targeting.dart';
import 'package:audienzz_sdk_flutter/src/remote_config/audienzz_remote_config.dart';
import 'package:audienzz_sdk_flutter/src/utils/ad_size_mapper.dart';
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
  }) : super(
          slotTargeting: SlotTargeting.merge(
            _getRemoteTargeting(configId),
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
  }) : super(
          slotTargeting:
              SlotTargeting.merge(_getRemoteTargeting(configId), null),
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

  static RemoteAdConfiguration? _getConfig(String configId) {
    return AudienzzRemoteConfig.instance.remoteConfigFor(configId);
  }

  /// `gamConfig.adSizes`, cut to the sizes that fit when the ad config's fit
  /// filter is on (see [SizeFitFilter]).
  static Set<AdSize> _getSizes(String configId) {
    final config = _getConfig(configId);
    final sizes = AdSizeMapper.map(config?.gamConfig.adSizes ?? []);
    return SizeFitFilter.filter(
            sizes, config?.config.fitFilter, FitSpace.current())
        .toSet();
  }

  /// The ad config's key-values, plus `au_bp` (the slot width, rounded down
  /// to 10) when the fit filter is on.
  static Map<String, List<String>>? _getRemoteTargeting(String configId) {
    final config = _getConfig(configId);
    final targeting = config?.targeting;
    final space = FitSpace.current();
    // No measurable window: no breakpoint (the filter leaves the sizes alone).
    if (config?.config.fitFilter == null || space.width <= 0) return targeting;
    return {
      ...?targeting,
      'au_bp': [SizeFitFilter.breakpointValue(space)],
    };
  }

  /// `prebidConfig.adSizes`, largest first — the order the native remote
  /// banners use, and the one that decides Prebid's primary size.
  ///
  /// `null` when the config lists none. The banner then serves GAM-only
  /// (`headerBidding: false`), as the native remote banners do; the plugins
  /// still build their Prebid ad unit from [sizes], which is never sent.
  static Set<AdSize>? _getPrebidSizes(String configId) {
    final config = _getConfig(configId);
    final adSizes = config?.prebidConfig.adSizes ?? [];
    final sizes = SizeFitFilter.filter(
      AdSizeMapper.map(adSizes),
      config?.config.fitFilter,
      FitSpace.current(),
    )..sort((a, b) => (b.width * b.height).compareTo(a.width * a.height));
    return sizes.isEmpty ? null : sizes.toSet();
  }

  static String _getAdUnitId(String configId) {
    return _getConfig(configId)?.gamConfig.adUnitPath ?? '';
  }

  static String _getAuConfigId(String configId) {
    return _getConfig(configId)?.prebidConfig.placementId ?? '';
  }

  static const _defaultPrefetchMargin = 200;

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

  static int _getPrefetchMargin(String configId) {
    // Fall back to 200 logical pixels when prefetchDistanceDp is absent or null.
    // Maps to prefetchMarginDp on Android and prefetchMarginPoints on iOS.
    return _getConfig(configId)?.config.prefetchDistanceDp ??
        _defaultPrefetchMargin;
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
        (sizes.isEmpty && _getConfig(configId)?.config.fitFilter == null)) {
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
    // With the fit filter on, no configured GAM size may fit the slot: nothing
    // is requested then (as the native SDKs skip the request).
    if (sizes.isEmpty) {
      log('RemoteBannerAd $configId: no configured size fits '
          '${FitSpace.current()} — not requesting');
      onAdFailedToLoad(
        this,
        const AdError(code: -1, message: 'No configured ad size fits the slot'),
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
