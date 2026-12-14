import 'package:audienzz_sdk_flutter/src/audienzz_diagnostics.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_config_data.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_configuration.dart';

/// Distance-driven slot behaviour of an `AudienzzBanner`, from its ad config:
/// `clearDistanceDp` and `refreshOnReturnMinSeconds` /
/// `refreshOnReturnDistanceDp`. Same resolution as the native remote-config
/// banners (`AudienzzRemoteBannerView` / `AURemoteConfigBannerView`).
final class SlotDistanceSettings {
  const SlotDistanceSettings({
    this.clearDistance,
    this.refreshOnReturnMinSeconds,
    this.returnDistance,
  });

  /// Logical pixels; `null` = no clearing.
  final double? clearDistance;

  /// `null` = no refresh on return.
  final int? refreshOnReturnMinSeconds;

  /// Logical pixels; set whenever [refreshOnReturnMinSeconds] is.
  final double? returnDistance;

  /// With a return distance of 0 the slot has to be refresh-eligible this
  /// long first, so a slot only scrolled past does not spend a request. The
  /// native SDKs use the same constant.
  static const returnDwell = Duration(seconds: 1);

  /// The settings for [config], or `null` when none applies (the default).
  ///
  /// - The prefetch distance is `prefetchDistanceDp`, else 0.
  /// - The return distance is `refreshOnReturnDistanceDp`, else the prefetch
  ///   distance.
  /// - A clear distance needs lazy loading (an eager rebuilt slot would buy a
  ///   new ad at once) and a value above both the prefetch and the return
  ///   distance; otherwise it is ignored and `AUDZ slot config-invalid` says
  ///   so.
  static SlotDistanceSettings? resolve(
    RemoteAdConfiguration config, {
    required String slot,
    required bool lazyLoad,
  }) {
    final data = config.config;
    final prefetch =
        data.prefetchDistanceDp ?? RemoteAdConfigData.defaultPrefetchDistanceDp;
    final minSeconds = data.refreshOnReturnMinSeconds;
    final returnDistance =
        minSeconds == null ? null : data.refreshOnReturnDistanceDp ?? prefetch;
    final requestedClear = data.clearDistanceDp;
    final clear = requestedClear != null &&
            lazyLoad &&
            requestedClear > prefetch &&
            (returnDistance == null || requestedClear > returnDistance)
        ? requestedClear
        : null;
    if (requestedClear != null && clear == null) {
      AudienzzDiagnostics.log('slot', 'config-invalid', {
        'slot': slot,
        'clearDistanceDp': requestedClear,
        'prefetchDistanceDp': prefetch,
        'returnDistanceDp': returnDistance,
        'lazyLoad': lazyLoad,
      });
    }
    if (clear == null && minSeconds == null) {
      return null;
    }
    return SlotDistanceSettings(
      clearDistance: clear?.toDouble(),
      refreshOnReturnMinSeconds: minSeconds,
      returnDistance: returnDistance?.toDouble(),
    );
  }

  @override
  String toString() => 'SlotDistanceSettings(clear: $clearDistance, '
      'returnMinSeconds: $refreshOnReturnMinSeconds, '
      'returnDistance: $returnDistance)';
}

enum SlotDistanceEdge { exceededClear, returned, leftReturn }

enum _ReturnState { notYetWithin, within, left }

/// Turns successive distances of a slot to the visible area into the edges the
/// banner acts on. Pure, so it is tested on its own; a port of the native
/// `SlotDistanceZones`.
///
/// - [SlotDistanceEdge.exceededClear]: farther than the clear distance. Once,
///   until [reset] or [rearmClear].
/// - [SlotDistanceEdge.returned]: back within the return distance after
///   having been within it and then farther away. The first approach after a
///   creative loads (prefetched at 700, now scrolling into view) is not a
///   return, or every prefetched ad would be replaced before it was seen.
/// - [SlotDistanceEdge.leftReturn]: out of the return distance again; a
///   pending dwell no longer applies.
///
/// A `null` distance (not laid out, not painted) is no information and
/// changes nothing: a hidden slot was not scrolled away.
final class SlotDistanceZones {
  SlotDistanceZones({this.returnDistance, this.clearDistance});

  final double? returnDistance;
  final double? clearDistance;

  var _returnState = _ReturnState.notYetWithin;
  var _clearFired = false;

  /// Feeds one distance sample; returns the edges it crosses, in order.
  List<SlotDistanceEdge> onDistance(double? distance) {
    if (distance == null) {
      return const [];
    }
    final edges = <SlotDistanceEdge>[];
    final clear = clearDistance;
    if (clear != null && !_clearFired && distance > clear) {
      _clearFired = true;
      edges.add(SlotDistanceEdge.exceededClear);
    }
    final back = returnDistance;
    if (back != null) {
      final within = distance <= back;
      switch (_returnState) {
        case _ReturnState.notYetWithin:
          if (within) {
            _returnState = _ReturnState.within;
          }
        case _ReturnState.within:
          if (!within) {
            edges.add(SlotDistanceEdge.leftReturn);
            _returnState = _ReturnState.left;
          }
        case _ReturnState.left:
          if (within) {
            edges.add(SlotDistanceEdge.returned);
            _returnState = _ReturnState.within;
          }
      }
    }
    return edges;
  }

  /// A new creative is on screen: its own first approach is not a return.
  void onCreativeLoaded() {
    if (_returnState == _ReturnState.left) {
      _returnState = _ReturnState.notYetWithin;
    }
  }

  /// Nothing could be cleared yet: fire again on the next sample beyond.
  void rearmClear() => _clearFired = false;

  /// The slot was rebuilt (cleared): start from scratch.
  void reset() {
    _returnState = _ReturnState.notYetWithin;
    _clearFired = false;
  }
}
