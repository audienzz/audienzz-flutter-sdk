## 0.3.9

- **Native SDKs: iOS 0.4.13, Android 0.3.11.** iOS 0.4.12 loads a remote banner once its ad config
  arrives if the banner was created first. iOS 0.4.13 builds against PrebidMobile 3.5.0 for SPM
  apps; CocoaPods apps keep 3.4.1 or lower. Android 0.3.11 fixes a first-launch issue in
  `initializeRemoteSdk`, which Flutter does not call. iOS apps update the tag in their Podfile line
  to `0.4.13`.

## 0.3.8

- **Native SDKs: iOS 0.4.11, Android 0.3.10.** Own campaigns now get `au_mediationExcl=1` whatever
  their price (banners and interstitials), so priced own campaigns are no longer blocked by the GAM
  floors. iOS apps update the tag in their Podfile line to `0.4.11`.
- **Backend switch `mediationExclEnabled` is forwarded to native.** Flutter fetches the publisher
  config in Dart, so it now passes `mediationExclEnabled` on to the native SDKs at initialize;
  `false` turns `au_mediationExcl` off for that publisher, absent keeps it on.

## 0.3.7

- **Native SDKs: iOS 0.4.10, Android 0.3.9.** Interstitials (`RemoteInterstitialAd`, `InterstitialAd`)
  now send `au_mediationExcl=1` when a zero-price own campaign wins Prebid, as banners already did, so
  a GAM sponsorship line item can serve it above AdX. iOS apps update the tag in their Podfile line to
  `0.4.10`.

## 0.3.6

- **Native SDKs: iOS 0.4.9, Android 0.3.8.** They bring anchor banners, per-slot key-values, ad
  sizes per slot (`config.sizeMapping` / `config.fitFilter`), slot clearing and refresh on return,
  banner-only interstitials by default and `au_mediationExcl` for own campaigns. **iOS apps must add
  one Podfile line:** CocoaPods trunk is read-only since 2026-12-02, so the iOS SDK comes from its
  GitHub tag: `pod 'AudienzziOSSDK', :git => 'https://github.com/audienzz/audienzz-ios-sdk.git', :tag => '0.4.9'` (see README, "iOS: Podfile line"). The native SDKs' own Prebid creative
  resizer is turned off for Flutter banners; the plugin keeps resizing them itself, as before.
- **iOS: no reload loop in fluid slots when a Prebid bid wins.** In a slot whose ad config sets
  `gamConfig.includeFluid`, the iOS plugin resized Google's view to the Prebid creative size while
  the native SDK keeps that view as wide as the slot. Each side undid the other after every load:
  Google answered the size change with a new request of its own (same bid, no new auction; seen on
  iPad ePaper as dozens of GAM and Xandr impressions per minute on a blank page), and on the
  simulator the two size callbacks recursed until the app crashed. `resizeToPrebidCreative` no
  longer applies to fluid slots; Google centers a fixed-size creative inside the fluid view, as in
  the native SDK. Android was not affected (it resizes once per load).
- **Anchor: inline mode, hidden until the first ad.** `AudienzzAnchorBanner(inline: true)` puts
  the anchor where the widget is, full width, e.g. above the app's own bottom navigation, instead of
  docking it to the screen edge: it takes space in the layout (0 until the first ad, then ad plus
  tab; 1 logical pixel on Android, which needs a size to create the platform view) and reports its
  height through `onInlineHeightChanged`. Both modes show nothing (no bar, tab or inset) until the
  first ad. Needs the native SDKs with `attachInline`.
- **Slot clearing and refresh on return for `AudienzzBanner`** (ad config `clearDistanceDp`,
  `refreshOnReturnMinSeconds`, `refreshOnReturnDistanceDp`), as in the native SDKs. Farther than
  the clear distance, the slot's ad is destroyed and the slot keeps its height; back within the
  prefetch distance, a new auction runs in the same slot, reported as a reload. A slot that still
  shows its ad refreshes when it comes back within the return distance (default: the prefetch
  distance) if the ad is old enough; with a return distance of 0 it has to be refresh-eligible for
  1 s first. `AdWidget` measures the distance to the visible area on its visibility poll, only for
  slots with these settings. New plugin calls: `loadBannerAd` `continuesSlot`, and
  `refreshBannerOnReturn`. Needs `AUBannerView.markContinuesSlot()` /
  `refreshOnReturn(minSeconds:)` and `AudienzzAdViewHandler.markContinuesSlot()` /
  `refreshOnReturn(minAgeMillis)` (native SDKs, not released yet). Diagnostics:
  `AUDZ slot clear`, `AUDZ slot config-invalid`, and the native `returnRefresh` / `returnSkip`.
- **Ad sizes per slot: `config.sizeMapping` and `config.fitFilter`** (remote banners).
  - `sizeMapping` gives size lists per window width (and optionally height), so a tablet or
    landscape layout can request 728x90, 800x250 or 970x250 while a phone requests 320x50 and
    300x250.
  - `fitFilter` keeps only the sizes that fit the window.
  - Applied in Dart when the `RemoteBannerAd` is created. Flutter uses the window width as the slot
    width; a new space (rotation) needs a new ad.
  - When no size is left, nothing is requested and `onAdFailedToLoad` gets
    `AdError(code: RemoteBannerAd.noFittingSizeErrorCode)` (1001).
  - New SDK-owned key-values `au_bp` and `au_sm`. Values under these names from the app or the ad
    config's `targeting` are dropped. They need to be created in GAM.
  - Off unless the ad config has the blocks. See `docs/ad-sizes-per-slot.md`.
- **iOS: inline adaptive banners request their adaptive size.** With `adaptiveBannerConfig`
  enabled, the iOS plugin built the inline adaptive size but sent GAM only the fixed sizes: Google
  takes the request sizes from `validAdSizes` alone. The adaptive size is now sent first (e.g.
  `sz=320x874|300x250|300x600|320x50`), the fixed sizes stay; `includeReservationSizes: false`
  sends the adaptive size alone. Android already did this.
- **`ANCHORED` adaptive banners use the large anchored size on both platforms.** For a banner
  whose `adaptiveBannerConfig.type` is `ANCHORED`, the Android plugin asked Google for the standard
  anchored size and the iOS plugin fell through to an inline adaptive size. Both now request
  Google's large anchored size (50–150 dp, at most 20% of the screen height) first, as the native
  SDKs do; the fixed sizes stay behind it unless `includeReservationSizes: false`.
- **Anchor close duration and show triggers.** `AudienzzAnchorBanner` `closeDuration` (`'session'`,
  `'page'`, or `'30m'` / `'24h'` / `'7d'`, kept across app restarts), `showAfterSeconds` and
  `showAfterScrollPoints` (whichever comes first). The native SDKs cannot see Flutter's scrolling,
  so the widget watches `scrollController`, else the nearest enclosing `Scrollable`, and docks the
  native anchor once the distance is reached. `null` = backend `anchorConfig`.
- **Anchor ads: frequency cap for the collapsible overlay.** `AudienzzAnchorBanner`
  `collapsibleMaxPerSession` (expanded collapsible ads per ad config and app session) and
  `collapsibleMinIntervalSeconds` (time between two of them); a capped load is a normal anchor.
  `null` = backend `anchorConfig`, `0` = no cap. Needs the native SDKs with the cap.
- **Anchor ads.** New `AudienzzAnchorBanner`: an ad docked to the bottom (or top) of the screen,
  above the app's content, like a tab bar. It takes no space in the layout; while its page is the
  current one the native SDK docks it to the window and makes room for it (iOS: the safe area grows,
  so `MediaQuery.padding` / `SafeArea` keep content above it; Android: the Flutter view shrinks).
  Reporting another page removes it, coming back docks it again with a fresh ad, and removing the
  widget removes it. `position`, `controlStyle` (none / collapse tab / close), `collapsible` and
  `colors` (light and dark) win over the ad config's backend `anchorConfig`; unset ones come from
  it. `AudienzzAnchorController.setCollapsed`, and `onCollapseChanged` / `onClose` /
  `onAdSizeChanged` next to the usual ad callbacks. `RemoteAdConfiguration` keeps the backend
  `anchorConfig`. The plugins hand the anchor's ad config to the native SDK, which needs
  `registerAdConfigs` and the native anchor: iOS SDK > 0.4.8 and Android SDK > 0.3.7 (
  merged as audienzz/audienzz-ios-sdk#73 and audienzz/audienzz-android-sdk#34, not released yet).
- **Per-slot key-values.** `slotTargeting` (`Map<String, List<String>>`) on `AudienzzBanner`,
  `RemoteBannerAd`, `RemoteInterstitialAd`, `BannerAd`, `InterstitialAd` and `RewardedAd`, added to
  the ad config's new `targeting` object for remote and gallery ads (a key set in both sends the
  values of both; the app does not replace the ad config's). Sent to the plugins as
  `slotTargeting` and applied to the native ad before its first auction (GAM and Prebid). Takes
  effect with native SDKs that support per-slot key-values; older ones ignore it.
- **`AudienzzAnchorBanner.slotTargeting`.** Per-slot key-values for an anchor, sent with
  `attachAnchor`; a change while docked goes to the plugins as `setAnchorSlotTargeting` and applies
  from the next auction without docking again. The anchor's ad config `targeting` stays. On Android
  it needs `AudienzzAnchoredBannerView.setSlotTargeting` (Android SDK > 0.3.7, not merged yet);
  older ones ignore it.

## 0.3.5

- **`onAdRendered` for gallery ads and banners.** New `AudienzzGalleryAds.onAdRendered(slotKey,
  size)` and `BannerAd.onAdRendered(ad, size)` (also on `RemoteBannerAd`): once per delivery,
  refreshes included, always after `onAdLoaded`, with the size the delivered creative shows at. It
  waits for what can still change that size after the load: the Prebid creative check of
  `resizeToPrebidCreative` (up to about 1 s) and a fluid creative's height. `onAdLoaded` may come
  before either, and `onAdSizeChanged` only fires when the size changes, so neither gave the size
  of every delivery. Sent by both plugins as a new `onAdRendered` event; a later size correction
  still arrives through `onAdSizeChanged` only.

## 0.3.4

- **Fluid GAM size for remote banners.** An ad config can set `gamConfig.includeFluid: true`. The
  banner then also asks GAM for the fluid size next to its fixed `gamConfig.adSizes`, so fluid
  creatives such as GAM native styles can serve into the same slot. Prebid is unaffected and keeps
  bidding on `prebidConfig.adSizes`. A fluid ad spans the slot's width; its height is measured
  (Android) or taken from Google (iOS) and reported through `onAdSizeChanged`, so `AudienzzBanner`
  and `AdWidget` size to it. On Android, Google does not report a fluid creative as fluid (a 427 dp
  creative came back as 320x50, a 303 dp one as 300x600), so with fluid on every delivery is sized
  from its measured height; the size is held until then, falling back to Google's after 1 s. Off when absent or not a JSON boolean. Same behaviour as the native
  SDKs (audienzz/audienzz-android-sdk#29, audienzz/audienzz-ios-sdk#68).
- **Gallery ads for paged screens (ePaper).** New `AudienzzGalleryAds` (wraps a `PageView`, given
  its `PageController` and the ad slots) and `AudienzzGalleryAd` (shows a slot's ad in its tile). A
  slot requests its remote-config banner once the reader is within its preload distance of the
  slot's page, instead of when the screen opens or when the tile is built, and keeps it across tile
  rebuilds. The distance is the ad config's new `config.preloadDistancePages`, 2 when absent.
  Refresh is the ad config's `refreshTimeSeconds`, as for a `RemoteBanner`. Leaving the page (an
  article on top, background) and coming back does not reload: the ad is paused and kept
  (`BannerAd.keepsAdAcrossPages`, sent to native as `keepsAdAcrossPages`), unless the ad config's
  new `config.refreshOnBack` is `true` (default `false`), which reloads it on return. On iOS the plugin embeds a kept ad through a container view:
  Flutter removes a platform view's root view when its tile is swiped out, and
  `AUBannerView.removeFromSuperview()` is the SDK's destructor, so the ad died with its first tile
  rebuild.
- **Native SDKs updated to Android `0.3.6` and iOS `0.4.6`:** gallery ads' `keepsAdAcrossPages`
  (set directly on both platforms) and fluid GAM sizes (`gamConfig.includeFluid`).

## 0.3.3

- Native SDKs updated to Android `0.3.5` and iOS `0.4.5`: new `placementVisible` analytics event,
  analytics `publisher_id` renamed `sdk_id`, the iOS IDFA is read off the main thread (fixes app
  hangs), new iOS GAM key `isIFAavailable`, and Android analytics `consent_string` is no longer
  missing on the first page of a session.
- Remote config is fetched from ws-sdk-config `sdks/{sdkId}` (and `sdks/{sdkId}/ad-configs`)
  instead of `publishers/{id}`. Same response; a server without the new route (HTTP 404) falls
  back to the old one.
- Analytics `sdk_id` is the remote config's `sdkId`; without one it is the id passed to
  `initializeRemote`. The rename from `publisher_id` and the new `placementVisible` event come
  from the native SDKs updated above.

## 0.3.2

- **Fix (Android): banners are centered in a full-width slot.** An inline adaptive banner (e.g. a
  320-wide adaptive config) drew its ad at the left edge, because Google's view was stretched to
  the slot and its child fills it. Google's view now takes the delivered ad's width inside a
  centered, top-aligned container (as on iOS); before the first ad it still fills the slot, which
  lazy loading needs. Each request first widens it to the widest ad that request can return (GAM
  or Prebid sizes), so a wider ad after a refresh is never cut by the previous ad's width.
- **Fix: Prebid banners take their own size by default.** When GAM rendered a winning Prebid bid
  inside a creative of another size, the ad was cut off (bid larger than GAM's creative) or shown
  smaller and off-centre (bid smaller). Once the Prebid creative rendered, the banner is now sized
  to the winning bid (`hb_size`) in both directions. `config.resizeToPrebidCreative` now defaults
  to on (it was off and only shrank); set it to `false` to keep GAM's size. Creatives GAM served
  itself are unchanged. A Prebid creative is recognised by GAM's `Prebid` app event or, when the
  line item's creative does not dispatch it (nexx360's do not), by the `hb_size` in its markup
  (Prebid's `findPrebidCreativeSize`). While that check runs, GAM's size is held back, so the slot
  goes straight to the right height instead of bouncing (250 → 600 → 250); after 1 s without an
  answer GAM's size is reported.
- **Fix: interstitials request banner only unless the ad config asks for video.** Since 0.3.0 every
  Flutter interstitial without a `prebidConfig.format` (all hand-built ones, and remote ones the
  backend has not configured) asked for banner + video, and that video impression (no player size,
  VAST 2.0 only) took bids away from 320x480 banner interstitials. Dart now sends `banner` when
  the format is missing or unknown; `video` / `bannerAndVideo` in the ad config still opt in.
- **Fix: an interstitial with sizes no longer sends minimum size percentages.** With them, Prebid
  Server replaced `banner.format` with sizes from its own interstitial list, so a placement
  configured for 320x480 asked bidders for sizes it never named. They are still sent when no
  sizes are given. Before 0.3.0 banner interstitials never sent them.
- **Fix (iOS): interstitial sizes are no longer sent twice.** The workaround for
  prebid-mobile-ios#1135 duplicated every size in `banner.format`; Prebid already sends them.

## 0.3.1

- **Behavior change: a remote banner without a refresh interval no longer refreshes.** When the ad
  config's `refreshTimeSeconds` is missing or `null`, the banner now has no periodic refresh (same as
  `0`) instead of the 10-second fallback introduced in 0.3.0. The interval is sent to native as an
  explicit `0`, which both pinned native releases treat as "no periodic refresh". Explicit backend
  values are unchanged. Page-impression and foreground/interstitial recovery reloads still apply.
- **Fix: `AudienzzBanner` now sizes to the delivered creative for every placement.** In 0.3.0 only
  adaptive placements adopted the delivered height; a fixed multi-size placement (e.g. `300x250` +
  `320x50`) stayed at `placeholderHeight` (default 250), cutting off taller creatives and leaving a
  gap under shorter ones. The slot now resizes on every delivery, including refreshes that serve a
  different size and iOS size updates after `onAdLoaded`. A slow size lookup can no longer override
  a newer delivery.
- **New: read the delivered size.** `AudienzzBanner.onAdSizeChanged(banner, size)` fires on the
  first delivery and whenever the size changes (before the matching `onAdLoaded`), and
  `AudienzzBannerController.adSize` exposes the current size. It is `null` before delivery, after
  the slot releases its ad and once the banner is disposed; listeners are notified of every change,
  including that reset (deferred to the end of the frame when it happens during a build).
- **New: `AudienzzBanner(sizeToCreative: false)`** keeps the slot at `placeholderHeight` for
  publishers whose own wrapper owns the layout; the size is still reported.
- `placeholderHeight` is unchanged as the reservation before the first creative; set it per
  placement (e.g. `50` for a top banner). It is not a maximum: maximum heights are controlled by
  the placement's ad configuration sizes.
- **`RemoteBannerAd` sizing, on both platforms.** The Android plugin now sends `onAdSizeChanged`
  before `onAdLoaded` whenever a delivery's size changes, as iOS already did — previously an
  Android `RemoteBannerAd` never received it. New `BannerAd.adSize` and `adSizeListenable` expose
  the delivered size; it resets to `null` on dispose (listeners are notified, at the end of the
  frame when that happens during a build), so a reused ad starts clean. `AdWidget` in an open-height parent (`ListView`, `Column`, scroll view)
  reserves the first configured size and then takes the delivered size; a parent that fixes the
  size keeps control, unchanged. Diagnostics log `AUDZ banner size` / `AUDZ banner loaded` for
  every banner.
- **New ad config field `config.resizeToPrebidCreative` (default off).** When GAM renders a Prebid
  creative inside a larger GAM creative (a 300x250 bid in a 300x600 creative), the banner is cut
  to the winning bid's `hb_size` once the Prebid creative rendered (GAM's `Prebid` app event).
  Only shrinks; a creative GAM served itself keeps GAM's size; every refresh still requests all
  configured sizes. Implemented in both plugins of this package; the native SDKs do not read it.
- No native SDK changes; still requires AudienzziOSSDK `~> 0.4.3` and `com.audienzz:sdk:0.3.3`.
  (The Android plugin in this package changed; the native SDK did not.)

## 0.3.0

- Remote banner interval fallback is now 10 seconds when backend `refreshTimeSeconds` is missing/null.
  Backend values remain authoritative; 0 disables periodic refresh. The pinned Android 0.3.3 and
  iOS 0.4.3 releases count eligible time only, preserve the interval across pauses, and honor positive
  backend intervals without the old 30-second clamp.

- Requires AudienzziOSSDK `~> 0.4.3` and `com.audienzz:sdk:0.3.3`.
- Examples now resolve the published native releases by default; local native builds require
  an explicit override. The iOS example resolves the native SDK through CocoaPods trunk.
- `InterstitialAd` video defaults now match the native interstitial: `protocols` `{vast2_0}`
  (was empty), `placement` `Placement.interstitial` (was `inBanner`), `playbackMethods`
  `{autoPlaySoundOff}` (was `{enterSoundOff}`); iOS also sends `plcmnt` interstitial.

- **Breaking — interstitial formats and API frameworks are backend-controlled.** Removed the
  `adFormat` and `apiParameters` arguments from `InterstitialAd` and `RemoteInterstitialAd`. A
  remote interstitial forwards its ad config's `prebidConfig.format` / `prebidConfig.apis` with each
  accepted load and the native SDK validates them (defaults `bannerAndVideo`, `[3, 5, 6, 7]`); a
  hand-built interstitial always uses the defaults. Both plugins now build one ad unit for every
  format (the minimum size percentages always apply) and advertise MP4 only. See
  `docs/interstitial-capabilities.md`.

- Restore callback-based error handling for interstitial `load()` by default, including remote
  configuration failures. Existing unawaited calls no longer acquire an unhandled error future.
- Add `load(throwOnFailure: true)` for explicit awaited readiness/error handling.
  `InterstitialPresentationController.preload()` retains its throwing contract.
  A default `load()` future completing does not prove readiness; use `isReady` or `onAdLoaded`.

## 0.1.9

* Honor `pauseAutoRefresh()` / `resumeAutoRefresh()` (and the all-ads variants) on iOS: a manual pause — e.g. when a same-route overlay covers the banner, which the native geometry poll can't detect — is no longer auto-resumed by the visibility poll within half a second (Android already honored these)
* Fix remote-config cold start: when the initial config fetch failed with no usable cache, the native SDK was never initialized (zero ads for the whole session even after connectivity returned) — background polling now completes initialization once config becomes available
* Fix iOS banner ads dropping all bid signals: `bannerParameters` / `videoParameters` (API frameworks, protocols, placement, playback, bitrate, duration) were assigned into an uninitialized object and silently discarded — they now reach the bid request
* Fix iOS rewarded video sending `maxduration = 1s` (a copy-paste set `maxDuration` twice); `minDuration` is now set correctly
* Fix iOS interstitial overwriting the publisher's `impOrtbConfig` with the multisize workaround — the sizes are now merged into the publisher config instead of replacing it; interstitial video requests also carry API/bitrate/duration signals
* Fix a schain-less remote config throwing during decode (`schain` is optional)
* Fix ad lookup colliding two identically-configured ads (registry now keys by object identity)
* Fix a failed native ad load leaving the ad registered forever and silently no-opping retries — the failure now surfaces through `onAdFailedToLoad`
* Fix Android `showAdWithoutView` replying twice on a failed show (raised `IllegalStateException`); failed full-screen shows are now surfaced instead of silently reported as success, with a single-use guard against a second show
* Fix disposed banners continuing to run Prebid auctions: dispose now stops auto-refresh and tears down the banner view/timers on both platforms; iOS full-screen ads no longer leak their view/handler/GAM ad
* Fix `StickyAdWrapper` crashing when used outside a scrollable
* Fix `getUserExt()` and external-ID decoding throwing on the platform map type
* Namespace the remote-config cache by publisher id + URL so switching publisher/endpoint can't serve a stale config
* Surface show/present failures for full-screen formats on both platforms instead of hanging or misreporting them; iOS `rootViewController` resolution no longer force-crashes scene-based / add-to-app hosts
* Bump native dependencies to AudienzziOSSDK 0.2.7 and com.audienzz:sdk 0.1.7, which carry the corresponding native audit fixes

## 0.1.8

* Fix iOS external user IDs (EIDs) never reaching the bid request: the values were stored under the `uniqueIds` key but the native SDK reads `uids`, so `user.ext.eids` went out with no IDs on iOS (Android was unaffected). EIDs now serialize correctly, restoring iOS demand/fill for publishers using external identity
* Fix iOS banner ads not setting a `rootViewController` on the GMA banner before load, which could cause failed loads and unrecorded impressions/clicks
* Fix iOS `isLazyLoad` defaulting to `true` when the argument was absent (now `false`, matching the Dart default) — an accidental lazy load never fetches inside a Flutter platform view on iOS
* Fix invalid schain JSON generated during remote initialization: `asi`/`sid` string values were interpolated unquoted, producing malformed JSON

## 0.1.7

* Add `pauseAllAutoRefresh()` / `resumeAllAutoRefresh()` to pause and resume auto-refresh across all loaded banner ads (e.g. when showing a full-screen overlay the SDK can't see)
* Auto-detect same-route overlay occlusion via hit-test: a smart-refresh banner covered by an `OverlayEntry`/dialog on the same route now pauses its auto-refresh without any publisher code
* Document consent/init order in the README — obtain user consent before initializing the SDK and loading ads

## 0.1.6

* Handle smart-refresh banner visibility entirely inside the SDK (scroll geometry, route changes, and app lifecycle) — no publisher-side visibility handling required
* Bump iOS native dependency to AudienzziOSSDK 0.2.6 (Google Mobile Ads SDK 13)
* Guard against `isLazyLoad: true` without `smartRefresh: true` on Flutter (off-screen ads would never load); lazy load is disabled with a log message for that combination

## 0.1.5

* Mute GMA ads by default: bump native dependencies to AudienzziOSSDK 0.2.5 and com.audienzz:sdk 0.1.5, which set the GMA mute flag when the backend-driven app volume is 0

## 0.1.0

* Add lazy loading support for banner ads (defers demand fetch until ad enters the viewport)
* Add smart refresh support for banner ads (pauses auto-refresh when ad is off-screen, resumes with stale-aware timing when it returns)
* Add prefetch distance support: configurable margin (default 200 dp/pt) that triggers demand fetch before the ad enters the viewport
* Bump iOS native dependency to AudienzziOSSDK 0.2.1
* Fix infinite loading when lazy load is enabled (AdWidget now always rendered in the widget tree)

## 0.0.10

* Fix crash on network error during initialization
* Implement fallback polling for initialization

## 0.0.9

* Implement sticky ads header
* Bump native dependencies: iOS SDK 0.1.7, Android SDK 0.0.13
* Fix static/dynamic hybrid linking issue
* Update README with sticky ads documentation

## 0.0.8

* Added remote configuration feature
* Updated Readme with new documentation

## 0.0.7

* Added default values for API
* Added automatic PPID feature
* Update Audienzz native dependencies to latest version

## 0.0.6
* Add method to set Schain object
* Update Audienzz native dependencies to latest version

## 0.0.5

* Update Audienzz native dependencies to latest version
* Add support for targeting configuration

## 0.0.4

* Hotfix for multisize feature on iOS platform

## 0.0.3 

* Update Audienzz native dependencies to latest version
* Add support for imp level ORTB config
* Add support for multiple ad sizes configuration

## 0.0.2

* Update Audienzz native dependencies to latest version
* Remove deprecated parameters 'appContent', 'keyword' and 'keywords'

## 0.0.1

* Initial release of the sdk wrapper. Supports Banner, Interstitial and Rewarded ad formats.
