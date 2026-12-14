import 'dart:developer';

import 'package:audienzz_sdk_flutter/src/ad_instance_manager.dart';
import 'package:audienzz_sdk_flutter/src/ads/base/ad_with_view.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_error.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_format.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:audienzz_sdk_flutter/src/entities/api_parameter.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/adaptive_banner_config.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/placement.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/playback_method.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/protocol.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/video_bitrate.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/video_duration.dart';
import 'package:flutter/foundation.dart';

/// Class for work with banner ads
class BannerAd extends AdWithView {
  BannerAd({
    required this.sizes,
    required super.adUnitId,
    required super.auConfigId,
    required this.onAdLoaded,
    required this.onAdFailedToLoad,
    this.prebidSizes,
    this.headerBidding = true,
    this.adFormat = AdFormat.banner,
    this.apiParameters = const {
      ApiParameter.mraid1,
      ApiParameter.mraid2,
      ApiParameter.mraid3,
      ApiParameter.omid1,
    },
    this.protocols = const {},
    this.placement = Placement.inBanner,
    this.playbackMethods = const {PlaybackMethod.autoPlaySoundOff},
    this.videoBitrate = const VideoBitrate(min: 300, max: 1500),
    this.videoDuration = const VideoDuration(min: 1, max: 30),
    this.pbAdSlot,
    this.gpId,
    this.impOrtbConfig,
    this.onAdClicked,
    this.onAdClosed,
    this.onAdOpened,
    this.onAdImpression,
    this.onAdSizeChanged,
    this.onAdRendered,
    this.isAdaptiveSize = false,
    this.adaptiveBannerConfig,
    this.refreshTimeInterval,
    bool isLazyLoad = false,
    this.smartRefresh = false,
    this.prefetchMargin = 200,
    this.pageKey,
    this.startPublisherPaused = false,
    this.resizeToPrebidCreative = true,
    this.includeFluid = false,
    this.keepsAdAcrossPages = false,
    this.galleryMode = false,
    this.slotTargeting = const {},
    this.scrollAwareLoading = false,
    this.scrollMinDwellMs = 1000,
  }) : isLazyLoad = _resolveLazyLoad(isLazyLoad, smartRefresh);

  // On Flutter, lazy load relies on smartRefresh's Flutter-side visibility
  // detection to trigger the deferred fetch — the native visibility detector
  // has no scroll container to observe (ads are platform views). So
  // isLazyLoad: true without smartRefresh would leave off-screen ads never
  // loading. Coerce it off and tell the developer how to fix it.
  static bool _resolveLazyLoad(bool isLazyLoad, bool smartRefresh) {
    if (isLazyLoad && !smartRefresh) {
      log(
        'isLazyLoad: true is not supported without smartRefresh on Flutter — '
        'off-screen ads would never load. Disabling lazy load for this ad. '
        'To use lazy loading, also set smartRefresh: true.',
        name: 'AudienzzSdkFlutter',
      );
      return false;
    }
    return isLazyLoad;
  }

  /// Specify width and height of the ad unit, will be used in a bid request
  /// at minimum one size is required
  final Set<AdSize> sizes;

  /// The sizes to ask Prebid for, when they differ from [sizes].
  ///
  /// `null` (the default) means Prebid gets [sizes] too — what a banner built
  /// by hand wants, and what every banner got before this existed. A remote
  /// banner sets it from `prebidConfig.adSizes`: a publisher may allow a size
  /// in GAM (say, for direct-sold line items) that they deliberately keep out
  /// of header bidding, and Prebid must not be asked for it.
  final Set<AdSize>? prebidSizes;

  /// Whether each request asks Prebid for a bid before loading GAM.
  ///
  /// `false` serves GAM-only: no Prebid request is sent and no bid event is
  /// reported, while refresh, pages and targeting work as usual. A remote
  /// banner turns it off when its `prebidConfig` lists no sizes.
  final bool headerBidding;

  /// Scroll-aware loading (lazy banners only). While the reader scrolls past
  /// the slot too fast for it to become viewable, no request starts for it;
  /// a request whose slot left the prefetch zone before Prebid answered is
  /// dropped before GAM is asked. Off by default. A remote banner takes it
  /// from the ad config's `scrollAwareLoading`.
  final bool scrollAwareLoading;

  /// How long the slot must be able to stay on screen to be worth a request,
  /// in milliseconds, while [scrollAwareLoading] is on. Default 1000.
  final int scrollMinDwellMs;

  /// Specify if the ad size should be adaptive, by default - false
  final bool isAdaptiveSize;

  /// Backend adaptive width and maximum height; ignored for fixed-size banners.
  final AdaptiveBannerConfig? adaptiveBannerConfig;

  /// Specify refresh time in milliseconds for the ad
  final int? refreshTimeInterval;

  /// Whether to defer the ad request until the view scrolls into the viewport.
  /// Defaults to `false`. Set to `true` only when using [smartRefresh], as
  /// Flutter has no UIScrollView ancestor for the native visibility detector
  /// to fire on — lazy load without smart refresh will never trigger a request.
  final bool isLazyLoad;

  /// Whether to pause auto-refresh while the ad is off-screen and resume when
  /// it returns. Defaults to `false`.
  final bool smartRefresh;

  /// Distance in logical pixels before the view enters the viewport that
  /// starts the Prebid demand fetch. Maps to `prefetchMarginPoints` on iOS
  /// and `prefetchMarginDp` on Android. Defaults to `200`.
  ///
  /// Has no practical effect inside a `ListView` / `GridView` — those widgets
  /// create items just before they appear on screen. Use `isLazyLoad = false`
  /// there instead.
  final int prefetchMargin;

  /// Size the banner to the winning Prebid creative (`hb_size`) once that
  /// creative rendered, when GAM placed it in a creative of another size: a
  /// 300x250 bid in a 300x600 creative (left smaller and off-centre) or a
  /// 300x600 bid in a 300x250 one (cut off). A creative GAM served itself
  /// keeps GAM's size. On by default; a `RemoteBannerAd` turns it off only
  /// when the ad config sets `resizeToPrebidCreative: false`.
  final bool resizeToPrebidCreative;

  /// Also ask GAM for the fluid size, next to [sizes] (e.g. fluid GAM native
  /// styles); Prebid keeps [prebidSizes]. A fluid ad spans the slot's width
  /// and is as tall as its creative, reported through [onAdSizeChanged] like
  /// any delivered size, so give the slot a width and let its height follow.
  /// A `RemoteBannerAd` takes it from the ad config's `gamConfig.includeFluid`.
  final bool includeFluid;

  /// Keep the delivered ad when its page is left and returned to, instead of
  /// releasing it and loading a new one. While the page is away the ad is
  /// paused (no auction, nothing counted); on return its refresh resumes with
  /// the remaining interval. Defaults to `false`: a page return reloads. An
  /// `AudienzzGalleryAds` slot turns it on unless its ad config sets
  /// `config.refreshOnBack`.
  final bool keepsAdAcrossPages;

  /// A gallery slot (`AudienzzGalleryAds`): the native ad outlives its
  /// `AdWidget`, which a pager builds and disposes as the reader swipes, until
  /// the ad itself is disposed.
  final bool galleryMode;

  /// The page this banner belongs to, when the caller knows it better than the
  /// SDK does.
  ///
  /// `null` captures whichever page was current when [load] ran. That is wrong
  /// for a banner created on a retained-but-unfocused screen: the current page
  /// is the foreground one, so the banner would be created as if it lived
  /// there. `AudienzzBanner` always supplies this from its own `AudienzzPage`.
  final String? pageKey;

  /// Key-values for this ad only, e.g. `{'position': ['wideboard_3']}`. See
  /// [SlotTargeting]. Read when the ad is loaded.
  final Map<String, List<String>> slotTargeting;

  /// Key-values the SDK works out for this slot (`au_bp`, `au_sm`; see
  /// [SlotTargeting.sdkOwnedKeys]). Empty except for remote banners with a
  /// size mapping or fit filter. Not for apps.
  Map<String, List<String>> get sdkSlotTargeting => const {};

  /// Install the durable publisher pause BEFORE the first request.
  ///
  /// `pauseAutoRefresh()` after `load()` is too late for an eager banner: the
  /// native side starts the request while still handling the load call, so a
  /// slot the publisher had already stopped issued one request anyway.
  final bool startPublisherPaused;

  /// Ad desired format, [AdFormat.banner], [AdFormat.video]
  /// or [AdFormat.bannerAndVideo] (used by multiformat banner ads)
  final AdFormat adFormat;

  /// The property is dedicated to adding values for API Frameworks to a bid
  /// response according to the OpenRTB 2.5 spec.
  final Set<ApiParameter> apiParameters;

  /// Array or enum of OpenRTB 2.5 supported Protocols.
  final Set<Protocol> protocols;

  /// Placement type for the ad
  final Placement placement;

  ///Array of OpenRTB 2.5 playback methods. Only one method is typically used
  ///in practice. Defaults to [PlaybackMethod.autoPlaySoundOff] to ensure
  ///video ads play muted.
  final Set<PlaybackMethod> playbackMethods;

  /// The property representing the OpenRTB 2.5 bit rate in Kbps.
  final VideoBitrate videoBitrate;

  /// A property representing the OpenRTB 2.5 video ad duration in seconds.
  final VideoDuration videoDuration;

  /// PB Ad Slot is an identifier tied to the placement
  /// the ad will be delivered in.
  /// The use case for PB Ad Slot is to pass to exchange an ID they can use to
  /// tie to reporting systems or use for data science driven model building
  /// to match with impressions sourced from alternate integrations.
  /// A common ID to pass is the ad server slot name.
  final String? pbAdSlot;

  /// The Global Placement ID (GPID) is a key that uniquely identifies
  /// a specific instance of an adUnit.
  final String? gpId;

  /// Custom ortb object to be added on impression level
  final String? impOrtbConfig;

  /// A callback triggered when an ad is received.
  final void Function(BannerAd ad) onAdLoaded;

  /// The delivered creative's size changed, in logical pixels.
  ///
  /// Emitted on Android and iOS before [onAdLoaded] whenever a delivery
  /// (refreshes included) has a different size than the previous one, and on
  /// iOS also for a later size update. Resize your container without loading
  /// another ad, or read [adSize] / [adSizeListenable]. An `AdWidget` without
  /// a fixed-height parent resizes itself.
  final void Function(BannerAd ad, AdSize size)? onAdSizeChanged;

  /// The delivered creative is shown, with the size it shows at, in logical
  /// pixels.
  ///
  /// Once per delivery (refreshes included, even at an unchanged size), always
  /// after [onAdLoaded]: right after it when the size is already known, or once
  /// it is — after the Prebid creative check of `resizeToPrebidCreative` (up to
  /// about 1 s) or the height of a fluid creative. Use it where the size has to
  /// come with the delivery, such as logging. A rare later correction (a
  /// resizing creative) arrives through [onAdSizeChanged] only.
  final void Function(BannerAd ad, AdSize size)? onAdRendered;

  /// A callback triggered when an ad request failed.
  final void Function(BannerAd ad, AdError? error) onAdFailedToLoad;

  /// A callback triggered when an ad opens an overlay that covers the screen.
  final void Function(BannerAd ad)? onAdOpened;

  /// A callback triggered when the user is about to return to the app.
  final void Function(BannerAd ad)? onAdClosed;

  /// A callback triggered when a click is recorded for an ad.
  final void Function(BannerAd ad)? onAdClicked;

  /// A callback triggered when the ad has been on
  /// the screen for a minimum of 1 sec duration
  final void Function(BannerAd ad)? onAdImpression;

  /// Get ad size that was assigned on platform (ios/android)
  Future<AdSize?> getPlatformAdSize() =>
      adInstanceManager.getPlatformAdSize(this);

  /// Size of the creative currently delivered to this banner, in logical
  /// pixels, or `null` before the first delivery and after [dispose]. Same
  /// value on Android and iOS; updated on every delivery that changes it.
  AdSize? get adSize => adSizeListenable.value;

  /// Listen to [adSize] — e.g. to size your own wrapper around `AdWidget`.
  ValueListenable<AdSize?> get adSizeListenable =>
      adInstanceManager.deliveredSizeListenable(this);

  /// Function to load this ad object
  @override
  Future<void> load() => adInstanceManager.loadBannerAd(this);

  /// Publisher pause. Scrolling, foregrounding and page impressions do not undo it.
  Future<void> pauseAutoRefresh() =>
      adInstanceManager.pauseBannerAutoRefresh(this);

  /// Clear the publisher pause. Visibility, page and foreground gates still apply.
  Future<void> resumeAutoRefresh() =>
      adInstanceManager.resumeBannerAutoRefresh(this);

  /// Force a fresh auction now, regardless of the refresh timer. Triggered by
  /// the SDK when this banner's screen becomes active again (see
  /// `AudienzzSdkFlutter.pageImpression`); also usable for a manual reload.
  Future<void> reload() => adInstanceManager.reloadBanner(this);

  /// Declare that something is painted over this banner that the SDK cannot detect.
  ///
  /// The widget already pauses refresh for covers that take pointers — dialogs, modal barriers,
  /// any overlay with a gesture handler, and opaque boxes such as `ColoredBox`. It cannot see a
  /// cover that deliberately passes pointers through: an `IgnorePointer` veil, a `CustomPaint`
  /// overlay or a plain decoration paints over the ad and never enters the hit path, so the ad
  /// underneath still reads as visible. Nor can it see past an `AbsorbPointer` that wraps both the
  /// ad and the cover — the absorber takes the hit at its own level and never descends, so nothing
  /// below it can be distinguished. No hit-test-based check can resolve either case, so this is
  /// the signal for them.
  ///
  /// Call with `true` when such a cover appears and `false` when it goes away. It is one input
  /// among several: the ad still has to be on screen, on the current route and in the foreground,
  /// and clearing this does not by itself resume refresh.
  void reportObscured(bool obscured) =>
      adInstanceManager.setBannerObscured(this, obscured);

  @override
  List<Object?> get props => [
        adUnitId,
        auConfigId,
        sizes,
        prebidSizes,
        headerBidding,
        onAdLoaded,
        onAdSizeChanged,
        onAdRendered,
        onAdFailedToLoad,
        onAdImpression,
        onAdOpened,
        onAdClosed,
        onAdClicked,
        isAdaptiveSize,
        refreshTimeInterval,
        isLazyLoad,
        smartRefresh,
        prefetchMargin,
        resizeToPrebidCreative,
        includeFluid,
        keepsAdAcrossPages,
        galleryMode,
        scrollAwareLoading,
        scrollMinDwellMs,
        adFormat,
        apiParameters,
        protocols,
        placement,
        playbackMethods,
        videoBitrate,
        videoDuration,
        pbAdSlot,
        gpId,
        impOrtbConfig,
      ];
}
