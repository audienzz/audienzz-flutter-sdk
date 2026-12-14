# Ad sizes per slot: size mapping and fit filter

> Flutter: the plugin applies this in Dart with the **window** as the slot, when the `RemoteBannerAd` is created (see "The space" below).

Remote-config banners can request different sizes depending on the space a slot has. Two optional
blocks in the ad config's `config` control this. Both are backend-only (no app API), off unless the
block is present, and can be used together or alone.

```json
"config": {
  "adType": "banner",
  "sizeMapping": [
    { "minWidthDp": 970, "minHeightDp": 600, "googleAdSizes": ["970x250", "800x250", "728x90"], "prebidAdSizes": ["970x250", "800x250", "728x90"] },
    { "minWidthDp": 728, "googleAdSizes": ["800x250", "728x90"], "prebidAdSizes": ["800x250", "728x90"] },
    { "minWidthDp": 0, "googleAdSizes": ["320x50", "300x250"], "prebidAdSizes": ["320x50", "300x250"] }
  ],
  "fitFilter": { "maxHeightRatio": 0.35, "minWidthRatio": 0.5 }
}
```

All values are in dp (iOS points).

## The space

- **Slot width.** The width the slot is laid out with. Before it has one, the window width.
  - iOS: the container's width.
  - Android: the banner view's width, else its parent's.
  - React Native: the width React Native gave the slot.
  - Flutter: always the window width, because the ad is built before its widget is laid out. A slot
    with side padding counts as full width.
- **Window height.** The height of the window the app draws in. Split view, multi-window and Stage
  Manager are included.

## Size mapping (`sizeMapping`)

1. The SDK sorts the rules by `minWidthDp`, widest first, whatever order they arrive in.
2. The first rule wins if the slot is at least `minWidthDp` wide and, when `minHeightDp` is set, the
   window is at least `minHeightDp` tall.
3. The winning rule's `googleAdSizes` and `prebidAdSizes` replace `gamConfig.adSizes` and
   `prebidConfig.adSizes`.
   - An empty or missing `prebidAdSizes` means the slot runs without Prebid for that rule (GAM only).
   - An empty or missing `googleAdSizes` means **nothing is requested** for that rule. Use this to
     switch a slot off at a breakpoint.
4. If no rule matches, the top-level lists are used.

The SDK reads the block leniently. A rule is dropped (never the whole config) if:
- `minWidthDp` is not a whole number ≥ 0;
- `minHeightDp` is present but not a whole number > 0 (`null` counts as absent);
- neither list holds a valid size.

A size that is not `"WxH"` with both numbers > 0 is dropped from its list.

## Fit filter (`fitFilter`)

The fit filter runs after the size mapping, on the GAM and Prebid lists separately.

1. A size is kept if it is no wider than the slot and, with `maxHeightRatio` (0–1], no taller than
   that share of the window height.
2. With `minWidthRatio` [0–1), sizes narrower than that share of the slot width are dropped. This only
   happens if at least one size remains, so a 320x50 is not requested on a tablet while a wider size
   fits, but it stays when it is the only one that does.

A ratio that is missing, out of range or not a number switches only that one check off.

## What the SDK does with the result

- The Prebid primary size is the largest remaining Prebid size. The placeholder height comes from the
  remaining GAM sizes.
- **No GAM size left: no request.** A banner shown before (for example before a rotation) is
  removed, and the app gets one failure:
  - iOS: `bannerView(_:didFailToReceiveAdWithError:)` with domain `com.audienzz.sdk`, code
    `1001` (`AURemoteConfigBannerView.noFittingSizeErrorCode`).
  - Android: `AdListener.onAdFailedToLoad` with domain `com.audienzz.sdk`, code `1001`
    (`AudienzzRemoteBannerView.NO_FITTING_SIZE_ERROR_CODE`).
  - React Native: `onAdFailedToLoad` with `code: 1001`, and the slot collapses.
  - Flutter: `onAdFailedToLoad` with `AdError(code: 1001)`.

  The failure is reported once per no-fit state. Collapse the slot when you get it. While nothing
  fits, the SDK keeps watching the slot: once it is resized (rotation, split view, a host that
  resizes it) and a size fits, the banner is built and loads, with no call from the app. A resize
  after which still nothing fits reports nothing new. Flutter: see below.
- **Re-checked before every Google request**, the first lazy load and every refresh. If the window
  changed (rotation, split view) or the slot got a new width, and that changes the matched rule or the
  sizes, the banner is rebuilt for the new space instead of requesting. That one Prebid auction is
  discarded. A banner without refresh only picks up a rotation when the app loads it again.
  A slot that has taken the shown ad's width (a host that sizes the slot to its ad) is not read as a
  narrower slot: the window's width is used instead.
  - Flutter: the sizes are fixed when the `RemoteBannerAd` is created. A new space needs a new ad,
    also after a `1001`.
- Fluid (`gamConfig.includeFluid`) is not affected. A fluid ad's height is only known after it renders.
- With adaptive banners on, the filter applies to the fixed reservation sizes. If none is left,
  nothing is requested.
- Gallery ads and the anchor banner use the same banner, so the same rules apply to them.

## Key-values

| Key | Value | Sent when |
|---|---|---|
| `au_bp` | Slot width, rounded down to 10 (`390`, `780`, `1180`) | The fit filter or the size mapping is on |
| `au_sm` | `minWidthDp` of the matched rule (`0`, `728`, `970`) | A size-mapping rule matched |

Both go to GAM (custom targeting) and Prebid (`app.content.keywords`).

Both keys belong to the SDK. A value under these names from the ad config's `targeting` or from the
app (slot targeting, global targeting, the app's own request) is never sent to GAM. It is not sent to
Prebid either while either block is on.

Create both keys in Ad Manager, as reportable, before you switch either block on.
