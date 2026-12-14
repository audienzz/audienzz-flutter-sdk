import 'package:audienzz_sdk_flutter/audienzz_sdk_flutter.dart';
import 'package:audienzz_sdk_flutter/src/constants/constants.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_config_data.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_configuration.dart';
import 'package:audienzz_sdk_flutter/src/message_codec/ad_message_codec.dart';
import 'package:audienzz_sdk_flutter/src/refresh/scroll_motion.dart';
import 'package:audienzz_sdk_flutter/src/remote_config/audienzz_remote_config.dart';
import 'package:audienzz_sdk_flutter/src/widgets/parked_banners.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Scroll-aware loading on Flutter: the speed rule, the hold / in-zone signal
/// the widget sends native, and keeping a recycled managed banner's ad alive.
///
/// What native does with the signal (hold, drop before GAM) is covered by the
/// Android and iOS suites; here we check what Flutter tells it and when.
void main() {
  group('ScrollMotionPolicy', () {
    test('hold speed is the time to cross the viewport in the minimum dwell',
        () {
      expect(ScrollMotionPolicy().holdSpeed(viewport: 800, slot: 250), 1050);
      expect(
        ScrollMotionPolicy(minDwellMs: 2000).holdSpeed(viewport: 800, slot: 250),
        525,
      );
      expect(
        ScrollMotionPolicy(minDwellMs: 0).holdSpeed(viewport: 800, slot: 250),
        1050,
        reason: 'a non-positive dwell falls back to the default',
      );
    });

    test('reading speed never holds', () {
      final policy = ScrollMotionPolicy();
      expect(policy.holdSpeed(viewport: 100, slot: 50), 400);
      policy.evaluate(
          speed: 399, viewport: 100, slot: 50, onScreenAtRest: false);
      expect(policy.isHolding, isFalse);
    });

    test('a fling holds; slowing down releases with hysteresis', () {
      final policy = ScrollMotionPolicy();
      expect(
        policy.evaluate(
            speed: 3000, viewport: 800, slot: 250, onScreenAtRest: false),
        isTrue,
      );
      policy.evaluate(
          speed: 1000, viewport: 800, slot: 250, onScreenAtRest: false);
      expect(policy.isHolding, isTrue,
          reason: 'just under the hold speed is still above the release one');
      policy.evaluate(
          speed: 600, viewport: 800, slot: 250, onScreenAtRest: false);
      expect(policy.isHolding, isFalse);
    });

    test('a fling coming to rest with the slot on screen is never held', () {
      final policy = ScrollMotionPolicy();
      policy.evaluate(
          speed: 5000, viewport: 800, slot: 250, onScreenAtRest: true);
      expect(policy.isHolding, isFalse);
    });
  });

  group('ScrollMotionTracker', () {
    Duration ms(int v) => Duration(milliseconds: v);

    test('reports the prefetch zone from geometry alone', () {
      final tracker = ScrollMotionTracker(prefetchMargin: 200);
      expect(
        tracker
            .sample(
                time: ms(0),
                slotTop: 1100,
                slotHeight: 250,
                viewportHeight: 800)
            .inZone,
        isFalse,
      );
      expect(
        tracker
            .sample(
                time: ms(1000),
                slotTop: 950,
                slotHeight: 250,
                viewportHeight: 800)
            .inZone,
        isTrue,
        reason: 'within 200 px below the viewport',
      );
      expect(
        tracker
            .sample(
                time: ms(2000),
                slotTop: -500,
                slotHeight: 250,
                viewportHeight: 800)
            .inZone,
        isFalse,
        reason: 'scrolled away above',
      );
    });

    test('a fling past the slot holds it; settling releases it', () {
      final tracker = ScrollMotionTracker(prefetchMargin: 200);
      var top = 3000.0;
      var gate = const LoadGate(hold: false, inZone: false);
      for (var frame = 0; frame < 8; frame++) {
        gate = tracker.sample(
          time: ms(frame * 16),
          slotTop: top,
          slotHeight: 250,
          viewportHeight: 800,
        );
        top -= 50;
      }
      expect(gate.hold, isTrue);
      tracker.settle();
      expect(
        tracker.gate(slotTop: top, slotHeight: 250, viewportHeight: 800).hold,
        isFalse,
      );
    });

    test('a projected stop on screen is not held', () {
      final tracker = ScrollMotionTracker(prefetchMargin: 200);
      var top = 2000.0;
      var gate = const LoadGate(hold: false, inZone: false);
      for (var frame = 0; frame < 8; frame++) {
        gate = tracker.sample(
          time: ms(frame * 16),
          slotTop: top,
          slotHeight: 250,
          viewportHeight: 800,
          projectTravel: (_) => -(top - 300),
        );
        top -= 50;
      }
      expect(gate.hold, isFalse);
    });
  });

  group('config', () {
    test('the ad config fields decode and survive the cache', () {
      final data = RemoteAdConfigData.fromJson({
        'adType': 'banner',
        'scrollAwareLoading': true,
        'scrollMinDwellMs': 1200,
      });
      expect(data.scrollAwareLoading, isTrue);
      expect(data.scrollMinDwellMs, 1200);
      final cached = RemoteAdConfigData.fromJson(data.toJson());
      expect(cached.scrollAwareLoading, isTrue);
      expect(cached.scrollMinDwellMs, 1200);
      expect(
        RemoteAdConfigData.fromJson({'adType': 'banner'}).toJson(),
        isNot(contains('scrollAwareLoading')),
      );
    });
  });

  group('widgets', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final channel = MethodChannel(
      Constants.methodChannelName,
      StandardMethodCodec(AdMessageCodec()),
    );
    late List<MethodCall> calls;

    List<Map<dynamic, dynamic>> gates() => calls
        .where((c) => c.method == 'setBannerLoadGate')
        .map((c) => c.arguments as Map)
        .toList();
    int count(String method) => calls.where((c) => c.method == method).length;

    void seed({required bool scrollAware}) {
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([
        RemoteAdConfiguration.fromJson({
          'id': 'feed',
          'config': {
            'adType': 'banner',
            if (scrollAware) 'scrollAwareLoading': true,
          },
          'gamConfig': {
            'adUnitPath': '/1234/test',
            'adSizes': ['300x250'],
          },
          'prebidConfig': {
            'placementId': 'test',
            'adSizes': ['300x250'],
          },
        }),
      ]);
    }

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform_views,
          (call) async {
        if (call.method == 'create') return 0;
        if (call.method == 'resize') return {'width': 300.0, 'height': 250.0};
        return null;
      });
    });

    tearDown(() {
      ParkedBanners.instance.resetForTesting();
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting(null);
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
    });

    /// A feed: 1500 px of text, a banner, 3000 px of text. On the 800x600 test
    /// screen with ListView's 250 px cache extent the slot (top = 1500 -
    /// offset) is built from offset 650, in the 200 px zone from 700 and on
    /// screen from 900.
    Widget feed({ScrollController? controller}) => MaterialApp(
          home: Scaffold(
            body: AudienzzPage(
              name: 'feed',
              child: ListView(
                controller: controller,
                children: const [
                  SizedBox(height: 1500),
                  AudienzzBanner(adConfigId: 'feed', slotKey: 'ic-1'),
                  SizedBox(height: 3000),
                ],
              ),
            ),
          ),
        );

    testWidgets('loadBannerAd carries the setting only when it is on',
        (tester) async {
      seed(scrollAware: true);
      final onController = ScrollController();
      await tester.pumpWidget(feed(controller: onController));
      await tester.pumpAndSettle();
      onController.jumpTo(1000);
      await tester.pumpAndSettle();
      final on = calls.firstWhere((c) => c.method == 'loadBannerAd').arguments
          as Map;
      expect(on['scrollAwareLoading'], isTrue);
      expect(on['scrollMinDwellMs'], 1000);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      calls.clear();
      seed(scrollAware: false);
      final offController = ScrollController();
      await tester.pumpWidget(feed(controller: offController));
      await tester.pumpAndSettle();
      offController.jumpTo(1000);
      await tester.pumpAndSettle();
      final off = calls.firstWhere((c) => c.method == 'loadBannerAd').arguments
          as Map;
      expect(off.containsKey('scrollAwareLoading'), isFalse);
    });

    testWidgets('the widget reports the zone as the slot approaches',
        (tester) async {
      seed(scrollAware: true);
      final controller = ScrollController();
      await tester.pumpWidget(feed(controller: controller));
      await tester.pumpAndSettle();
      // ListView builds the slot only once it is within its cache extent, so
      // bring it in range of being built but outside the 200 px margin first.
      controller.jumpTo(680);
      await tester.pumpAndSettle();
      expect(gates(), isNotEmpty);
      expect(gates().last['inZone'], isFalse,
          reason: 'slot at 820 px on a 600 px screen: beyond the margin');
      controller.jumpTo(1000);
      await tester.pumpAndSettle();
      expect(gates().last['inZone'], isTrue);
      expect(gates().last['hold'], isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('a fling past the slot holds it, and stopping releases it',
        (tester) async {
      seed(scrollAware: true);
      final controller = ScrollController();
      await tester.pumpWidget(feed(controller: controller));
      await tester.pumpAndSettle();
      controller.jumpTo(680);
      await tester.pumpAndSettle();
      // ~4000 px/s straight through the slot.
      for (var i = 0; i < 20; i++) {
        controller.jumpTo(680 + (i + 1) * 64.0);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(gates().any((g) => g['hold'] == true), isTrue,
          reason: 'flinging past must hold the slot');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(gates().last['hold'], isFalse, reason: 'idle releases the hold');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('a slot attached mid-fling does not report a release first',
        (tester) async {
      seed(scrollAware: true);
      await tester.pumpWidget(feed());
      await tester.pumpAndSettle();
      // A real fling (ballistic activity, so the list reports it is
      // scrolling) that carries the slot into the cache extent and past it.
      await tester.fling(find.byType(ListView), const Offset(0, -900), 6000);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final reported = gates();
      expect(reported, isNotEmpty, reason: 'the slot was built mid-fling');
      expect(reported.first['hold'], isTrue,
          reason: 'the first report of a slot flying past must be a hold');
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('slow reading never holds', (tester) async {
      seed(scrollAware: true);
      final controller = ScrollController();
      await tester.pumpWidget(feed(controller: controller));
      await tester.pumpAndSettle();
      controller.jumpTo(680);
      await tester.pumpAndSettle();
      for (var i = 0; i < 60; i++) {
        controller.jumpTo(680 + (i + 1) * 4.0); // ~250 px/s
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(gates().where((g) => g['hold'] == true), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('with the setting off nothing is sent', (tester) async {
      seed(scrollAware: false);
      final controller = ScrollController();
      await tester.pumpWidget(feed(controller: controller));
      await tester.pumpAndSettle();
      controller.jumpTo(1000);
      await tester.pumpAndSettle();
      expect(gates(), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets(
        'a recycled slot keeps its ad and takes it back without a new request',
        (tester) async {
      seed(scrollAware: true);
      final controller = ScrollController();
      await tester.pumpWidget(feed(controller: controller));
      await tester.pumpAndSettle();
      controller.jumpTo(1000);
      await tester.pumpAndSettle();
      expect(count('loadBannerAd'), 1);
      final adId =
          (calls.firstWhere((c) => c.method == 'loadBannerAd').arguments
              as Map)['adId'];

      // Far enough that ListView disposes the slot.
      controller.jumpTo(4000);
      await tester.pumpAndSettle();
      expect(find.byType(AudienzzBanner), findsNothing);
      expect(count('disposeAd'), 0, reason: 'parked, not disposed');
      expect(gates().last, {'adId': adId, 'hold': false, 'inZone': false},
          reason: 'native is told the slot is out of range');

      controller.jumpTo(1000);
      await tester.pumpAndSettle();
      expect(find.byType(AudienzzBanner), findsOneWidget);
      expect(count('loadBannerAd'), 1, reason: 'the parked ad came back');
      expect(gates().last['adId'], adId);
      expect(gates().last['inZone'], isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(count('disposeAd'), 1, reason: 'leaving the page disposes it');
    });

    testWidgets('a parked ad is disposed when its page goes away',
        (tester) async {
      seed(scrollAware: true);
      final controller = ScrollController();
      await tester.pumpWidget(feed(controller: controller));
      await tester.pumpAndSettle();
      controller.jumpTo(1000);
      await tester.pumpAndSettle();
      controller.jumpTo(4000);
      await tester.pumpAndSettle();
      expect(count('disposeAd'), 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(count('disposeAd'), 1);
    });

    testWidgets('with the setting off a recycled slot disposes its ad as before',
        (tester) async {
      seed(scrollAware: false);
      final controller = ScrollController();
      await tester.pumpWidget(feed(controller: controller));
      await tester.pumpAndSettle();
      controller.jumpTo(1000);
      await tester.pumpAndSettle();
      controller.jumpTo(4000);
      await tester.pumpAndSettle();
      expect(count('disposeAd'), 1);
      controller.jumpTo(1000);
      await tester.pumpAndSettle();
      expect(count('loadBannerAd'), 2);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  });
}
