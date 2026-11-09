import 'dart:math' as math;

/// Scroll-aware loading: decides whether a slot is being scrolled past too
/// fast to be worth an ad request.
///
/// A response GAM serves into a slot nobody looks at is counted as served and
/// never as rendered, so every request started for a slot the reader flings
/// past lowers the render rate and buys nothing. The rule is the Active View
/// one turned around: a slot only becomes viewable after 50% of it has been on
/// screen for one second, so a slot crossing the viewport faster than
/// `(viewport + slot) / minDwell` cannot become viewable on this pass.
///
/// The same rule, thresholds and hysteresis as the native SDKs
/// (`ScrollMotionPolicy` on Android, `AUScrollMotionPolicy` on iOS). Flutter
/// computes it in Dart because the native views cannot see a Flutter scroll.
class ScrollMotionPolicy {
  ScrollMotionPolicy({int minDwellMs = defaultMinDwellMs})
      : _minDwellSeconds =
            (minDwellMs > 0 ? minDwellMs : defaultMinDwellMs) / 1000;

  static const int defaultMinDwellMs = 1000;

  /// Below this nobody is skimming past: reading speed never holds a slot.
  static const double floorPerSecond = 400;

  /// A hold releases once the speed falls under this fraction of the hold
  /// speed.
  static const double releaseFraction = 0.6;

  /// No movement for this long means scrolling has stopped.
  static const Duration idle = Duration(milliseconds: 150);

  final double _minDwellSeconds;
  bool _holding = false;

  bool get isHolding => _holding;

  /// Speed (logical px/s) at or above which a slot is held.
  double holdSpeed({required double viewport, required double slot}) =>
      math.max(floorPerSecond, math.max(viewport + slot, 0) / _minDwellSeconds);

  /// Applies one sample. Returns true when the hold state changed.
  ///
  /// [onScreenAtRest] wins over speed: a fling that will come to rest with the
  /// slot on screen is exactly what prefetching is for.
  bool evaluate({
    required double speed,
    required double viewport,
    required double slot,
    required bool onScreenAtRest,
  }) {
    final threshold = holdSpeed(viewport: viewport, slot: slot);
    final bool next;
    if (onScreenAtRest) {
      next = false;
    } else if (_holding) {
      // Hysteresis: a speed hovering around the threshold must not flap the
      // hold, since every release re-evaluates the slot.
      next = speed >= threshold * releaseFraction;
    } else {
      next = speed >= threshold;
    }
    if (next == _holding) return false;
    _holding = next;
    return true;
  }

  /// Scrolling stopped. Returns true when this released a hold.
  bool settle() {
    if (!_holding) return false;
    _holding = false;
    return true;
  }
}

/// Speed of a slot from its recent on-screen positions. Uses the slot's own
/// position, so a drag (whose scroll activity reports no velocity) is measured
/// the same way as a fling.
class ScrollVelocityEstimator {
  ScrollVelocityEstimator({this.window = const Duration(milliseconds: 100)});

  final Duration window;
  final List<(Duration, double)> _samples = [];

  void add(Duration time, double position) {
    _samples.add((time, position));
    // Keep one sample older than the window so a slow frame still yields a
    // speed.
    while (_samples.length > 2 && time - _samples[1].$1 > window) {
      _samples.removeAt(0);
    }
  }

  /// Signed speed in logical px/s; 0 until two samples at least 8 ms apart.
  double get velocity {
    if (_samples.length < 2) return 0;
    final span = _samples.last.$1 - _samples.first.$1;
    if (span < const Duration(milliseconds: 8)) return 0;
    return (_samples.last.$2 - _samples.first.$2) *
        Duration.microsecondsPerSecond /
        span.inMicroseconds;
  }

  void reset() => _samples.clear();
}

/// What the native side is told about one slot.
class LoadGate {
  const LoadGate({required this.hold, required this.inZone});

  /// The reader is scrolling past too fast for the slot to become viewable.
  final bool hold;

  /// The slot is within its prefetch distance of the viewport.
  final bool inZone;

  @override
  bool operator ==(Object other) =>
      other is LoadGate && other.hold == hold && other.inZone == inZone;

  @override
  int get hashCode => Object.hash(hold, inZone);

  @override
  String toString() => 'LoadGate(hold: $hold, inZone: $inZone)';
}

/// Turns per-frame slot geometry into a [LoadGate]. Pure: the widget feeds it
/// positions and frame times, tests feed it numbers.
class ScrollMotionTracker {
  ScrollMotionTracker({
    required this.prefetchMargin,
    int minDwellMs = ScrollMotionPolicy.defaultMinDwellMs,
  }) : _policy = ScrollMotionPolicy(minDwellMs: minDwellMs);

  final double prefetchMargin;
  final ScrollMotionPolicy _policy;
  final _estimator = ScrollVelocityEstimator();
  double? _lastTop;

  /// Signed speed of the slot on screen (px/s), from the last sample.
  double velocity = 0;

  /// Applies one frame. [projectTravel] says how far (px, on screen) motion
  /// at the given signed on-screen speed would still carry the slot before it
  /// stops — the scroll physics' own fling curve. Omitted, no projection.
  LoadGate sample({
    required Duration time,
    required double slotTop,
    required double slotHeight,
    required double viewportHeight,
    double Function(double velocity)? projectTravel,
  }) {
    if (_lastTop != slotTop) {
      _lastTop = slotTop;
      _estimator.add(time, slotTop);
      velocity = _estimator.velocity;
      final travel =
          velocity == 0 || projectTravel == null ? 0 : projectTravel(velocity);
      final restTop = slotTop + travel;
      final onScreenAtRest =
          restTop < viewportHeight && restTop + slotHeight > 0;
      _policy.evaluate(
        speed: velocity.abs(),
        viewport: viewportHeight,
        slot: slotHeight,
        onScreenAtRest: onScreenAtRest,
      );
    }
    return gate(
      slotTop: slotTop,
      slotHeight: slotHeight,
      viewportHeight: viewportHeight,
    );
  }

  /// Scrolling stopped: forget the speed and release any hold.
  void settle() {
    _estimator.reset();
    velocity = 0;
    _policy.settle();
  }

  bool get isHolding => _policy.isHolding;

  /// The current verdict for a slot at the given geometry.
  LoadGate gate({
    required double slotTop,
    required double slotHeight,
    required double viewportHeight,
  }) {
    final inZone = slotTop < viewportHeight + prefetchMargin &&
        slotTop + slotHeight > -prefetchMargin;
    return LoadGate(hold: _policy.isHolding, inZone: inZone);
  }
}
