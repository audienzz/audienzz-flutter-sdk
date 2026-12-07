import 'dart:async';

import 'package:audienzz_sdk_flutter/src/ad_instance_manager.dart';
import 'package:audienzz_sdk_flutter/src/ads/implementation/remote_banner_ad.dart';
import 'package:audienzz_sdk_flutter/src/audienzz_diagnostics.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_error.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:audienzz_sdk_flutter/src/entities/slot_targeting.dart';
import 'package:audienzz_sdk_flutter/src/page/audienzz_page.dart';
import 'package:audienzz_sdk_flutter/src/remote_config/audienzz_remote_config.dart';
import 'package:audienzz_sdk_flutter/src/slot/slot_distance.dart';
import 'package:audienzz_sdk_flutter/src/widgets/ad_widget.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// A RemoteBanner that owns its own lifetime.
///
/// The publisher places it and does nothing else: no `load()`, no refresh
/// timer, no reload after a page impression or an app resume, no `dispose()`.
///
/// It must be built inside an [AudienzzPage]. That is not a convention — it is
/// how the banner learns which page instance owns it while it is being built,
/// rather than reading whichever page was reported last.
/// Publisher controls for a managed banner.
///
/// Attach one with [AudienzzBanner.controller]. Both controls are durable and
/// independent of geometry: a scroll, a page impression or a return to the
/// foreground will not undo either of them.
class AudienzzBannerController extends ChangeNotifier {
  _AudienzzBannerState? _state;

  void _attach(_AudienzzBannerState state) => _state = state;

  void _detach(_AudienzzBannerState state) {
    if (identical(_state, state)) {
      _state = null;
    }
  }

  /// Report a cover the SDK cannot infer — an `IgnorePointer` veil, a painted
  /// overlay, anything that hides the ad without appearing in the hit path.
  ///
  /// This is current state, not an event: pass `false` when the cover goes
  /// away. It is cleared automatically when the banner is disposed. Arbitrary
  /// overlays are **not** claimed to be detectable without it.
  Future<void> reportCover({required bool covered}) async =>
      _state?._reportCover(covered: covered);

  /// Durable publisher pause. Only [resumeAutoRefresh] clears it.
  Future<void> stopAutoRefresh() async => _state?._pause();

  /// Clears the pause set by [stopAutoRefresh].
  Future<void> resumeAutoRefresh() async => _state?._resume();

  /// Size of the creative currently delivered to this slot, in logical pixels,
  /// or `null` before the first creative arrives, after the slot releases its
  /// ad and once the banner is disposed. Listeners are notified on every
  /// change, including the reset to `null` and refreshes that serve a
  /// different size.
  AdSize? get adSize => _state?._deliveredSize;

  bool _disposed = false;

  void _sizeChanged() {
    // A notification deferred to the end of a frame can land after the owner
    // has disposed this controller (a parent disposes its controller while the
    // banner it holds is unmounting). A disposed notifier must not be notified.
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class AudienzzBanner extends StatefulWidget {
  const AudienzzBanner({
    required this.adConfigId,
    required this.slotKey,
    this.placeholderHeight = 250,
    this.slotTargeting,
    this.sizeToCreative = true,
    this.controller,
    this.onAdLoaded,
    this.onAdSizeChanged,
    this.onAdFailedToLoad,
    super.key,
  });

  /// Publisher controls for this slot: custom cover reporting and a durable
  /// pause. Optional — a banner needs none of it to work.
  final AudienzzBannerController? controller;

  /// Remote configuration id for this placement.
  final String adConfigId;

  /// Stable identity for this slot within its page. Required, because an
  /// [adConfigId] is not unique: the same placement legitimately appears twice
  /// on one page, and `(page instance, slotKey)` is what tells those two apart
  /// across rebuilds and list recycling.
  final String slotKey;

  /// Height reserved before the creative arrives. The reservation is the point:
  /// the slot must be laid out and sized *before* the viewport check runs, or
  /// lazy loading can never trigger. An integration that mounts its ad view
  /// only after `onAdLoaded` deadlocks for exactly this reason.
  ///
  /// Set it per placement to the size you expect (e.g. `50` for a top banner).
  /// Once a creative is delivered the slot adopts its height, unless
  /// [sizeToCreative] is `false`.
  final double placeholderHeight;

  /// Key-values for this slot only, e.g. `{'position': ['wideboard_3']}`,
  /// over the ad config's own `targeting`. See [SlotTargeting]. Read when the
  /// banner is created; changing it later does not rebuild the slot.
  final Map<String, List<String>>? slotTargeting;

  /// Whether the slot resizes to the delivered creative's height. Defaults to
  /// `true` for every banner, fixed-size and adaptive alike, including
  /// refreshes that deliver a different size.
  ///
  /// Pass `false` when your own wrapper owns the layout: the slot then keeps
  /// [placeholderHeight], and the delivered size is still reported through
  /// [onAdSizeChanged] and [AudienzzBannerController.adSize].
  final bool sizeToCreative;

  /// Called after a creative has been received, once the slot has adopted its
  /// size. Read the size with [onAdSizeChanged] or
  /// [AudienzzBannerController.adSize].
  final void Function(AudienzzBanner banner)? onAdLoaded;

  /// Called whenever the delivered creative's size changes: on the first
  /// delivery, on a refresh that serves a different size, and when iOS reports
  /// a later size update. Logical pixels. Fires before the matching
  /// [onAdLoaded].
  final void Function(AudienzzBanner banner, AdSize size)? onAdSizeChanged;
  final void Function(AudienzzBanner banner, AdError? error)? onAdFailedToLoad;

  @override
  State<AudienzzBanner> createState() => _AudienzzBannerState();
}

class _AudienzzBannerState extends State<AudienzzBanner> {
  RemoteBannerAd? _ad;

  /// Size of the creative currently on screen, from the platform.
  AdSize? _deliveredSize;

  /// Orders size lookups. Each delivery queries the platform asynchronously;
  /// a slow reply for an earlier delivery must not override a later one.
  int _sizeLookup = 0;

  /// The slot this state currently owns: page instance plus slot key.
  String? _ownedSlot;

  /// Identifies the current OWNER, not the slot.
  ///
  /// Callbacks used to compare the slot string, which a replacement for the
  /// same slot reuses — so a terminal callback from a retired delivery matched
  /// its successor.
  ///
  /// With ownership cleanup fixed, a retired owner is always deregistered and
  /// the instance manager drops its late events by id before any guard here
  /// runs, so no reachable sequence now distinguishes this from the slot
  /// string and a mutation back to it survives the suite. It is kept because
  /// identity is what the guard actually means: the slot string is reused by
  /// design, and any future path that retires an owner without deregistering
  /// it would silently reintroduce the defect.
  int _ownerGeneration = 0;
  bool _disposed = false;

  /// Requested publisher state, held by the SLOT rather than by whichever ad
  /// currently occupies it.
  ///
  /// The ad is created late — after the page activates — and recreated on
  /// replacement, so forwarding a control straight to `_ad` lost it whenever
  /// there was no ad yet, and a recreated ad came back unpaused and uncovered
  /// although the publisher had never resumed it.
  bool _coverRequested = false;
  bool _publisherStopped = false;

  // ── Distance-driven slot behaviour (ad config clearDistanceDp,
  //    refreshOnReturnMinSeconds / refreshOnReturnDistanceDp) ──────────────

  /// `null` when the ad config asks for none of it (the default): nothing is
  /// measured then.
  SlotDistanceSettings? _distanceSettings;
  SlotDistanceZones? _zones;

  /// Height the slot keeps after a clear, until the new ad delivers.
  double? _clearedHeight;

  /// The current ad has an outcome (a creative or a failure): there is
  /// something to clear. A slot that never requested is left alone.
  bool _hasLoadOutcome = false;

  /// Return distance 0: the slot is back and its refresh waits for a
  /// refresh-eligible [SlotDistanceSettings.returnDwell]. Stays armed through
  /// an ineligible moment (a slot coming back from above shows its top edge
  /// last) until the slot leaves the return distance.
  bool _returnArmed = false;
  Timer? _returnDwell;
  bool _lastEligible = false;

  Future<void> _reportCover({required bool covered}) async {
    _coverRequested = covered;
    _ad?.reportObscured(covered);
  }

  Future<void> _pause() async {
    _publisherStopped = true;
    await _ad?.pauseAutoRefresh();
  }

  Future<void> _resume() async {
    _publisherStopped = false;
    await _ad?.resumeAutoRefresh();
  }

  /// Re-applies the slot's standing intent to a newly created ad.
  ///
  /// The publisher stop travels with creation via `startPublisherPaused`, which
  /// is what gets it in place before an eager banner requests. It is ALSO
  /// re-sent here: that is what keeps subsequent refreshes blocked if the
  /// creation-time path is ever missed, and it costs one idempotent command.
  /// Dropping it left the stop lost entirely when the native wrappers
  /// discarded the flag.
  ///
  /// The cover is deliberately only on this path: a first prefetch is exempt
  /// from the host cover, and installing it at creation would quietly change
  /// that separate policy.
  void _applyRetainedIntent(RemoteBannerAd ad) {
    if (_coverRequested) {
      ad.reportObscured(true);
    }
    if (_publisherStopped) {
      unawaited(ad.pauseAutoRefresh());
    }
  }

  /// Adopts the platform-reported size of the current creative.
  ///
  /// Every delivered banner goes through here, not only adaptive ones: a
  /// multi-size placement (e.g. 300x250 + 320x50) otherwise stays at the
  /// reservation, cutting off a taller creative and leaving a gap under a
  /// shorter one. A zero or negative size is not a creative size (an inline
  /// adaptive descriptor reports zero before Google fills it) and is ignored.
  ///
  /// [source] is `load` for the lookup after a delivery and `push` for a size
  /// update the platform sends on its own (iOS); it only feeds diagnostics.
  void _adoptSize(AdSize size, {required String source}) {
    if (size.width <= 0 || size.height <= 0) {
      return;
    }
    final current = _deliveredSize;
    final changed = current == null ||
        current.width != size.width ||
        current.height != size.height;
    // One line per delivered creative, refreshes included, so a capture shows
    // what was served and what height the slot took.
    AudienzzDiagnostics.log('slot', 'size', {
      'slot': widget.slotKey,
      'config': widget.adConfigId,
      'size': '${size.width}x${size.height}',
      'source': source,
      'changed': changed,
      'slotHeight': widget.sizeToCreative
          ? size.height
          : widget.placeholderHeight.round(),
    });
    if (!changed) {
      return;
    }
    setState(() => _deliveredSize = size);
    widget.onAdSizeChanged?.call(widget, size);
    _notifySizeListeners(widget.controller);
  }

  /// Tells [controller]'s listeners that `adSize` changed.
  ///
  /// A size reset happens on lifecycle paths — a page releasing the slot
  /// inside `didChangeDependencies`, a rebuild replacing it, an unmount — that
  /// run while the framework is building. A wrapper that calls `setState` in
  /// its listener would throw there, so the notification is deferred to the
  /// end of the current frame. Outside a build (a platform callback) it is
  /// delivered at once.
  void _notifySizeListeners(AudienzzBannerController? controller) {
    if (controller == null) {
      return;
    }
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      controller._sizeChanged();
    } else {
      SchedulerBinding.instance
        ..addPostFrameCallback((_) => controller._sizeChanged())
        ..ensureVisualUpdate();
    }
  }

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    // Detached first, so a listener reads `adSize == null` from here on.
    if (_deliveredSize != null) {
      _notifySizeListeners(widget.controller);
    }
    _disposed = true;
    _disarmReturn();
    final ad = _ad;
    _ad = null;
    if (ad != null) {
      adInstanceManager.setSlotDistanceListener(ad, null);
    }
    // Unawaited on purpose: dispose cannot be async, and the ad's own teardown
    // retires the scheduler and cancels callbacks. Errors are swallowed rather
    // than thrown into the framework's disposal path.
    unawaited(ad?.dispose().catchError((_) {}));
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncWithPage();
  }

  @override
  void didUpdateWidget(AudienzzBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      // Attaching only in initState left a replaced controller inert while the
      // old one kept the reference, and dispose then detached a controller that
      // had never been attached. The retained intent belongs to the SLOT, so it
      // survives the swap and the new controller can clear it.
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
      // The old controller no longer sees this slot's size; the new one does.
      if (_deliveredSize != null) {
        _notifySizeListeners(oldWidget.controller);
        _notifySizeListeners(widget.controller);
      }
    }
    // Unconditionally: `_syncWithPage` is the single place that decides whether
    // this rebuild is a genuinely different slot. Pre-filtering here would put
    // that decision in two places and let them drift.
    _syncWithPage();
  }

  void _syncWithPage() {
    final scope = AudienzzPageScope.maybeOf(context);
    if (scope == null) {
      assert(() {
        debugPrint(
          '[Audienzz] AudienzzBanner(slotKey: "${widget.slotKey}") is not '
          'inside an AudienzzPage. Without a page it cannot be released when '
          'the reader navigates away, and it will keep refreshing on a screen '
          'nobody is looking at. Wrap the route in AudienzzPage(name: …).',
        );
        return true;
      }());
      return;
    }
    if (!scope.isActive) {
      AudienzzDiagnostics.log('slot', 'hold', {
        'slot': widget.slotKey,
        'config': widget.adConfigId,
        'page': scope.page.id,
        'reason': 'pageNotActive',
      });
      // A pre-built, unfocused tab must not buy an ad, and an ad created before
      // its page is reported would be swept as belonging to the previous page.
      //
      // Withdrawing focus must also stop a banner that already exists. Merely
      // declining to create one left the previous ad mounted and reporting
      // itself visible, refreshing on a page the host had said was no longer in
      // front — and nothing was coming to release it, because no successor page
      // had been reported. Retire the owner; the slot keeps its reservation and
      // its standing publisher intent, and reactivation builds a fresh one.
      _retireCurrentAd();
      return;
    }
    // Identity, not decoration. Changing any part is a genuinely different slot
    // and must replace the owner; everything else — a parent rebuild, a changed
    // placeholder height, a new callback closure — reuses it and requests
    // nothing.
    //
    // The page part is defence-in-depth: today a page change necessarily
    // rebuilds this subtree with a fresh state, so no reachable sequence hands
    // one mounted banner a different page, and a mutation that drops it
    // survives the suite. It is kept because a custom router that swaps the
    // scope in place would otherwise keep serving the old page's slot.
    final slot = '${scope.page.id}:${widget.slotKey}:${widget.adConfigId}';
    if (slot == _ownedSlot) {
      return;
    }
    _retireCurrentAd();
    _ownedSlot = slot;
    _createAd();
  }

  /// Disposes the ad this slot owns, if any, without touching the slot's
  /// standing publisher intent.
  void _retireCurrentAd() {
    final previous = _ad;
    if (previous == null) {
      return;
    }
    _ad = null;
    adInstanceManager.setSlotDistanceListener(previous, null);
    _disarmReturn();
    final hadSize = _deliveredSize != null;
    _deliveredSize = null;
    _sizeLookup++;
    if (hadSize) {
      AudienzzDiagnostics.log('slot', 'sizeReset', {
        'slot': widget.slotKey,
        'config': widget.adConfigId,
        'slotHeight': widget.placeholderHeight.round(),
      });
      _notifySizeListeners(widget.controller);
    }
    _ownedSlot = null;
    AudienzzDiagnostics.log('slot', 'retire', {
      'slot': widget.slotKey,
      'config': widget.adConfigId,
    });
    // Report the hold explicitly before disposing. Relying on AdWidget's own
    // dispose to send it is a race: `dispose()` deregisters the ad first, and
    // AdWidget then has no id to report against, so the last verdict native saw
    // stayed `visible` on a page the host had just withdrawn.
    unawaited(
      adInstanceManager
          .setBannerViewportVisible(previous, visible: false)
          .catchError((_) {}),
    );
    unawaited(previous.dispose().catchError((_) {}));
    if (mounted) {
      setState(() {});
    }
  }

  void _createAd({bool continuesSlot = false}) {
    _ownerGeneration++;
    final owner = _ownerGeneration;
    _hasLoadOutcome = false;
    final scope = AudienzzPageScope.maybeOf(context);
    // The ownership question, answered at birth: which page this slot belongs
    // to. A slot whose page is not the one the reader is on is the shape of
    // every "my banner never loads" report.
    AudienzzDiagnostics.log('slot', 'create', {
      'slot': widget.slotKey,
      'config': widget.adConfigId,
      'page': scope?.page.id,
      'paused': _publisherStopped,
      'gen': owner,
      if (continuesSlot) 'continues': true,
    });
    final ad = RemoteBannerAd(
      configId: widget.adConfigId,
      slotTargeting: widget.slotTargeting,
      // Lazy loading and the margin come from the ad config, else the SDK
      // defaults (lazy, 200). The sized placeholder is what makes lazy safe.
      // Explicit, not inherited. A banner created on a retained-but-unfocused
      // screen would otherwise capture the foreground page.
      pageKey: scope?.page.id,
      // Carried into creation rather than applied afterwards: an eager banner
      // starts its request while the plugin is still handling the load call,
      // so a stop replayed after `load()` arrived too late for a slot the
      // publisher had already stopped.
      startPublisherPaused: _publisherStopped,
      onAdSizeChanged: (ad, size) {
        if (_disposed || _ownerGeneration != owner || !identical(_ad, ad)) {
          return;
        }
        // A pushed size is newer than any lookup still in flight.
        _sizeLookup++;
        _adoptSize(size, source: 'push');
      },
      onAdLoaded: (loadedAd) async {
        // A response can arrive after this state was disposed, or after the
        // slot was replaced. Neither may touch the replacement.
        if (_disposed || _ownerGeneration != owner) {
          return;
        }
        // Read the delivered size on EVERY load, refreshes included: a
        // multi-size placement can serve a different size each time, and
        // Android reports it only through this lookup. Reject a retired
        // owner's reply, and a reply overtaken by a later delivery or push.
        final lookup = ++_sizeLookup;
        AdSize? size;
        try {
          size = await loadedAd.getPlatformAdSize();
        } on Object catch (_) {
          // Keep the current height if the lookup fails; the ad still loaded.
        }
        if (_disposed ||
            _ownerGeneration != owner ||
            !identical(_ad, loadedAd)) {
          return;
        }
        if (size != null && lookup == _sizeLookup) {
          _adoptSize(size, source: 'load');
        }
        _hasLoadOutcome = true;
        // A new creative: its own first approach is not a return.
        _zones?.onCreativeLoaded();
        if (_clearedHeight != null) {
          setState(() => _clearedHeight = null);
        }
        widget.onAdLoaded?.call(widget);
      },
      onAdFailedToLoad: (failed, error) {
        if (_disposed || _ownerGeneration != owner) {
          return;
        }
        // Two different failures arrive here and they are NOT the same thing.
        //
        // A setup failure — no remote configuration for this placement,
        // initialization still in flight — happens before native registers
        // anything. There is no owner to keep and nothing to dispose, so the
        // slot is released and an ordinary rebuild can try again. That is the
        // case the recovery was written for: RemoteBannerAd reports it here and
        // returns normally rather than failing the Future.
        //
        // An ordinary delivery failure — a Google no-fill, a transport error —
        // happens to a REGISTERED owner that still holds its native scheduler
        // and, on a failed refresh, its displayed creative. Releasing the slot
        // there abandoned that owner in the instance manager (nothing disposed
        // it, so a rebuild registered a second one alongside it) and turned
        // every parent rebuild into an unbounded first-load retry outside the
        // scheduler's own policy.
        final registered = adInstanceManager.adIdFor(failed) != null;
        if (registered) {
          _hasLoadOutcome = true;
        }
        if (!registered) {
          setState(() {
            _ad = null;
            _ownedSlot = null;
          });
        }
        widget.onAdFailedToLoad?.call(widget, error);
      },
    );
    adInstanceManager.bindRequestSlot(ad, this);
    if (continuesSlot) {
      adInstanceManager.markContinuesSlot(ad);
    }
    _ad = ad;
    _watchSlotDistance(ad, owner);
    unawaited(
      ad
          .load()
          // Standing intent is applied only once the ad is REGISTERED: both
          // controls are keyed by the native ad id, so applying them before
          // `load` has allocated one silently does nothing.
          .then((_) {
        if (!_disposed && _ownerGeneration == owner) {
          _applyRetainedIntent(ad);
        }
      }).catchError((Object error) {
        // A setup failure — no remote configuration for this placement yet,
        // initialization still in flight — leaves the ad unregistered. Mounting
        // AdWidget for it throws "AdWidget requires Ad.load to be called", which
        // takes down the whole screen. Drop the owner instead, keep the
        // reservation, and let the slot be retried.
        if (_disposed || _ownerGeneration != owner) {
          return;
        }
        setState(() {
          _ad = null;
          // Cleared so an ordinary rebuild once configuration arrives builds
          // the slot again rather than treating it as already owned.
          _ownedSlot = null;
        });
      }),
    );
    if (mounted) {
      setState(() {});
    }
  }

  /// Starts measuring [ad]'s distance when its ad config asks for clearing or
  /// refresh on return. The settings are read per ad, so a config update
  /// applies from the slot's next ad.
  void _watchSlotDistance(RemoteBannerAd ad, int owner) {
    final config =
        AudienzzRemoteConfig.instance.remoteConfigFor(widget.adConfigId);
    final settings = config == null
        ? null
        : SlotDistanceSettings.resolve(
            config,
            slot: widget.slotKey,
            lazyLoad: ad.isLazyLoad,
          );
    _distanceSettings = settings;
    if (settings == null) {
      _zones = null;
      return;
    }
    _zones = SlotDistanceZones(
      returnDistance: settings.returnDistance,
      clearDistance: settings.clearDistance,
    );
    adInstanceManager.setSlotDistanceListener(
      ad,
      (distance, {required eligible}) {
        if (_disposed || _ownerGeneration != owner || !identical(_ad, ad)) {
          return;
        }
        _onSlotDistance(ad, distance, eligible: eligible);
      },
    );
  }

  void _onSlotDistance(
    RemoteBannerAd ad,
    double? distance, {
    required bool eligible,
  }) {
    final settings = _distanceSettings;
    final zones = _zones;
    if (settings == null || zones == null) {
      return;
    }
    _lastEligible = eligible;
    for (final edge in zones.onDistance(distance)) {
      switch (edge) {
        case SlotDistanceEdge.exceededClear:
          if (!_canClear) {
            // Nothing to clear yet, or the page owns the slot: look again.
            zones.rearmClear();
            continue;
          }
          _clearSlot(distance);
          // The slot has a new ad and fresh zones; this sample is spent.
          return;
        case SlotDistanceEdge.returned:
          final minSeconds = settings.refreshOnReturnMinSeconds;
          if (minSeconds == null) {
            continue;
          }
          if ((settings.returnDistance ?? 0) > 0) {
            // Back within the return distance: refresh where it came back.
            unawaited(
              adInstanceManager
                  .refreshBannerOnReturn(ad, minSeconds: minSeconds)
                  .catchError((_) {}),
            );
          } else {
            // "Back in view": only after a refresh-eligible dwell, so a slot
            // that was only scrolled past does not spend a request.
            _returnArmed = true;
          }
        case SlotDistanceEdge.leftReturn:
          _disarmReturn();
      }
    }
    if (_returnArmed) {
      if (eligible) {
        _startReturnDwell(ad);
      } else {
        _returnDwell?.cancel();
        _returnDwell = null;
      }
    }
  }

  bool get _canClear =>
      _hasLoadOutcome &&
      mounted &&
      (AudienzzPageScope.maybeOf(context)?.isActive ?? true);

  void _startReturnDwell(RemoteBannerAd ad) {
    if (_returnDwell != null) {
      return;
    }
    _returnDwell = Timer(SlotDistanceSettings.returnDwell, () {
      _returnDwell = null;
      final minSeconds = _distanceSettings?.refreshOnReturnMinSeconds;
      if (_disposed ||
          !identical(_ad, ad) ||
          !_returnArmed ||
          minSeconds == null) {
        return;
      }
      // Still armed when it ends ineligible: the next eligible edge
      // restarts it.
      if (!_lastEligible) {
        return;
      }
      _returnArmed = false;
      unawaited(
        adInstanceManager
            .refreshBannerOnReturn(ad, minSeconds: minSeconds)
            .catchError((_) {}),
      );
    });
  }

  void _disarmReturn() {
    _returnArmed = false;
    _returnDwell?.cancel();
    _returnDwell = null;
  }

  /// Destroys the slot's ad (its OMID session ends with it) and builds an
  /// unloaded one in its place: same request slot, so `au_slot` and
  /// `hb_refresh_count` continue, and its first auction is reported as a
  /// reload. It is lazy, so it requests nothing until it is back within the
  /// prefetch distance. The slot keeps its height meanwhile.
  void _clearSlot(double? distance) {
    final slot = _ownedSlot;
    if (slot == null) {
      return;
    }
    AudienzzDiagnostics.log('slot', 'clear', {
      'slot': widget.slotKey,
      'config': widget.adConfigId,
      'distance': distance?.round(),
    });
    if (widget.sizeToCreative) {
      _clearedHeight = _deliveredSize?.height.toDouble() ?? _clearedHeight;
    }
    _retireCurrentAd();
    _ownedSlot = slot;
    _createAd(continuesSlot: true);
  }

  @override
  Widget build(BuildContext context) {
    final ad = _ad;
    // Reserve space before the first request so the lazy viewport check can run.
    // Once a creative is delivered the slot adopts its height (fixed and
    // adaptive alike), unless the publisher opted out with
    // `sizeToCreative: false`.
    // `adIdFor` is null until native has registered the ad. AdWidget asserts on
    // that and throws into the widget tree, so the reservation is shown alone
    // until registration succeeds.
    final registered = ad != null && adInstanceManager.adIdFor(ad) != null;
    final delivered =
        widget.sizeToCreative ? _deliveredSize?.height.toDouble() : null;
    return SizedBox(
      width: double.infinity,
      height: delivered ?? _clearedHeight ?? widget.placeholderHeight,
      child: registered ? AdWidget(ad: ad) : null,
    );
  }
}
