import 'dart:async';
import 'dart:convert';

import 'package:audienzz_sdk_flutter/src/ad_instance_manager.dart';
import 'package:audienzz_sdk_flutter/src/audienzz_diagnostics.dart';
import 'package:audienzz_sdk_flutter/src/constants/constants.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_error.dart';
import 'package:audienzz_sdk_flutter/src/entities/slot_targeting.dart';
import 'package:audienzz_sdk_flutter/src/page/audienzz_page.dart';
import 'package:audienzz_sdk_flutter/src/remote_config/audienzz_remote_config.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The screen edge an [AudienzzAnchorBanner] docks to.
enum AnchorPosition { bottom, top }

/// The control on the anchor's edge.
enum AnchorControlStyle {
  /// No control: the anchor stays until its page is left.
  none,

  /// A tab that collapses the ad to a slim bar and expands it again.
  collapse,

  /// A tab with × that removes the anchor for the rest of the app session.
  close,
}

/// A color in light and dark mode, as `#RRGGBB` or `#AARRGGBB`. A missing mode
/// falls back to the other one.
class AnchorColor {
  const AnchorColor({this.light, this.dark});

  final String? light;
  final String? dark;

  Map<String, String> toMap() => {
        if (light != null) 'light': light!,
        if (dark != null) 'dark': dark!,
      };
}

/// Colors of the anchor's bar and tab. Unset colors come from the backend's
/// anchor config, else the system colors.
class AnchorColors {
  const AnchorColors({this.background, this.hairline, this.tab, this.icon});

  final AnchorColor? background;
  final AnchorColor? hairline;
  final AnchorColor? tab;
  final AnchorColor? icon;

  Map<String, Map<String, String>> toMap() => {
        if (background != null) 'background': background!.toMap(),
        if (hairline != null) 'hairline': hairline!.toMap(),
        if (tab != null) 'tab': tab!.toMap(),
        if (icon != null) 'icon': icon!.toMap(),
      };
}

/// Collapses and expands an [AudienzzAnchorBanner] from code.
class AudienzzAnchorController {
  _AudienzzAnchorBannerState? _state;

  /// Collapse (`true`) or expand (`false`) the anchor, as its tab does.
  Future<void> setCollapsed(bool collapsed) async =>
      _state?._setCollapsed(collapsed);
}

/// An ad docked to the bottom (or top) of the screen, above the app's content,
/// like a tab bar.
///
/// Put it anywhere in the screen that should show the anchor; it takes no
/// space in your layout. While it is in the tree and its page is the current
/// one, the native SDK docks the anchor to the window and makes room for it:
///
/// - **iOS**: the safe area grows by the anchor's height, so
///   `MediaQuery.padding` (and `SafeArea`, `Scaffold`) keep content above it.
/// - **Android**: the Flutter view shrinks by the anchor's height.
///
/// It belongs to the page around it (`AudienzzPage`, else [pageKey], else the
/// page reported last): reporting another page removes it, and when its page
/// comes back it docks again with a fresh ad. Removing the widget removes it.
///
/// With [inline], the anchor is a normal full-width widget where you put it
/// instead, e.g. right above a custom bottom navigation bar: it takes space in
/// your layout (0 until the first ad) and does not touch the safe area.
///
/// Nothing shows before the first ad arrives, and nothing at all without a
/// fill.
///
/// Settings left `null` come from the ad config's backend `anchorConfig`.
///
/// ```dart
/// AudienzzAnchorBanner(
///   adConfigId: '123',
///   controlStyle: AnchorControlStyle.collapse,
///   colors: AnchorColors(
///     background: AnchorColor(light: '#F2F2F7', dark: '#1C1C1E'),
///   ),
/// )
/// ```
class AudienzzAnchorBanner extends StatefulWidget {
  const AudienzzAnchorBanner({
    required this.adConfigId,
    super.key,
    this.position,
    this.controlStyle,
    this.collapsible,
    this.collapsibleMaxPerSession,
    this.collapsibleMinIntervalSeconds,
    this.closeDuration,
    this.showAfterScrollPoints,
    this.showAfterSeconds,
    this.scrollController,
    this.colors,
    this.pageKey,
    this.slotTargeting,
    this.controller,
    this.onAdLoaded,
    this.onAdFailedToLoad,
    this.onAdClicked,
    this.onAdOpened,
    this.onAdClosed,
    this.onAdImpression,
    this.onAdSizeChanged,
    this.onCollapseChanged,
    this.onClose,
    this.inline = false,
    this.onInlineHeightChanged,
  });

  final String adConfigId;
  final AnchorPosition? position;
  final AnchorControlStyle? controlStyle;

  /// Ask Google for a collapsible banner (Google demand only): it opens
  /// expanded over the content, then collapses to the anchored size. Google
  /// draws its own collapse button, so the [AnchorControlStyle.collapse] tab
  /// is not shown.
  final bool? collapsible;

  /// Frequency cap for [collapsible]: at most this many expanded collapsible
  /// ads per ad config and app session; after that the anchor loads as a
  /// normal anchor (with the [AnchorControlStyle.collapse] tab, if set). Only a
  /// collapsible ad that actually filled counts. `0` = no cap; `null` = backend
  /// `anchorConfig.collapsibleMaxPerSession`, else no cap. Counted in memory
  /// only, so the count starts over with the next app launch.
  final int? collapsibleMaxPerSession;

  /// Minimum seconds between two expanded collapsible ads of this ad config;
  /// until then the anchor loads as a normal anchor. `0` = no minimum; `null` =
  /// backend `anchorConfig.collapsibleMinIntervalSeconds`, else none.
  final int? collapsibleMinIntervalSeconds;

  /// How long a close by the reader ([AnchorControlStyle.close]) lasts:
  /// `'session'` (until the app restarts), `'page'` (until another page is
  /// reported), or a duration such as `'30m'`, `'24h'`, `'7d'` (survives app
  /// restarts). `null` = backend `anchorConfig.closeDuration`, else session.
  final String? closeDuration;

  /// Dock the anchor only after the reader scrolled this many logical pixels
  /// (from where the scroll position was when the anchor's page became
  /// current). Flutter draws its own scrolling, so the native SDK cannot see
  /// it: this widget watches [scrollController], else the nearest enclosing
  /// `Scrollable`, and docks the native anchor once the distance is reached.
  /// Without either, it docks at once. `null` = backend
  /// `anchorConfig.showAfterScrollPoints`, else none.
  final double? showAfterScrollPoints;

  /// Dock the anchor only this many seconds after its page became current.
  /// With [showAfterScrollPoints] too, whichever comes first. `null` = backend
  /// `anchorConfig.showAfterSeconds`, else none.
  final double? showAfterSeconds;

  /// The scroll view to watch for [showAfterScrollPoints], when the anchor is
  /// not inside it (e.g. a sibling of the `ListView` in a `Stack`/`Scaffold`).
  final ScrollController? scrollController;
  final AnchorColors? colors;

  /// The page the anchor belongs to, when it is not inside an `AudienzzPage`.
  final String? pageKey;

  /// Key-values for this anchor only, e.g. `{'position': ['anchor_bottom']}`,
  /// as on `BannerAd`. See [SlotTargeting]. The ad config's own `targeting`
  /// stays, and a key set here wins over it. A change applies from the
  /// anchor's next auction; the anchor is not docked again.
  final Map<String, List<String>>? slotTargeting;
  final AudienzzAnchorController? controller;

  /// The ad's size, when known.
  final void Function(Size? size)? onAdLoaded;
  final void Function(AdError error)? onAdFailedToLoad;
  final VoidCallback? onAdClicked;
  final VoidCallback? onAdOpened;
  final VoidCallback? onAdClosed;
  final VoidCallback? onAdImpression;
  final void Function(Size size)? onAdSizeChanged;
  final void Function(bool collapsed)? onCollapseChanged;

  /// The reader closed the anchor (control style [AnchorControlStyle.close]).
  final VoidCallback? onClose;

  /// Inline mode: the anchor sits where this widget is, full width, and takes
  /// space in the layout (0 until the first ad, then the ad plus the tab)
  /// instead of docking to the screen edge. Use it to place the anchor above
  /// your own bottom navigation. On Android the widget is 1 logical pixel high
  /// (transparent) until the first ad: a platform view needs a size to be
  /// created. Default `false` (docked).
  final bool inline;

  /// Inline mode: the anchor's height whenever it changes (0 while empty).
  final void Function(double height)? onInlineHeightChanged;

  @override
  State<AudienzzAnchorBanner> createState() => _AudienzzAnchorBannerState();
}

class _AudienzzAnchorBannerState extends State<AudienzzAnchorBanner> {
  late final int _anchorId = adInstanceManager.registerAnchor(_onEvent);

  /// The page this anchor belongs to, fixed once known. `null` when the app
  /// never reports pages; such an anchor stays docked while in the tree.
  String? _page;
  bool _pageResolved = false;
  bool _attached = false;

  /// Inline mode: the anchor's height as native reports it.
  double _inlineHeight = 0;

  /// Waiting for the scroll trigger, which Dart drives (see
  /// [AudienzzAnchorBanner.showAfterScrollPoints]).
  bool _waiting = false;
  Listenable? _scrollSource;
  double? _scrollStart;
  Timer? _delay;

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this;
    adInstanceManager.pageEpoch.addListener(_onPageEpochChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_pageResolved) {
      return;
    }
    _pageResolved = true;
    _page = widget.pageKey ??
        AudienzzPageScope.maybeOf(context)?.page.id ??
        adInstanceManager.currentPage;
    _sync();
  }

  @override
  void didUpdateWidget(AudienzzAnchorBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      if (identical(oldWidget.controller?._state, this)) {
        oldWidget.controller?._state = null;
      }
      widget.controller?._state = this;
    }
    final changed = oldWidget.adConfigId != widget.adConfigId ||
        oldWidget.position != widget.position ||
        oldWidget.controlStyle != widget.controlStyle ||
        oldWidget.collapsible != widget.collapsible ||
        oldWidget.collapsibleMaxPerSession != widget.collapsibleMaxPerSession ||
        oldWidget.collapsibleMinIntervalSeconds !=
            widget.collapsibleMinIntervalSeconds ||
        oldWidget.closeDuration != widget.closeDuration ||
        oldWidget.inline != widget.inline ||
        !_sameColors(oldWidget.colors, widget.colors);
    if (changed && _attached) {
      // Native docks a new anchor with the new settings.
      _attach();
    } else if (_attached &&
        !_sameTargeting(oldWidget.slotTargeting, widget.slotTargeting)) {
      unawaited(
        _invoke('setAnchorSlotTargeting', {
          'anchorId': _anchorId,
          'slotTargeting': SlotTargeting.normalize(widget.slotTargeting),
        }),
      );
    }
  }

  @override
  void dispose() {
    _cancelTrigger();
    adInstanceManager.pageEpoch.removeListener(_onPageEpochChanged);
    if (identical(widget.controller?._state, this)) {
      widget.controller?._state = null;
    }
    _detach();
    adInstanceManager.unregisterAnchor(_anchorId);
    super.dispose();
  }

  /// Docked while its page is the current one. A repeat report of its own page
  /// keeps it docked: native refreshes the ad in place.
  bool get _isPageActive {
    final page = _page;
    if (page == null) {
      return true;
    }
    final current =
        adInstanceManager.currentPage ?? adInstanceManager.lastReportedPage;
    return current == null || current == page;
  }

  void _onPageEpochChanged() {
    if (!mounted) {
      return;
    }
    final page = _page;
    if (page == null) {
      return;
    }
    // The native echo of a page report: its page is current again, or not.
    final active = adInstanceManager.lastReportedPage == page;
    if (active && !_attached && !_waiting) {
      _show();
    } else if (!active) {
      _cancelTrigger();
      if (_attached) {
        _detach();
      }
    }
  }

  void _sync() {
    if (_isPageActive && !_attached && !_waiting) {
      _show();
    } else if (!_isPageActive) {
      _cancelTrigger();
      if (_attached) {
        _detach();
      }
    }
  }

  num? _backend(String key) {
    final value = AudienzzRemoteConfig.instance
        .remoteConfigFor(widget.adConfigId)
        ?.anchorConfig?[key];
    return value is num ? value : null;
  }

  /// The scroll distance Dart has to watch: the app's value, else the
  /// backend's.
  double get _scrollTrigger =>
      (widget.showAfterScrollPoints ?? _backend('showAfterScrollPoints') ?? 0)
          .toDouble();

  /// Docks now, or waits for the scroll trigger first. Native cannot see
  /// Flutter's scrolling, so Dart waits and docks when the distance is reached
  /// (or, with [AudienzzAnchorBanner.showAfterSeconds], after the delay).
  void _show() {
    final distance = _scrollTrigger;
    final source = widget.scrollController ??
        (mounted ? Scrollable.maybeOf(context)?.position : null);
    if (distance <= 0 || source == null) {
      if (distance > 0) {
        AudienzzDiagnostics.log('anchor', 'noScrollable', {
          'config': widget.adConfigId,
        });
      }
      _attach();
      return;
    }
    _waiting = true;
    _scrollSource = source;
    _scrollStart = _offset(source);
    source.addListener(_onScroll);
    final seconds =
        (widget.showAfterSeconds ?? _backend('showAfterSeconds') ?? 0)
            .toDouble();
    if (seconds > 0) {
      _delay = Timer(
        Duration(milliseconds: (seconds * 1000).round()),
        _fireTrigger,
      );
    }
  }

  static double? _offset(Listenable source) {
    if (source is ScrollPosition) {
      return source.hasPixels ? source.pixels : null;
    }
    if (source is ScrollController && source.hasClients) {
      final position = source.positions.first;
      return position.hasPixels ? position.pixels : null;
    }
    return null;
  }

  void _onScroll() {
    final source = _scrollSource;
    if (source == null) {
      return;
    }
    final offset = _offset(source);
    if (offset == null) {
      return;
    }
    final start = _scrollStart ??= offset;
    if ((offset - start).abs() >= _scrollTrigger) {
      _fireTrigger();
    }
  }

  void _fireTrigger() {
    if (!_waiting || !mounted) {
      return;
    }
    _cancelTrigger();
    _attach(triggeredByDart: true);
  }

  void _cancelTrigger() {
    _waiting = false;
    _scrollSource?.removeListener(_onScroll);
    _scrollSource = null;
    _scrollStart = null;
    _delay?.cancel();
    _delay = null;
  }

  /// [triggeredByDart]: Dart already waited for the show condition, so native
  /// gets both triggers as `0` (shows at once, ignores the backend's).
  void _attach({bool triggeredByDart = false}) {
    final config =
        AudienzzRemoteConfig.instance.remoteConfigFor(widget.adConfigId);
    if (config == null) {
      AudienzzDiagnostics.log('anchor', 'noConfig', {
        'config': widget.adConfigId,
      });
      widget.onAdFailedToLoad?.call(
        AdError(
          code: -1,
          message: 'No ad config ${widget.adConfigId}: initialize the SDK with '
              'its publisher before showing the anchor.',
        ),
      );
      return;
    }
    _attached = true;
    _inlineHeight = 0;
    _rebuildInline();
    final colors = widget.colors?.toMap();
    final slotTargeting = SlotTargeting.normalize(widget.slotTargeting);
    unawaited(
      _invoke('attachAnchor', {
        'anchorId': _anchorId,
        'adConfigId': widget.adConfigId,
        'adConfig': jsonEncode(config.toJson()),
        if (_page != null) 'pageKey': _page,
        if (widget.inline) 'inline': true,
        if (widget.position != null) 'position': widget.position!.name,
        if (widget.controlStyle != null) 'control': widget.controlStyle!.name,
        if (widget.collapsible != null) 'collapsible': widget.collapsible,
        if (widget.collapsibleMaxPerSession != null)
          'collapsibleMaxPerSession': widget.collapsibleMaxPerSession,
        if (widget.collapsibleMinIntervalSeconds != null)
          'collapsibleMinIntervalSeconds': widget.collapsibleMinIntervalSeconds,
        if (widget.closeDuration != null) 'closeDuration': widget.closeDuration,
        if (triggeredByDart) ...{
          'showAfterScrollPoints': 0.0,
          'showAfterSeconds': 0.0,
        } else ...{
          // Native cannot see Flutter's scrolling; a scroll trigger reaching
          // native (backend value with no Scrollable found) must not wait.
          if (_scrollTrigger > 0) 'showAfterScrollPoints': 0.0,
          if (widget.showAfterSeconds != null)
            'showAfterSeconds': widget.showAfterSeconds,
        },
        if (colors != null && colors.isNotEmpty) 'colors': colors,
        if (slotTargeting.isNotEmpty) 'slotTargeting': slotTargeting,
      }),
    );
  }

  void _detach() {
    if (!_attached) {
      return;
    }
    _attached = false;
    _inlineHeight = 0;
    _rebuildInline();
    unawaited(_invoke('detachAnchor', {'anchorId': _anchorId}));
  }

  /// Inline, [_attached] decides whether the platform view is in the tree.
  /// From inside a build (first dependencies, a widget update) the coming
  /// build reads it anyway.
  void _rebuildInline() {
    if (!mounted || !widget.inline) {
      return;
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {});
        }
      });
    } else {
      setState(() {});
    }
  }

  Future<void> _setCollapsed(bool collapsed) async {
    if (!_attached) {
      return;
    }
    await _invoke('setAnchorCollapsed', {
      'anchorId': _anchorId,
      'collapsed': collapsed,
    });
  }

  Future<void> _invoke(String method, Map<String, Object?> args) async {
    try {
      await adInstanceManager.methodChannel.invokeMethod<void>(method, args);
    } on Exception catch (error) {
      AudienzzDiagnostics.log('anchor', 'channelError', {
        'method': method,
        'error': '$error',
      });
    }
  }

  void _onEvent(String eventName, Map<dynamic, dynamic> args) {
    if (!mounted) {
      return;
    }
    Size? size() {
      final width = args['width'] as num?;
      final height = args['height'] as num?;
      return width == null || height == null
          ? null
          : Size(width.toDouble(), height.toDouble());
    }

    switch (eventName) {
      case 'onAdLoaded':
        widget.onAdLoaded?.call(size());
      case 'onAdFailedToLoad':
        widget.onAdFailedToLoad?.call(
          AdError(
            code: (args['code'] as num?)?.toInt() ?? -1,
            message:
                args['message'] as String? ?? 'The anchor ad failed to load.',
          ),
        );
      case 'onAdClicked':
        widget.onAdClicked?.call();
      case 'onAdOpened':
        widget.onAdOpened?.call();
      case 'onAdClosed':
        widget.onAdClosed?.call();
      case 'onAdImpression':
        widget.onAdImpression?.call();
      case 'onAdSizeChanged':
        final s = size();
        if (s != null) {
          widget.onAdSizeChanged?.call(s);
        }
      case 'onCollapseChanged':
        widget.onCollapseChanged?.call(args['collapsed'] == true);
      case 'onClose':
        widget.onClose?.call();
      case 'onInlineHeightChanged':
        final height = (args['height'] as num?)?.toDouble() ?? 0;
        if (height != _inlineHeight) {
          setState(() => _inlineHeight = height);
        }
        widget.onInlineHeightChanged?.call(height);
    }
  }

  static bool _sameColors(AnchorColors? a, AnchorColors? b) =>
      jsonEncode(a?.toMap()) == jsonEncode(b?.toMap());

  static bool _sameTargeting(
    Map<String, List<String>>? a,
    Map<String, List<String>>? b,
  ) =>
      jsonEncode(SlotTargeting.normalize(a)) ==
      jsonEncode(SlotTargeting.normalize(b));

  @override
  Widget build(BuildContext context) {
    if (!widget.inline || !_attached) {
      return const SizedBox.shrink();
    }
    final android = defaultTargetPlatform == TargetPlatform.android;
    // An Android platform view is only created once it has a size.
    final height = android && _inlineHeight <= 0 ? 1.0 : _inlineHeight;
    return SizedBox(
      width: double.infinity,
      height: height,
      child: android ? _androidInlineView() : _iosInlineView(),
    );
  }

  Widget _iosInlineView() => UiKitView(
        key: ValueKey<int>(_anchorId),
        viewType: Constants.anchorInlineViewName,
        creationParams: _anchorId,
        layoutDirection: TextDirection.ltr,
        creationParamsCodec: const StandardMessageCodec(),
      );

  /// Texture layer hybrid composition, with the same touch handling as the
  /// banner's `AdWidget` (see there).
  Widget _androidInlineView() => PlatformViewLink(
        key: ValueKey<int>(_anchorId),
        viewType: Constants.anchorInlineViewName,
        surfaceFactory: (_, controller) => AndroidViewSurface(
          controller: controller as AndroidViewController,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{
            Factory<TapGestureRecognizer>(TapGestureRecognizer.new),
            Factory<LongPressGestureRecognizer>(
              LongPressGestureRecognizer.new,
            ),
          },
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        ),
        onCreatePlatformView: (params) {
          final controller = PlatformViewsService.initAndroidView(
            id: params.id,
            viewType: Constants.anchorInlineViewName,
            layoutDirection: TextDirection.ltr,
            creationParams: _anchorId,
            creationParamsCodec: const StandardMessageCodec(),
          )..addOnPlatformViewCreatedListener(params.onPlatformViewCreated);
          unawaited(controller.create());
          return controller;
        },
      );
}
