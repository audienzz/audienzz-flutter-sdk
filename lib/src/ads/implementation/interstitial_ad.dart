import 'package:audienzz_sdk_flutter/src/ad_instance_manager.dart';
import 'package:audienzz_sdk_flutter/src/ads/base/ad_without_view.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_error.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:audienzz_sdk_flutter/src/entities/interstitial_ad_event.dart';
import 'package:audienzz_sdk_flutter/src/entities/min_size_percentage.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/placement.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/playback_method.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/protocol.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/video_bitrate.dart';
import 'package:audienzz_sdk_flutter/src/entities/video_parameters/video_duration.dart';

/// Class for work with interstitial ads.
///
/// The formats and API frameworks it requests are not arguments: they are
/// backend-controlled. A hand-built interstitial asks for banner only with
/// MRAID 1/2/3 + OMID 1; a [RemoteInterstitialAd] uses its ad config's
/// `prebidConfig.format` / `prebidConfig.apis` (banner when it has none).
class InterstitialAd extends AdWithoutView {
  const InterstitialAd({
    required super.adUnitId,
    required super.auConfigId,
    required this.onAdLoaded,
    required this.onAdFailedToLoad,
    this.minSizePercentage = const MinSizePercentage(width: 80, height: 60),
    this.sizes = const <AdSize>{},
    // The native interstitial defaults: VAST 2.0, interstitial placement, muted
    // autoplay. They were empty protocols and an in-banner placement, which
    // the plugins forwarded as-is, so every Flutter video interstitial was
    // described to bidders as a banner slot with no supported protocol.
    this.protocols = const {Protocol.vast2_0},
    this.placement = Placement.interstitial,
    this.playbackMethods = const {PlaybackMethod.autoPlaySoundOff},
    this.videoBitrate = const VideoBitrate(min: 300, max: 1500),
    this.videoDuration = const VideoDuration(min: 1, max: 30),
    this.pbAdSlot,
    this.gpId,
    this.impOrtbConfig,
    this.slotTargeting = const {},
    this.onAdOpened,
    this.onAdClosed,
    this.onAdClicked,
    this.onAdImpression,
    this.onAdFailedToShow,
    this.onLifecycleEvent,
  });

  /// Specify width and height of the ad unit in percents, will be used
  /// in a bid request
  final MinSizePercentage minSizePercentage;

  /// Specify width and height of the ad unit, will be used in a bid request
  final Set<AdSize> sizes;

  /// Array or enum of OpenRTB 2.5 supported Protocols.
  final Set<Protocol> protocols;

  /// Placement type for the ad
  final Placement placement;

  ///Array of OpenRTB 2.5 playback methods. Only one method is typically used
  ///in practice. It is strongly advised to use only the
  ///[PlaybackMethod.autoPlaySoundOn]`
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

  /// Key-values for this ad only, e.g. `{'position': ['wideboard_3']}`. See
  /// [SlotTargeting]. Read when the ad is loaded.
  final Map<String, List<String>> slotTargeting;

  /// A callback triggered when an ad is received.
  final void Function(InterstitialAd ad) onAdLoaded;

  /// A callback triggered when an ad request failed.
  final void Function(InterstitialAd ad, AdError? error) onAdFailedToLoad;

  /// A callback triggered when an ad opens an overlay that covers the screen.
  final void Function(InterstitialAd ad)? onAdOpened;

  /// A callback triggered when the user is about to return to the app.
  final void Function(InterstitialAd ad)? onAdClosed;

  /// A callback triggered when a click is recorded for an ad.
  final void Function(InterstitialAd ad)? onAdClicked;

  /// A callback triggered when Google records the impression.
  final void Function(InterstitialAd ad)? onAdImpression;

  /// Whether this object has an ad ready for an explicit show call.
  bool get isReady => adInstanceManager.isInterstitialReady(this);

  /// A presentation failure; distinct from a load failure or a successful dismissal.
  final void Function(InterstitialAd ad, AdError error)? onAdFailedToShow;

  final void Function(InterstitialAd ad, InterstitialAdEvent event)?
      onLifecycleEvent;

  /// Loads once; concurrent calls share the request and retain ready inventory.
  /// Load failures are reported through [onAdFailedToLoad]. By default the future
  /// settles without an error, preserving callback-only callers.
  /// Check [isReady] before showing.
  /// Set [throwOnFailure] to await readiness with errors for load failure,
  /// cancellation, busy state, or the 120-second timeout.
  Future<void> load({bool throwOnFailure = false}) {
    final ready = adInstanceManager.loadInterstitialAd(this);
    return throwOnFailure ? ready : ready.catchError((Object _) {});
  }

  /// Function to show this ad, requires ad to be loaded before invoking.
  /// In case of invoking before the ad is loaded error will be thrown
  Future<void> show() => adInstanceManager.showAdWithoutView(this);

  @override
  List<Object?> get props => [
        adUnitId,
        auConfigId,
        onAdLoaded,
        onAdFailedToLoad,
        onAdOpened,
        onAdClosed,
        onAdClicked,
        onAdImpression,
        onAdFailedToShow,
        onLifecycleEvent,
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
