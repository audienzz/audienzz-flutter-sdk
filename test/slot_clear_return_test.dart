import 'package:audienzz_sdk_flutter/audienzz_sdk_flutter.dart';
import 'package:audienzz_sdk_flutter/src/ad_instance_manager.dart';
import 'package:audienzz_sdk_flutter/src/audienzz_diagnostics.dart';
import 'package:audienzz_sdk_flutter/src/constants/constants.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_configuration.dart';
import 'package:audienzz_sdk_flutter/src/message_codec/ad_message_codec.dart';
import 'package:audienzz_sdk_flutter/src/remote_config/audienzz_remote_config.dart';
import 'package:audienzz_sdk_flutter/src/slot/slot_distance.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// `clearDistanceDp` and refresh on return (`refreshOnReturnMinSeconds`,
/// `refreshOnReturnDistanceDp`) for `AudienzzBanner`: the same rules as the
/// native remote-config banners, with the distance measured in Dart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SlotDistanceZones', () {
    test('clear fires once beyond the clear distance, until rearmed', () {
      final zones = SlotDistanceZones(clearDistance: 2000);
      expect(zones.onDistance(1500), isEmpty);
      expect(zones.onDistance(2100), [SlotDistanceEdge.exceededClear]);
      expect(zones.onDistance(2500), isEmpty);
      zones.rearmClear();
      expect(zones.onDistance(2500), [SlotDistanceEdge.exceededClear]);
    });

    test('the first approach is not a return; leaving and coming back is', () {
      final zones = SlotDistanceZones(returnDistance: 0);
      expect(zones.onDistance(700), isEmpty, reason: 'prefetched, not seen');
      expect(zones.onDistance(-10), isEmpty, reason: 'first approach');
      expect(zones.onDistance(300), [SlotDistanceEdge.leftReturn]);
      expect(zones.onDistance(-10), [SlotDistanceEdge.returned]);
    });

    test('a new creative while away waits for its own first approach', () {
      final zones = SlotDistanceZones(returnDistance: 0)
        ..onDistance(-10)
        ..onDistance(300)
        ..onCreativeLoaded();
      expect(zones.onDistance(-10), isEmpty);
      expect(zones.onDistance(300), [SlotDistanceEdge.leftReturn]);
      expect(zones.onDistance(-10), [SlotDistanceEdge.returned]);
    });

    test('no distance is no information', () {
      final zones = SlotDistanceZones(returnDistance: 0, clearDistance: 100)
        ..onDistance(-10)
        ..onDistance(50);
      expect(zones.onDistance(null), isEmpty);
      expect(zones.onDistance(-10), [SlotDistanceEdge.returned]);
    });
  });

  group('SlotDistanceSettings.resolve', () {
    RemoteAdConfiguration config(Map<String, Object?> data) =>
        RemoteAdConfiguration.fromJson({
          'id': '1',
          'config': {'adType': 'banner', ...data},
          'gamConfig': {
            'adUnitPath': '/1/a',
            'adSizes': ['300x250'],
          },
          'prebidConfig': {
            'placementId': 'p',
            'adSizes': ['300x250'],
          },
        });

    SlotDistanceSettings? resolve(
      Map<String, Object?> data, {
      bool lazyLoad = true,
    }) =>
        SlotDistanceSettings.resolve(
          config(data),
          slot: 's',
          lazyLoad: lazyLoad,
        );

    test('nothing configured: nothing to measure', () {
      expect(resolve({'prefetchDistanceDp': 700}), isNull);
    });

    test('the return distance defaults to the prefetch distance', () {
      final settings =
          resolve({'prefetchDistanceDp': 700, 'refreshOnReturnMinSeconds': 10});
      expect(settings!.returnDistance, 700);
      expect(settings.refreshOnReturnMinSeconds, 10);
      expect(settings.clearDistance, isNull);
    });

    test('no prefetch distance means 200', () {
      final settings = resolve({'refreshOnReturnMinSeconds': 10});
      expect(settings!.returnDistance, 200);
    });

    test('an explicit 0 prefetch distance stays 0', () {
      final settings =
          resolve({'prefetchDistanceDp': 0, 'refreshOnReturnMinSeconds': 10});
      expect(settings!.returnDistance, 0);
    });

    test('a clear distance needs lazy loading and must exceed both distances',
        () {
      final lines = <String>[];
      final wasEnabled = AudienzzDiagnostics.isEnabled;
      final oldSink = AudienzzDiagnostics.sink;
      AudienzzDiagnostics.isEnabled = true;
      AudienzzDiagnostics.sink = lines.add;
      addTearDown(() {
        AudienzzDiagnostics.isEnabled = wasEnabled;
        AudienzzDiagnostics.sink = oldSink;
      });

      expect(
        resolve({'prefetchDistanceDp': 700, 'clearDistanceDp': 2000})!
            .clearDistance,
        2000,
      );
      expect(
          resolve({'prefetchDistanceDp': 700, 'clearDistanceDp': 700}), isNull);
      expect(
        resolve({
          'prefetchDistanceDp': 200,
          'clearDistanceDp': 500,
          'refreshOnReturnMinSeconds': 10,
          'refreshOnReturnDistanceDp': 600,
        })!
            .clearDistance,
        isNull,
      );
      expect(
        resolve({'clearDistanceDp': 2000}, lazyLoad: false),
        isNull,
      );
      expect(
        lines.where((l) => l.startsWith('AUDZ slot config-invalid')),
        hasLength(3),
      );
    });

    test('malformed values are off', () {
      expect(
        resolve({'clearDistanceDp': -1, 'refreshOnReturnMinSeconds': 'x'}),
        isNull,
      );
    });
  });

  group('AudienzzBanner', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final channel = MethodChannel(
      Constants.methodChannelName,
      StandardMethodCodec(AdMessageCodec()),
    );
    late List<MethodCall> calls;
    // The banner's real AdWidget polls its own geometry every 500 ms. The
    // test takes the listener over, so only its own samples reach the slot.
    final listeners = <int, SlotDistanceListener>{};

    void seed(Map<String, Object?> data) {
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([
        RemoteAdConfiguration.fromJson({
          'id': 'slot',
          'config': {'adType': 'banner', ...data},
          'gamConfig': {
            'adUnitPath': '/1/slot',
            'adSizes': ['300x250'],
          },
          'prebidConfig': {
            'placementId': 'p',
            'adSizes': ['300x250'],
          },
        }),
      ]);
    }

    setUp(() {
      calls = [];
      listeners.clear();
      messenger
        ..setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'getPlatformAdSize') {
            return AdSize(width: 300, height: 250);
          }
          return null;
        })
        ..setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
          if (call.method == 'create') return 0;
          if (call.method == 'resize') return {'width': 300.0, 'height': 250.0};
          return null;
        });
    });

    tearDown(() {
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting(null);
      messenger
        ..setMockMethodCallHandler(channel, null)
        ..setMockMethodCallHandler(SystemChannels.platform_views, null);
    });

    List<Map<dynamic, dynamic>> loads() => calls
        .where((c) => c.method == 'loadBannerAd')
        .map((c) => c.arguments as Map)
        .toList();

    List<Map<dynamic, dynamic>> returnRefreshes() => calls
        .where((c) => c.method == 'refreshBannerOnReturn')
        .map((c) => c.arguments as Map)
        .toList();

    Future<void> mount(WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: AudienzzPage(
              name: 'feed',
              child: AudienzzBanner(
                adConfigId: 'slot',
                slotKey: 'one',
                placeholderHeight: 100,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> deliver(WidgetTester tester, int adId) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('onAdEvent', {'adId': adId, 'eventName': 'onAdLoaded'}),
        ),
        (_) {},
      );
      await tester.pump();
    }

    int currentAdId() => loads().last['adId'] as int;

    void distance(double? value, {bool eligible = false}) {
      final adId = currentAdId();
      final listener = listeners.putIfAbsent(adId, () {
        final ad = adInstanceManager.adFor(adId)!;
        final real = adInstanceManager.slotDistanceListenerFor(ad)!;
        adInstanceManager.setSlotDistanceListener(
          ad,
          (_, {required eligible}) {},
        );
        return real;
      });
      listener(value, eligible: eligible);
    }

    Future<void> unmount(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    }

    testWidgets('without distance settings nothing is measured',
        (tester) async {
      seed({'prefetchDistanceDp': 700});
      await mount(tester);
      final ad = adInstanceManager.adFor(currentAdId())!;
      expect(adInstanceManager.slotDistanceListenerFor(ad), isNull);
      await unmount(tester);
    });

    testWidgets(
        'far away the ad is destroyed, the slot keeps its height and the new '
        'ad continues the slot', (tester) async {
      seed({'prefetchDistanceDp': 700, 'clearDistanceDp': 2000});
      await mount(tester);
      final first = loads().single;
      await deliver(tester, first['adId'] as int);
      expect(tester.getSize(find.byType(AudienzzBanner)).height, 250);

      distance(1500);
      expect(loads(), hasLength(1), reason: 'within the clear distance');

      distance(2100);
      await tester.pump();
      expect(
        calls.where((c) =>
            c.method == 'disposeAd' &&
            (c.arguments as Map)['adId'] == first['adId']),
        hasLength(1),
        reason: 'the old ad is destroyed',
      );
      expect(loads(), hasLength(2));
      final second = loads().last;
      expect(second['continuesSlot'], isTrue);
      expect(second['requestSlot'], first['requestSlot'],
          reason: 'same request slot: au_slot and hb_refresh_count continue');
      expect(second['isLazyLoad'], isTrue);
      expect(first.containsKey('continuesSlot'), isFalse);
      expect(tester.getSize(find.byType(AudienzzBanner)).height, 250,
          reason: 'the slot keeps its height until the new ad delivers');
      await unmount(tester);
    });

    testWidgets('a slot that never requested is not cleared', (tester) async {
      seed({'prefetchDistanceDp': 700, 'clearDistanceDp': 2000});
      await mount(tester);
      distance(5000);
      await tester.pump();
      expect(loads(), hasLength(1));
      // Once it has an outcome, the next sample beyond clears it.
      await deliver(tester, currentAdId());
      distance(5000);
      await tester.pump();
      expect(loads(), hasLength(2));
      await unmount(tester);
    });

    testWidgets('above 0 the return refreshes where the slot comes back',
        (tester) async {
      seed({
        'prefetchDistanceDp': 700,
        'refreshOnReturnMinSeconds': 10,
        'refreshOnReturnDistanceDp': 300,
      });
      await mount(tester);
      await deliver(tester, currentAdId());

      distance(100); // first approach
      distance(500); // left
      expect(returnRefreshes(), isEmpty);
      distance(250); // back, off screen
      expect(returnRefreshes(), [
        {'adId': currentAdId(), 'minSeconds': 10},
      ]);
      await unmount(tester);
    });

    testWidgets('at 0 the return waits for a refresh-eligible dwell',
        (tester) async {
      seed({'prefetchDistanceDp': 700, 'refreshOnReturnMinSeconds': 10});
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([
        RemoteAdConfiguration.fromJson({
          'id': 'slot',
          'config': {
            'adType': 'banner',
            'prefetchDistanceDp': 700,
            'refreshOnReturnMinSeconds': 10,
            'refreshOnReturnDistanceDp': 0,
          },
          'gamConfig': {
            'adUnitPath': '/1/slot',
            'adSizes': ['300x250'],
          },
          'prebidConfig': {
            'placementId': 'p',
            'adSizes': ['300x250'],
          },
        }),
      ]);
      await mount(tester);
      await deliver(tester, currentAdId());

      distance(-10, eligible: true); // first approach
      distance(400); // left
      distance(-10, eligible: true); // back in view
      await tester.pump(const Duration(milliseconds: 500));
      expect(returnRefreshes(), isEmpty, reason: 'the dwell has not passed');
      await tester.pump(const Duration(milliseconds: 600));
      expect(returnRefreshes(), hasLength(1));

      // Scrolled past: back in view, gone again before the dwell ends.
      distance(400);
      distance(-10, eligible: true);
      distance(400);
      await tester.pump(const Duration(seconds: 2));
      expect(returnRefreshes(), hasLength(1));

      // Back, but not eligible yet (top edge still above the screen): armed,
      // and the dwell starts once it is eligible.
      distance(-10);
      await tester.pump(const Duration(seconds: 2));
      expect(returnRefreshes(), hasLength(1));
      distance(-20, eligible: true);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(returnRefreshes(), hasLength(2));
      await unmount(tester);
    });
  });

  group('AdWidget distance', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final channel = MethodChannel(
      Constants.methodChannelName,
      StandardMethodCodec(AdMessageCodec()),
    );

    late List<int> loadedIds;

    setUp(() {
      loadedIds = [];
      messenger
        ..setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'loadBannerAd') {
            loadedIds.add((call.arguments as Map)['adId'] as int);
          }
          return null;
        })
        ..setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
          if (call.method == 'create') return 0;
          if (call.method == 'resize') return {'width': 300.0, 'height': 250.0};
          return null;
        });
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([
        RemoteAdConfiguration.fromJson({
          'id': 'slot',
          'config': {
            'adType': 'banner',
            'prefetchDistanceDp': 700,
            'clearDistanceDp': 5000,
          },
          'gamConfig': {
            'adUnitPath': '/1/slot',
            'adSizes': ['300x250'],
          },
          'prebidConfig': {
            'placementId': 'p',
            'adSizes': ['300x250'],
          },
        }),
      ]);
    });

    tearDown(() {
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting(null);
      messenger
        ..setMockMethodCallHandler(channel, null)
        ..setMockMethodCallHandler(SystemChannels.platform_views, null);
    });

    testWidgets('measures the slot against the scroll viewport',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = ScrollController();
      await tester.pumpWidget(
        MaterialApp(
          home: AudienzzPage(
            name: 'feed',
            child: SingleChildScrollView(
              controller: controller,
              child: const Column(
                children: [
                  SizedBox(height: 2000),
                  AudienzzBanner(
                    adConfigId: 'slot',
                    slotKey: 'one',
                    placeholderHeight: 250,
                  ),
                  SizedBox(height: 2000),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final samples = <double?>[];
      final adId = loadedIds.single;
      final ad = adInstanceManager.adFor(adId)!;
      final listener = adInstanceManager.slotDistanceListenerFor(ad)!;
      adInstanceManager.setSlotDistanceListener(ad, (d, {required eligible}) {
        samples.add(d);
        listener(d, eligible: eligible);
      });

      await tester.pump(const Duration(milliseconds: 600));
      expect(samples.last, closeTo(2000 - 800, 1),
          reason: 'slot top at 2000, screen bottom at 800');

      controller.jumpTo(1700);
      await tester.pump(const Duration(milliseconds: 600));
      expect(samples.last, lessThan(0), reason: 'on screen');

      controller.jumpTo(4000);
      await tester.pump(const Duration(milliseconds: 600));
      expect(samples.last, closeTo(4000 - 2250, 1),
          reason: 'slot bottom at 2250, screen top at 4000');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
