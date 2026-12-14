import 'dart:async';
import 'dart:developer';

import 'package:audienzz_sdk_flutter/src/ads/base/ad.dart';
import 'package:audienzz_sdk_flutter/src/ads/base/ad_without_view.dart';
import 'package:audienzz_sdk_flutter/src/ads/implementation/banner_ad.dart';
import 'package:audienzz_sdk_flutter/src/ads/implementation/interstitial_ad.dart';
import 'package:audienzz_sdk_flutter/src/ads/implementation/remote_interstitial_ad.dart';
import 'package:audienzz_sdk_flutter/src/ads/implementation/rewarded_ad.dart';
import 'package:audienzz_sdk_flutter/src/audienzz_diagnostics.dart';
import 'package:audienzz_sdk_flutter/src/constants/constants.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_error.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:audienzz_sdk_flutter/src/entities/exceptions/ad_size_required_exception.dart';
import 'package:audienzz_sdk_flutter/src/entities/exceptions/sdk_initialization_failed_exception.dart';
import 'package:audienzz_sdk_flutter/src/entities/initialization_status.dart';
import 'package:audienzz_sdk_flutter/src/entities/interstitial_ad_event.dart';
import 'package:audienzz_sdk_flutter/src/entities/reward_item.dart';
import 'package:audienzz_sdk_flutter/src/entities/slot_targeting.dart';
import 'package:audienzz_sdk_flutter/src/message_codec/ad_message_codec.dart';
import 'package:audienzz_sdk_flutter/src/refresh/smart_refresh_policy.dart';
import 'package:audienzz_sdk_flutter/src/remote_config/audienzz_remote_config.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// A slot's distance to the visible area in logical pixels (negative while it
/// overlaps it; `null` when it cannot be measured: not laid out, not painted),
/// and whether it is refresh-eligible right now (the same verdict the viewport
/// gate sends to native).
typedef SlotDistanceListener = void Function(
  double? distance, {
  required bool eligible,
});

final adInstanceManager = AdInstanceManager();

final class AdInstanceManager {
  AdInstanceManager() {
    methodChannel.setMethodCallHandler(
      (call) async {
        // iOS forwards native diagnostics through Dart so flutter run / IDE logs
        // include the same slot decisions as Android logcat. Keep the formatted
        // line intact; it must not become another page/ad event.
        if (call.method == 'onDiagnosticLog') {
          final line = call.arguments;
          if (AudienzzDiagnostics.isEnabled && line is String) {
            AudienzzDiagnostics.sink(line);
          }
          return;
        }
        // Native owns navigation and foreground/interstitial ad recovery. This legacy
        // channel method is a view-refresh signal, not an analytics event.
        // Recovery keeps native page identity but still remounts AdWidgets.
        if (call.method == 'onPageImpression') {
          final args = call.arguments as Map<dynamic, dynamic>?;
          final name = args?['name'] as String?;
          // Drop a stale echo. Reporting B then C before either echo lands
          // would otherwise let B's confirmation arrive last and reset the
          // page, handing ads created in that window permanent ownership of
          // the wrong screen. `currentPage` is set synchronously by
          // pageImpression, so it is always the authoritative latest; an echo
          // that disagrees is out of date.
          //
          // A null currentPage means the impression originated natively (the
          // foreground recovery), which is always current.
          if (name != null && (currentPage == null || currentPage == name)) {
            lastReportedPage = name;
            lastPageImpressionAt = DateTime.now();
            pageEpoch.value++;
            // Native also reports interstitial returns and foreground recovery,
            // bypassing Dart's page-activation log. This confirms the native
            // report, not analytics delivery; `route` is not the
            // analytics page_impression_id.
            AudienzzDiagnostics.log('page', 'adsUpdated', {
              'route': name,
              'epoch': pageEpoch.value,
              'source': 'native',
            });
          }
          return;
        }
        if (call.method == 'onAnchorEvent') {
          final args = call.arguments as Map<dynamic, dynamic>?;
          final anchorId = args?['anchorId'] as int?;
          final eventName = args?['eventName'] as String?;
          if (anchorId != null && eventName != null) {
            _anchorEventHandlers[anchorId]?.call(eventName, args!);
          }
          return;
        }
        if (call.method != 'onAdEvent') {
          log('Unsupported ad event method: ${call.method}');
          return;
        }

        final args = call.arguments as Map<dynamic, dynamic>?;

        final adId = args?['adId'] as int?;
        final eventName = args?['eventName'] as String?;

        final ad = adFor(adId);

        if (ad != null && eventName != null) {
          _onAdEvent(ad, eventName, args);
        } else {
          log('$Ad with id $adId is not available for $eventName');
        }
      },
    );
  }

  int _nextAdId = 0;

  int _nextAnchorId = 0;
  final _anchorEventHandlers =
      <int, void Function(String eventName, Map<dynamic, dynamic> args)>{};

  /// A new id for a native anchor, whose `onAnchorEvent`s go to [onEvent]
  /// until [unregisterAnchor].
  int registerAnchor(
    void Function(String eventName, Map<dynamic, dynamic> args) onEvent,
  ) {
    final id = _nextAnchorId++;
    _anchorEventHandlers[id] = onEvent;
    return id;
  }

  void unregisterAnchor(int anchorId) => _anchorEventHandlers.remove(anchorId);
  final _loadedAds = <int, Ad>{};
  final _bannerSizes = <int, AdSize>{};

  /// Banners whose native SDK confirmed it keeps their ad across page returns
  /// (`keepsAdAcrossPages`). Asking is not enough: with an Android SDK that
  /// lacks it, native still reloads on return, and the view has to be rebuilt
  /// to show the new creative.
  final _keptNatively = <int>{};

  /// Banners that have delivered a creative. Native keeps only a delivered
  /// creative across pages: a slot whose requests only failed is released and
  /// requests again on return like any other banner.
  final _deliveredCreative = <int>{};

  /// Whether native keeps [ad]'s creative when its page is left and returned
  /// to, so there is no re-auction to repaint (see `AdWidget`): native
  /// confirmed it keeps ads, and this one has a creative to keep.
  bool isKeptNatively(Ad ad) {
    final adId = adIdFor(ad);
    return adId != null &&
        _keptNatively.contains(adId) &&
        _deliveredCreative.contains(adId);
  }

  /// The creative size currently delivered to each banner, as a listenable so
  /// `AdWidget` and publishers can follow it. Keyed by the ad object, not its
  /// id, so it is released with the ad.
  final _deliveredSizes = Expando<_DeliveredSize>();

  _DeliveredSize _deliveredSizeOf(BannerAd ad) =>
      _deliveredSizes[ad] ??= _DeliveredSize();

  /// Forgets [ad]'s delivered size on dispose, so a disposed ad — and the same
  /// object loaded again — never reports or reserves the previous creative's
  /// size before its own first delivery.
  void _resetDeliveredSize(BannerAd ad) => _deliveredSizes[ad]?.update(null);

  /// The size of the creative currently delivered to [ad]; see
  /// [BannerAd.adSizeListenable].
  ValueListenable<AdSize?> deliveredSizeListenable(BannerAd ad) =>
      _deliveredSizeOf(ad);

  /// Records a platform-reported size. Both plugins push the delivered size
  /// before `onAdLoaded` on every delivery that changes it; a lookup reply is
  /// recorded too. A zero size is not a creative size.
  void _recordDeliveredSize(BannerAd ad, AdSize size, String source) {
    if (size.width <= 0 || size.height <= 0) {
      return;
    }
    final notifier = _deliveredSizeOf(ad);
    final current = notifier.value;
    if (current != null &&
        current.width == size.width &&
        current.height == size.height) {
      return;
    }
    AudienzzDiagnostics.log('banner', 'size', {
      'adId': adIdFor(ad),
      'unit': ad.adUnitId,
      'size': '${size.width}x${size.height}',
      'source': source,
    });
    notifier.update(size);
  }

  final _interstitialLoads = <int, _InterstitialLoad>{};

  /// Banners the publisher has declared covered by something the framework cannot see.
  ///
  /// Hit testing only finds covers that take pointers. An opaque `ColoredBox`, image or decoration
  /// paints over the ad and never enters the hit path, so the ad reads as visible underneath it.
  final _obscuredAdIds = <int>{};

  /// The raw set, so a disposal test can assert the entry is gone rather than asking a lookup
  /// that returns false for an unknown ad either way.
  @visibleForTesting
  Set<int> get obscuredAdIds => Set.unmodifiable(_obscuredAdIds);

  bool isBannerObscured(BannerAd ad) {
    final adId = adIdFor(ad);
    return adId != null && _obscuredAdIds.contains(adId);
  }

  /// See [BannerAd.reportObscured]. Takes effect on the widget's next visibility evaluation.
  void setBannerObscured(BannerAd ad, bool obscured) {
    final adId = adIdFor(ad);
    if (adId == null) return;
    if (obscured) {
      _obscuredAdIds.add(adId);
    } else {
      _obscuredAdIds.remove(adId);
    }
  }

  @visibleForTesting
  DateTime Function() interstitialClock = DateTime.now;

  bool get hasPresentingInterstitial => _interstitialLoads.values
      .any((state) => state.phase == _InterstitialPhase.presenting);

  void recordInterstitialOpportunitySkipped(InterstitialAd ad, String reason) {
    final state = _interstitialLoads[adIdFor(ad)];
    if (state != null) {
      _interstitialEvent(ad, state, 'opportunitySkipped', reason: reason);
    }
  }

  bool isInterstitialReady(InterstitialAd ad) {
    final state = _interstitialLoads[adIdFor(ad)];
    return state?.phase == _InterstitialPhase.ready &&
        state!.loadedAt != null &&
        interstitialClock().difference(state.loadedAt!) <
            const Duration(hours: 1);
  }

  Ad? adFor(int? adId) => _loadedAds[adId];

  // Look ads up by object identity, not by `==`. `Ad extends Equatable`, so two
  // distinct instances with identical configuration compare equal — an
  // equality-based lookup would collide them (a second load() would no-op, and
  // dispose() could remove the wrong ad's native view).
  int? adIdFor(Ad ad) => _loadedAds.keys.firstWhereOrNull(
        (key) => identical(_loadedAds[key], ad),
      );

  final Set<int> _mountedWidgetAdIds = <int>{};

  bool isWidgetAdIdMounted(int adId) => _mountedWidgetAdIds.contains(adId);

  void mountWidgetAdId(int adId) => _mountedWidgetAdIds.add(adId);

  void unmountWidgetAdId(int adId) => _mountedWidgetAdIds.remove(adId);

  // No Dart-side reload fan-out. A page impression's fresh auction is issued by
  // the native page coordinator, which recreates every banner on the incoming
  // page; Dart's only job on that signal is to remount the platform view so the
  // new creative is actually painted (see [pageEpoch]). A registry that also
  // called reload() lived here and was never invoked — leaving it in place was
  // an invitation to re-wire a second auction owner for the same transition.

  final methodChannel = MethodChannel(
    Constants.methodChannelName,
    StandardMethodCodec(AdMessageCodec()),
  );

  Future<InitializationStatus> initialize({
    required String companyId,
    String? publisherId,
    String environment = 'production',
    String? prebidServerUrl,
    bool? ppidEnabled,
    int? analyticsBatchSize,
  }) async {
    try {
      final initializationStatus =
          await methodChannel.invokeMethod<InitializationStatus>(
        'initialize',
        {
          'companyId': companyId,
          'publisherId': publisherId,
          'environment': environment,
          if (prebidServerUrl != null) 'prebidServerUrl': prebidServerUrl,
          if (ppidEnabled != null) 'ppidEnabled': ppidEnabled,
          if (analyticsBatchSize != null)
            'analyticsBatchSize': analyticsBatchSize,
        },
      );

      if (initializationStatus != null) {
        return initializationStatus;
      } else {
        throw const SdkInitializationFailedException();
      }
    } on PlatformException {
      throw const SdkInitializationFailedException();
    }
  }

  void _onAdEvent(Ad ad, String eventName, Map<dynamic, dynamic>? arguments) {
    if (ad is InterstitialAd) {
      _onInterstitialEvent(ad, eventName, arguments);
      return;
    }
    return switch (eventName) {
      'onAdLoaded' => _invokeOnAdLoaded(ad, eventName),
      'onAdSizeChanged' => _invokeOnAdSizeChanged(ad, arguments),
      'onAdRendered' => _invokeOnAdRendered(ad, arguments),
      'onAdFailedToLoad' => _invokeOnAdFailedToLoad(ad, eventName, arguments),
      'onAdClicked' => _invokeOnAdClicked(ad, eventName),
      'onAdOpened' => _invokeOnAdOpened(ad, eventName),
      'onAdClosed' => _invokeOnAdClosed(ad, eventName),
      'onAdImpression' => _invokeOnAdImpression(ad, eventName),
      'onUserEarnedReward' =>
        _invokeOnUserEarnedReward(ad, eventName, arguments),
      _ => log('Invalid ad event name: $eventName'),
    };
  }

  void _invokeOnAdLoaded(Ad ad, String eventName) {
    if (ad is BannerAd) {
      // One line per delivery, refreshes included. The size is already known:
      // both plugins push it before this event.
      final size = _deliveredSizes[ad]?.value;
      AudienzzDiagnostics.log('banner', 'loaded', {
        'adId': adIdFor(ad),
        'unit': ad.adUnitId,
        'size': size == null ? 'unknown' : '${size.width}x${size.height}',
      });
      final adId = adIdFor(ad);
      if (adId != null) {
        _deliveredCreative.add(adId);
      }
      ad.onAdLoaded.call(ad);
    } else if (ad is RewardedAd) {
      ad.onAdLoaded.call(ad);
    } else if (ad is InterstitialAd) {
      ad.onAdLoaded.call(ad);
    } else {
      log('Invalid ad: $ad, for event name: $eventName');
    }
  }

  void _invokeOnAdSizeChanged(Ad ad, Map<dynamic, dynamic>? arguments) {
    if (ad is! BannerAd) {
      return;
    }
    final id = adIdFor(ad);
    final width = arguments?['width'] as num?;
    final height = arguments?['height'] as num?;
    if (id == null ||
        width == null ||
        height == null ||
        width <= 0 ||
        height <= 0) {
      return;
    }
    final size = AdSize(width: width.toInt(), height: height.toInt());
    _bannerSizes[id] = size;
    _recordDeliveredSize(ad, size, 'push');
    ad.onAdSizeChanged?.call(ad, size);
  }

  /// Once per delivery, after `onAdLoaded`: the size the creative shows once
  /// both plugins know it (after the Prebid markup check or a fluid creative's
  /// measurement). Sent by the plugin after any `onAdSizeChanged` for it.
  void _invokeOnAdRendered(Ad ad, Map<dynamic, dynamic>? arguments) {
    if (ad is! BannerAd) {
      return;
    }
    final width = arguments?['width'] as num?;
    final height = arguments?['height'] as num?;
    if (width == null || height == null || width <= 0 || height <= 0) {
      return;
    }
    final size = AdSize(width: width.toInt(), height: height.toInt());
    _recordDeliveredSize(ad, size, 'rendered');
    AudienzzDiagnostics.log('banner', 'rendered', {
      'adId': adIdFor(ad),
      'unit': ad.adUnitId,
      'size': '${size.width}x${size.height}',
    });
    ad.onAdRendered?.call(ad, size);
  }

  void _invokeOnAdClicked(Ad ad, String eventName) {
    if (ad is BannerAd) {
      ad.onAdClicked?.call(ad);
    } else if (ad is RewardedAd) {
      ad.onAdClicked?.call(ad);
    } else if (ad is InterstitialAd) {
      ad.onAdClicked?.call(ad);
    } else {
      log('Invalid ad: $ad, for event name: $eventName');
    }
  }

  void _invokeOnAdOpened(Ad ad, String eventName) {
    if (ad is BannerAd) {
      ad.onAdOpened?.call(ad);
    } else if (ad is RewardedAd) {
      ad.onAdOpened?.call(ad);
    } else if (ad is InterstitialAd) {
      ad.onAdOpened?.call(ad);
    } else {
      log('Invalid ad: $ad, for event name: $eventName');
    }
  }

  void _invokeOnAdClosed(Ad ad, String eventName) {
    if (ad is BannerAd) {
      ad.onAdClosed?.call(ad);
    } else if (ad is RewardedAd) {
      ad.onAdClosed?.call(ad);
    } else if (ad is InterstitialAd) {
      ad.onAdClosed?.call(ad);
    } else {
      log('Invalid ad: $ad, for event name: $eventName');
    }
  }

  void _invokeOnAdImpression(Ad ad, String eventName) {
    if (ad is BannerAd) {
      ad.onAdImpression?.call(ad);
    } else if (ad is RewardedAd) {
      ad.onAdImpression?.call(ad);
    } else if (ad is InterstitialAd) {
      ad.onAdImpression?.call(ad);
    } else {
      log('Invalid ad: $ad, for event name: $eventName');
    }
  }

  void _invokeOnAdFailedToLoad(
    Ad ad,
    String eventName,
    Map<dynamic, dynamic>? arguments,
  ) {
    if (ad is BannerAd) {
      ad.onAdFailedToLoad.call(ad, arguments?['adError'] as AdError?);
    } else if (ad is RewardedAd) {
      ad.onAdFailedToLoad.call(ad, arguments?['adError'] as AdError?);
    } else if (ad is InterstitialAd) {
      ad.onAdFailedToLoad.call(ad, arguments?['adError'] as AdError?);
    } else {
      log('Invalid ad: $ad, for event name: $eventName');
    }
  }

  void _invokeOnUserEarnedReward(
    Ad ad,
    String eventName,
    Map<dynamic, dynamic>? arguments,
  ) {
    final rewardItem = arguments?['rewardItem'] as RewardItem?;

    if (rewardItem == null) {
      // Throwing here would surface as an unhandled async error inside the
      // method-channel handler — the app gets neither the reward nor a
      // catchable error. Log and drop instead.
      log('$eventName received without a reward item; ignoring');
      return;
    }

    if (ad is RewardedAd) {
      ad.onUserEarnedRewardCallback.call(ad, rewardItem);
    } else {
      log('Invalid ad: $ad, for event name: $eventName');
    }
  }

  /// The route key from the most recent page lifecycle notification, stamped
  /// onto every banner so the native page coordinator can tell
  /// this screen's ads from the previous screen's.
  ///
  /// A Flutter banner lives in the single FlutterActivity /
  /// FlutterViewController, so native host-screen resolution (Fragment /
  /// Activity / UIViewController identity) can never match a route key on its
  /// own — the key has to travel with the ad. `null` means the app created an
  /// ad before ever calling `pageImpression`, which the native side reports.
  String? currentPage;

  /// The route key from the most recent native page lifecycle notification.
  /// [AdWidget] listens and remounts only when the reported page is its own.
  String? lastReportedPage;

  /// Time of the last native lifecycle notification (navigation or recovery).
  /// Legacy field name; this is not an analytics page timestamp.
  DateTime? lastPageImpressionAt;

  /// View revision for navigation and recovery, not `au_page_seq`.
  /// [AdWidget] rebuilds its platform view
  /// when this changes, so a recreated ad gets a fresh texture — an in-place
  /// re-auction does not repaint an AndroidViewSurface / UiKitView on its own.
  final ValueNotifier<int> pageEpoch = ValueNotifier<int>(0);

  // Weak identity keys keep identical configurations as separate slots.
  // Load ids change on prefetch; this id follows the logical Dart ad.
  final Expando<String> _requestSlots = Expando<String>();
  final String _requestSession =
      DateTime.now().microsecondsSinceEpoch.toString();
  int _nextRequestSlot = 0;

  String _requestSlotFor(Object owner) =>
      _requestSlots[owner] ??= 'flutter-$_requestSession-${_nextRequestSlot++}';

  /// Managed widgets retain the slot across internal Ad replacements.
  void bindRequestSlot(Ad ad, Object owner) {
    _requestSlots[ad] = _requestSlotFor(owner);
  }

  final Expando<bool> _continuesSlot = Expando<bool>();

  /// [ad] replaces one its slot cleared (`clearDistanceDp`): its first auction
  /// is reported as a reload of the slot (`is_refresh`, `slot_reload=1`). Bind
  /// it to the same request slot as well. Before [loadBannerAd].
  void markContinuesSlot(Ad ad) => _continuesSlot[ad] = true;

  final Expando<SlotDistanceListener> _distanceListeners =
      Expando<SlotDistanceListener>();

  /// Asks the [AdWidget] showing [ad] to report its distance to the visible
  /// area on every visibility poll (`null` removes it). Off by default: only a
  /// slot with distance-driven settings pays for the measurement.
  void setSlotDistanceListener(Ad ad, SlotDistanceListener? listener) =>
      _distanceListeners[ad] = listener;

  SlotDistanceListener? slotDistanceListenerFor(Ad ad) =>
      _distanceListeners[ad];

  /// The slot came back (refresh on return): native refreshes it now if it
  /// shows a creative at least [minSeconds] old and nothing else owns it (a
  /// request in flight, a hold, an inactive page). The caller decides when the
  /// slot is back; native does not wait for the screen.
  Future<void> refreshBannerOnReturn(BannerAd ad, {required int minSeconds}) {
    final adId = adIdFor(ad);
    if (adId == null) {
      return Future<void>.value();
    }
    return methodChannel.invokeMethod<void>(
      'refreshBannerOnReturn',
      {'adId': adId, 'minSeconds': minSeconds},
    );
  }

  /// The page each ad was created under, so an [AdWidget] can tell whether a
  /// page impression is for ITS page. Matching on `ModalRoute.isCurrent`
  /// instead would remount whichever route happens to be on top when the
  /// notification arrives, which is not necessarily the page being reported.
  final Map<int, String?> _adPages = <int, String?>{};

  String? pageFor(Ad ad) {
    final adId = adIdFor(ad);
    return adId == null ? null : _adPages[adId];
  }

  Future<void> loadBannerAd(BannerAd ad) async {
    if (adIdFor(ad) != null) {
      return;
    }

    if (ad.sizes.isEmpty) {
      throw const AdSizeRequiredException();
    }

    final adId = _nextAdId++;

    // An explicitly supplied page wins over the global. A banner created on a
    // retained-but-unfocused screen must belong to that screen, not to whichever
    // page happens to be in the foreground.
    final owningPage = ad.pageKey ?? currentPage;
    _loadedAds[adId] = ad;
    _adPages[adId] = owningPage;
    if (owningPage == null) {
      log(
        'Ad created before any pageImpression() call. Page-scoped release and '
        'reload cannot work for it: call AudienzzSdkFlutter.instance'
        '.pageImpression() for this screen BEFORE creating its ads.',
        name: 'AudienzzSdkFlutter',
      );
    }

    try {
      final reply = await methodChannel.invokeMethod<Object?>(
        'loadBannerAd',
        {
          'adId': adId,
          'requestSlot': _requestSlotFor(ad),
          'adUnitId': ad.adUnitId,
          'auConfigId': ad.auConfigId,
          if (owningPage != null) 'pageKey': owningPage,
          'adSizes': ad.sizes.toList(),
          // Absent unless it differs by construction; both plugins fall back
          // to adSizes, so an older plugin or a hand-built banner is unchanged.
          if (ad.prebidSizes != null) 'prebidAdSizes': ad.prebidSizes!.toList(),
          // Absent unless off, for the same reason.
          if (!ad.headerBidding) 'headerBidding': false,
          // Always explicit, so neither plugin falls back to a default of its
          // own.
          'resizeToPrebidCreative': ad.resizeToPrebidCreative,
          // Absent unless on, so an older plugin is unchanged.
          if (ad.includeFluid) 'includeFluid': true,
          // Absent unless on, so an older plugin is unchanged.
          if (ad.keepsAdAcrossPages) 'keepsAdAcrossPages': true,
          if (ad.galleryMode) 'galleryMode': true,
          'isAdaptiveSize': ad.isAdaptiveSize,
          if (ad.adaptiveBannerConfig != null)
            'adaptiveBannerConfig': ad.adaptiveBannerConfig!.toJson(),
          'isLazyLoad': ad.isLazyLoad,
          'smartRefresh': ad.smartRefresh,
          // Absent unless on, so an older plugin and every banner that does
          // not use it are unchanged.
          if (ad.scrollAwareLoading) 'scrollAwareLoading': true,
          if (ad.scrollAwareLoading) 'scrollMinDwellMs': ad.scrollMinDwellMs,
          // Applied by the plugin BEFORE it starts the request, so an already
          // stopped slot does not issue one on the way in.
          if (ad.startPublisherPaused) 'publisherPaused': true,
          // The gate resolved in Dart, so the iOS bridge's own poll judges this
          // banner by the same rule. Without it the poll kept its v1 threshold
          // and could resume a banner Dart's stricter v2 rule had rejected.
          'smartRefreshV2': SmartRefreshPolicy.instance.isV2Enabled,
          'prefetchMargin': ad.prefetchMargin,
          if (ad.refreshTimeInterval != null)
            'refreshTimeInterval': ad.refreshTimeInterval,
          'adFormat': ad.adFormat,
          'apiParameters': ad.apiParameters.toList(),
          'protocols': ad.protocols.toList(),
          'placement': ad.placement,
          'playbackMethods': ad.playbackMethods.toList(),
          'videoBitrate': ad.videoBitrate,
          'videoDuration': ad.videoDuration,
          if (ad.pbAdSlot != null) 'pbAdSlot': ad.pbAdSlot,
          if (ad.gpId != null) 'gpId': ad.gpId,
          if (ad.impOrtbConfig != null) 'impOrtbConfig': ad.impOrtbConfig,
          // Absent unless set, so an older plugin is unchanged.
          if (ad.slotTargeting.isNotEmpty)
            'slotTargeting': SlotTargeting.normalize(ad.slotTargeting),
          // au_bp / au_sm, for the native SDK's own layer. Absent unless set.
          if (ad.sdkSlotTargeting.isNotEmpty)
            'sdkSlotTargeting': ad.sdkSlotTargeting,
          // Absent unless set, so an older plugin is unchanged.
          if (_continuesSlot[ad] ?? false) 'continuesSlot': true,
        },
      );
      // Plugins that predate the reply answer null: not kept.
      if (reply is Map &&
          reply['keepsAdAcrossPages'] == true &&
          adIdFor(ad) == adId) {
        _keptNatively.add(adId);
      }
    } on PlatformException catch (e) {
      _handleLoadChannelFailure(adId, ad, e);
    }
  }

  Future<void> loadRewardedAd(RewardedAd ad) async {
    if (adIdFor(ad) != null) {
      return;
    }

    final adId = _nextAdId++;

    _loadedAds[adId] = ad;

    try {
      await methodChannel.invokeMethod<void>(
        'loadRewardedAd',
        {
          'adId': adId,
          'adUnitId': ad.adUnitId,
          'auConfigId': ad.auConfigId,
          'apiParameters': ad.apiParameters.toList(),
          'protocols': ad.protocols.toList(),
          'placement': ad.placement,
          'playbackMethods': ad.playbackMethods.toList(),
          'videoBitrate': ad.videoBitrate,
          'videoDuration': ad.videoDuration,
          if (ad.pbAdSlot != null) 'pbAdSlot': ad.pbAdSlot,
          if (ad.gpId != null) 'gpId': ad.gpId,
          if (ad.impOrtbConfig != null) 'impOrtbConfig': ad.impOrtbConfig,
          // Absent unless set, so an older plugin is unchanged.
          if (ad.slotTargeting.isNotEmpty)
            'slotTargeting': SlotTargeting.normalize(ad.slotTargeting),
        },
      );
    } on PlatformException catch (e) {
      _handleLoadChannelFailure(adId, ad, e);
    }
  }

  /// The formats the native ad unit accepts in `prebidConfig.format`.
  static const _interstitialFormats = {'banner', 'video', 'bannerAndVideo'};

  /// The interstitial's format and API frameworks: the ad config's
  /// `prebidConfig.format` / `prebidConfig.apis` for a remote interstitial
  /// (a hand-built one has no ad config). There is no public hook for this,
  /// and [RemoteInterstitialAd] cannot be subclassed, so an app cannot put
  /// its own values here.
  ///
  /// A missing or unknown format is sent as `banner`. Native versions up to
  /// iOS 0.4.8 / Android 0.3.7 made it banner + video, and that video
  /// impression (no player size, VAST 2.0 only) took bids away from
  /// banner-only interstitials that requested no video before 0.3.0; newer
  /// natives default to banner as well. Video is opt-in per placement
  /// through the ad config.
  Map<String, Object> _backendCapabilities(InterstitialAd ad) {
    final prebid = ad is RemoteInterstitialAd
        ? AudienzzRemoteConfig.instance
            .remoteConfigFor(ad.configId)
            ?.prebidConfig
        : null;
    final format = prebid?.format;
    return {
      'backendFormat':
          _interstitialFormats.contains(format) ? format! : 'banner',
      if (prebid?.apis != null) 'backendApis': prebid!.apis!,
    };
  }

  Future<void> loadInterstitialAd(InterstitialAd ad) {
    var existing = _interstitialLoads[adIdFor(ad)];
    if (existing?.phase == _InterstitialPhase.ready &&
        !isInterstitialReady(ad)) {
      _releaseInterstitial(ad, existing!, 'expired');
      existing = null;
    }
    if (existing != null) {
      if (existing.phase == _InterstitialPhase.presenting) {
        return Future.error(
            StateError('The interstitial is still presenting.'));
      }
      return existing.ready.future;
    }
    final adId = _nextAdId++;
    final state = _InterstitialLoad(adId);
    _loadedAds[adId] = ad;
    _interstitialLoads[adId] = state;
    state.timeout = Timer(const Duration(seconds: 120), () {
      _failInterstitialLoad(
          ad,
          state,
          const AdError(
              code: -1,
              domain: 'audienzz',
              message: 'Interstitial load timed out after 120 seconds.'));
    });
    _interstitialEvent(ad, state, 'loadRequested');
    unawaited(methodChannel.invokeMethod<void>(
      'loadInterstitialAd',
      {
        'adId': adId,
        'requestSlot': _requestSlotFor(ad),
        'adUnitId': ad.adUnitId,
        'auConfigId': ad.auConfigId,
        // Formats and API frameworks are backend-controlled. Read here, when an
        // accepted load is sent, so a config change never touches an ad that
        // is ready, loading or on screen. The format is always sent (banner
        // when unconfigured); absent APIs mean native applies MRAID 1/2/3 +
        // OMID 1. Native validates both exactly as its own remote
        // interstitial does.
        ..._backendCapabilities(ad),
        'protocols': ad.protocols.toList(),
        'placement': ad.placement,
        'playbackMethods': ad.playbackMethods.toList(),
        'videoBitrate': ad.videoBitrate,
        'videoDuration': ad.videoDuration,
        'minSizePercentage': ad.minSizePercentage,
        if (ad.sizes.isNotEmpty) 'adSizes': ad.sizes.toList(),
        if (ad.pbAdSlot != null) 'pbAdSlot': ad.pbAdSlot,
        if (ad.gpId != null) 'gpId': ad.gpId,
        if (ad.impOrtbConfig != null) 'impOrtbConfig': ad.impOrtbConfig,
        // Absent unless set, so an older plugin is unchanged.
        if (ad.slotTargeting.isNotEmpty)
          'slotTargeting': SlotTargeting.normalize(ad.slotTargeting),
      },
    ).then<void>((_) {}, onError: (Object error, StackTrace stack) {
      _failInterstitialLoad(ad, state, _interstitialError(error));
    }));
    return state.ready.future;
  }

  AdError _interstitialError(Object error) => error is AdError
      ? error
      : AdError(
          code:
              error is PlatformException ? int.tryParse(error.code) ?? -1 : -1,
          domain: error is PlatformException && error.details is String
              ? error.details as String
              : 'audienzz',
          message: error is PlatformException
              ? error.message ?? error.code
              : error.toString());

  void _interstitialEvent(
      InterstitialAd ad, _InterstitialLoad state, String name,
      {String? reason, AdError? error}) {
    ad.onLifecycleEvent?.call(
        ad,
        InterstitialAdEvent(
            loadId: state.id,
            name: name,
            timestamp: interstitialClock(),
            responseId: state.responseId,
            loadAgeMillis: state.loadedAt == null
                ? null
                : interstitialClock()
                    .difference(state.loadedAt!)
                    .inMilliseconds,
            reason: reason,
            error: error));
  }

  void _failInterstitialLoad(
      InterstitialAd ad, _InterstitialLoad state, AdError error) {
    if (_interstitialLoads[state.id] != state ||
        state.phase != _InterstitialPhase.loading) return;
    state.timeout?.cancel();
    // Remove the old generation before callbacks, so retrying from a callback works.
    _releaseInterstitial(ad, state, 'loadFailed', error: error);
    state.ready.completeError(error);
    ad.onAdFailedToLoad(ad, error);
  }

  void _releaseInterstitial(
      InterstitialAd ad, _InterstitialLoad state, String reason,
      {AdError? error}) {
    state.timeout?.cancel();
    _interstitialLoads.remove(state.id);
    _loadedAds.remove(state.id);
    unawaited(
        methodChannel.invokeMethod<void>('disposeAd', {'adId': state.id}));
    if (reason == 'loadFailed' ||
        reason == 'showFailed' ||
        reason == 'dismissed') {
      _interstitialEvent(ad, state, reason, error: error);
    }
    _interstitialEvent(ad, state, 'disposed', reason: reason);
    _reportDiscardIfUnused(ad, state, reason);
  }

  /// Release reasons translated into the cross-platform discard vocabulary, so
  /// the same situation carries the same reason on every SDK.
  static const _discardReasons = <String, String>{
    'expired': 'expired',
    'showFailed': 'presentationFailed',
    'dismissed': 'dismissedWithoutImpression',
    'publisher': 'disposed',
    'replaced': 'replaced',
  };

  /// Reports, at most once per load, that inventory which loaded successfully
  /// was released without ever recording an impression.
  ///
  /// Emitted from [_releaseInterstitial] — the single release choke point —
  /// rather than as a separate stream, so it stays aligned with the `disposed`
  /// event Flutter already synthesizes instead of duplicating it. Flutter does
  /// not forward the natives' own lifecycle events; it drives this state
  /// machine, so the native emission would otherwise double-count here.
  ///
  /// `state.loadedAt` is set only when the load succeeded, which is what
  /// excludes load failures: there was never any inventory to waste.
  /// `state.impression` excludes inventory that was actually used.
  ///
  /// It is a diagnostic, not a billing record. It counts what this SDK handed
  /// to, and took back from, the ad server — not Ad Manager's responses-served
  /// or render rate, which are measured server-side across demand sources this
  /// SDK cannot see.
  ///
  /// A terminal event is not guaranteed: if the process is killed while
  /// inventory is held, nothing is emitted for it, so these counts are a lower
  /// bound.
  void _reportDiscardIfUnused(
      InterstitialAd ad, _InterstitialLoad state, String reason) {
    if (state.loadedAt == null || state.impression || state.discardReported) {
      return;
    }
    state.discardReported = true;
    _interstitialEvent(ad, state, 'discardedWithoutImpression',
        reason: _discardReasons[reason] ?? 'disposed');
  }

  void _onInterstitialEvent(
      InterstitialAd ad, String name, Map<dynamic, dynamic>? args) {
    final state = _interstitialLoads[adIdFor(ad)];
    if (state == null) return;
    final rawError = args?['adError'] as AdError?;
    final error = AdError(
        code: rawError?.code ?? -1,
        message: rawError?.message ?? 'Interstitial presentation failed.',
        domain: args?['errorDomain'] as String?);
    switch (name) {
      case 'onAdLoaded':
        if (state.phase != _InterstitialPhase.loading) return;
        state.timeout?.cancel();
        state.phase = _InterstitialPhase.ready;
        state.loadedAt = interstitialClock();
        state.responseId = args?['responseId'] as String?;
        state.ready.complete();
        _interstitialEvent(ad, state, 'loaded');
        ad.onAdLoaded(ad);
      case 'onAdFailedToLoad':
        _failInterstitialLoad(ad, state, error);
      case 'onAdFailedToShow':
        _failInterstitialShow(ad, state, error);
      case 'onAdOpened':
        if (state.phase != _InterstitialPhase.presenting || state.opened)
          return;
        state.opened = true;
        _interstitialEvent(ad, state, 'presented');
        ad.onAdOpened?.call(ad);
      case 'onAdImpression':
        if (state.phase != _InterstitialPhase.presenting || state.impression)
          return;
        state.impression = true;
        _interstitialEvent(ad, state, 'impression');
        ad.onAdImpression?.call(ad);
      case 'onAdClosed':
        if (state.phase != _InterstitialPhase.presenting) return;
        _releaseInterstitial(ad, state, 'dismissed');
        ad.onAdClosed?.call(ad);
      case 'onAdClicked':
        if (state.phase == _InterstitialPhase.presenting)
          ad.onAdClicked?.call(ad);
    }
  }

  void _failInterstitialShow(
      InterstitialAd ad, _InterstitialLoad state, AdError error) {
    if (_interstitialLoads[state.id] != state) return;
    _releaseInterstitial(ad, state, 'showFailed', error: error);
    ad.onAdFailedToShow?.call(ad, error);
  }

  /// Undo a failed native load: drop the registry entry (so a retry actually
  /// re-loads instead of early-returning "already registered") and surface the
  /// failure through the ad's own `onAdFailedToLoad` callback.
  void _handleLoadChannelFailure(int adId, Ad ad, PlatformException e) {
    _loadedAds.remove(adId);
    final error = AdError(
      code: int.tryParse(e.code) ?? -1,
      message: e.message ?? 'Failed to load ad',
    );
    if (ad is BannerAd) {
      ad.onAdFailedToLoad(ad, error);
    } else if (ad is RewardedAd) {
      ad.onAdFailedToLoad(ad, error);
    } else if (ad is InterstitialAd) {
      ad.onAdFailedToLoad(ad, error);
    }
  }

  Future<void> showAdWithoutView(AdWithoutView ad) async {
    final adId = adIdFor(ad);

    // A real throw, not an assert: asserts are stripped in release builds, so
    // an unloaded ad would otherwise send {'adId': null} to the native side.
    if (adId == null) {
      throw StateError(
        'Ad has not been loaded or has already been disposed.',
      );
    }

    if (ad is InterstitialAd) {
      final state = _interstitialLoads[adId];
      if (state?.phase != _InterstitialPhase.ready) {
        throw StateError(
            'Interstitial is not ready or is already presenting. Await load() first.');
      }
      state!.phase = _InterstitialPhase.presenting;
      _interstitialEvent(ad, state, 'showAttempted');
      try {
        await methodChannel
            .invokeMethod<void>('showAdWithoutView', {'adId': adId});
      } on PlatformException catch (error) {
        _failInterstitialShow(ad, state, _interstitialError(error));
        rethrow;
      }
      return;
    }
    return methodChannel.invokeMethod<void>(
      'showAdWithoutView',
      {'adId': adId},
    );
  }

  Future<AdSize?> getPlatformAdSize(BannerAd ad) async {
    final adId = adIdFor(ad);

    if (adId == null) {
      throw StateError(
        'Ad has not been loaded or has already been disposed.',
      );
    }

    final previous = _bannerSizes[adId];
    final size = await methodChannel.invokeMethod<AdSize?>(
      'getPlatformAdSize',
      {'adId': adId},
    );
    // A size event received during this query is newer than its reply.
    final latest = _bannerSizes[adId];
    final result = !identical(previous, latest) ? latest : size ?? latest;
    if (result != null && adIdFor(ad) == adId) {
      _recordDeliveredSize(ad, result, 'lookup');
    }
    return result;
  }

  Future<void> disposeAd(Ad ad) {
    final adId = adIdFor(ad);
    if (ad is InterstitialAd) {
      final state = _interstitialLoads[adId];
      if (state == null) return Future.value();
      if (state.phase == _InterstitialPhase.presenting) {
        _interstitialEvent(ad, state, 'disposeDeferred',
            reason: 'presentationInProgress');
      } else {
        _releaseInterstitial(ad, state, 'publisher');
        if (!state.ready.isCompleted) {
          state.ready.completeError(
              StateError('Interstitial disposed while loading.'));
        }
      }
      return Future.value();
    }
    _adPages.remove(adId);
    _bannerSizes.remove(adId);
    _keptNatively.remove(adId);
    _deliveredCreative.remove(adId);
    if (ad is BannerAd) {
      _resetDeliveredSize(ad);
    }
    // Ids are allocated monotonically and never reused, so a stale entry cannot be misattributed
    // to a later ad — it simply accumulates for the life of the isolate. Retained bookkeeping for
    // every banner an app ever obscures is the leak.
    _obscuredAdIds.remove(adId);
    final disposedAd = _loadedAds.remove(adId);

    if (disposedAd == null) {
      return Future<void>.value();
    }

    return methodChannel.invokeMethod<void>(
      'disposeAd',
      {'adId': adId},
    );
  }

  /// Scroll-aware loading: what the widget sees of the reader's scrolling,
  /// which native geometry cannot. [hold]: scrolling past too fast to become
  /// viewable. [inZone]: within the prefetch distance of the viewport.
  Future<void> setBannerLoadGate(
    BannerAd ad, {
    required bool hold,
    required bool inZone,
  }) {
    final adId = adIdFor(ad);
    if (adId == null || !ad.scrollAwareLoading) {
      return Future<void>.value();
    }
    return methodChannel.invokeMethod<void>(
      'setBannerLoadGate',
      {'adId': adId, 'hold': hold, 'inZone': inZone},
    );
  }

  /// Internal widget visibility signal, independent of the publisher pause API.
  Future<void> setBannerViewportVisible(BannerAd ad, {required bool visible}) {
    final adId = adIdFor(ad);
    if (adId == null) {
      return Future<void>.value();
    }
    return methodChannel.invokeMethod<void>(
      'setBannerViewportVisible',
      {'adId': adId, 'visible': visible},
    );
  }

  Future<void> pauseBannerAutoRefresh(BannerAd ad) {
    final adId = adIdFor(ad);
    if (adId == null) return Future<void>.value();
    return methodChannel.invokeMethod<void>(
      'pauseBannerAutoRefresh',
      {'adId': adId},
    );
  }

  Future<void> resumeBannerAutoRefresh(BannerAd ad) {
    final adId = adIdFor(ad);
    if (adId == null) return Future<void>.value();
    return methodChannel.invokeMethod<void>(
      'resumeBannerAutoRefresh',
      {'adId': adId},
    );
  }

  /// Force a fresh auction now for [ad], regardless of the refresh timer —
  /// calls the native `AUBannerView.reloadAd()` / `AudienzzAdViewHandler.reloadAd()`.
  Future<void> reloadBanner(BannerAd ad) {
    final adId = adIdFor(ad);
    if (adId == null) return Future<void>.value();
    return methodChannel.invokeMethod<void>(
      'reloadBanner',
      {'adId': adId},
    );
  }

  /// Pauses auto-refresh for every currently loaded banner ad.
  Future<void> pauseAllBannerAutoRefresh() async {
    for (final entry in _loadedAds.entries) {
      if (entry.value is BannerAd) {
        await methodChannel.invokeMethod<void>(
          'pauseBannerAutoRefresh',
          {'adId': entry.key},
        );
      }
    }
  }

  /// Resumes auto-refresh for every currently loaded banner ad.
  Future<void> resumeAllBannerAutoRefresh() async {
    for (final entry in _loadedAds.entries) {
      if (entry.value is BannerAd) {
        await methodChannel.invokeMethod<void>(
          'resumeBannerAutoRefresh',
          {'adId': entry.key},
        );
      }
    }
  }
}

enum _InterstitialPhase { loading, ready, presenting }

final class _InterstitialLoad {
  _InterstitialLoad(this.id);
  final int id;
  final ready = Completer<void>();
  _InterstitialPhase phase = _InterstitialPhase.loading;
  Timer? timeout;
  DateTime? loadedAt;
  String? responseId;
  bool opened = false;
  bool impression = false;

  /// One discard report per load, however many release paths this state
  /// passes through.
  bool discardReported = false;
}

/// A banner's delivered size. The value changes at once — `adSize` is never
/// stale — but listeners are told at the end of the frame when the change
/// happens during a build: a dispose from a widget's `dispose`, a load from
/// `initState`. A listener that calls `setState` would otherwise throw there.
final class _DeliveredSize extends ChangeNotifier
    implements ValueListenable<AdSize?> {
  AdSize? _value;

  @override
  AdSize? get value => _value;

  void update(AdSize? next) {
    final current = _value;
    final same = identical(current, next) ||
        (current != null &&
            next != null &&
            current.width == next.width &&
            current.height == next.height);
    if (same) {
      return;
    }
    _value = next;
    SchedulerPhase? phase;
    try {
      phase = SchedulerBinding.instance.schedulerPhase;
    } on Object catch (_) {
      phase = null; // No binding (pure Dart use): nothing can be building.
    }
    if (phase == null ||
        phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      notifyListeners();
    } else {
      SchedulerBinding.instance
        ..addPostFrameCallback((_) => notifyListeners())
        ..ensureVisualUpdate();
    }
  }
}
