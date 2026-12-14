import 'dart:async';
import 'dart:collection';

import 'package:audienzz_sdk_flutter/src/ads/implementation/remote_banner_ad.dart';
import 'package:audienzz_sdk_flutter/src/audienzz_diagnostics.dart';
import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:flutter/foundation.dart';

/// A managed banner's ad, kept alive while a list has recycled its slot.
///
/// A `ListView` disposes items that scroll out of its cache extent. Disposing
/// the ad with them threw away creatives that had already been delivered —
/// GAM counted those responses, and a creative that is thrown away can never
/// become the impression that pays for them — and scrolling back bought a new
/// one. Parking keeps the ad (and the native view behind it) until the slot is
/// built again on the same page, or the page goes away.
@immutable
class ParkedBanner {
  const ParkedBanner({
    required this.ad,
    required this.relay,
    required this.deliveredSize,
    required this.publisherStopped,
    required this.coverRequested,
  });

  final RemoteBannerAd ad;

  /// Routes the ad's callbacks to whichever slot state adopts it. Opaque here.
  final Object relay;
  final AdSize? deliveredSize;
  final bool publisherStopped;
  final bool coverRequested;
}

/// Parked ads per page instance, keyed by slot. Bounded per page: the oldest
/// is disposed first, so a very long feed does not keep every ad it passed.
class ParkedBanners {
  ParkedBanners._();

  static final ParkedBanners instance = ParkedBanners._();

  static const int maxPerPage = 8;

  final Map<String, LinkedHashMap<String, ParkedBanner>> _byPage = {};

  void park(String pageId, String slot, ParkedBanner entry) {
    final page = _byPage.putIfAbsent(pageId, LinkedHashMap.new);
    final replaced = page.remove(slot);
    if (replaced != null && !identical(replaced.ad, entry.ad)) {
      _dispose(replaced, reason: 'replaced');
    }
    page[slot] = entry;
    while (page.length > maxPerPage) {
      final oldest = page.keys.first;
      _dispose(page.remove(oldest)!, reason: 'evicted');
    }
    AudienzzDiagnostics.log('slot', 'park', {
      'slot': slot,
      'page': pageId,
      'parked': page.length,
    });
  }

  /// The parked ad for [slot] on [pageId], removed from the registry.
  ParkedBanner? take(String pageId, String slot) {
    final page = _byPage[pageId];
    final entry = page?.remove(slot);
    if (page != null && page.isEmpty) {
      _byPage.remove(pageId);
    }
    return entry;
  }

  /// The page went away (popped, replaced, or stood down): its parked ads
  /// will never be adopted.
  void releasePage(String pageId) {
    final page = _byPage.remove(pageId);
    if (page == null) {
      return;
    }
    for (final entry in page.values) {
      _dispose(entry, reason: 'pageReleased');
    }
  }

  @visibleForTesting
  int parkedOn(String pageId) => _byPage[pageId]?.length ?? 0;

  @visibleForTesting
  void resetForTesting() {
    for (final pageId in _byPage.keys.toList()) {
      releasePage(pageId);
    }
  }

  void _dispose(ParkedBanner entry, {required String reason}) {
    AudienzzDiagnostics.log('slot', 'unpark', {'reason': reason});
    unawaited(entry.ad.dispose().catchError((_) {}));
  }
}
