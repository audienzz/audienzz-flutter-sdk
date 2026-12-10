import 'dart:convert';

import 'package:audienzz_sdk_flutter/audienzz_sdk_flutter.dart';
import 'package:audienzz_sdk_flutter/src/ad_instance_manager.dart';
import 'package:audienzz_sdk_flutter/src/constants/constants.dart';
import 'package:audienzz_sdk_flutter/src/message_codec/ad_message_codec.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// `AudienzzAnchorBanner`: Dart only decides WHEN a native anchor is docked
/// (its page is current) and hands it the ad config; native does the rest.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final codec = StandardMethodCodec(AdMessageCodec());
  final channel = MethodChannel(Constants.methodChannelName, codec);
  late List<MethodCall> calls;

  Future<void> nativeSays(String method, Object? arguments) =>
      messenger.handlePlatformMessage(
        Constants.methodChannelName,
        codec.encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );

  /// What Dart's pageImpression + the native echo do to the manager.
  Future<void> reportPage(String page) async {
    adInstanceManager.currentPage = page;
    await nativeSays('onPageImpression', {'name': page});
  }

  List<MethodCall> anchorCalls() =>
      calls.where((c) => c.method.contains('Anchor')).toList();

  Map<dynamic, dynamic> lastAttach() =>
      calls.lastWhere((c) => c.method == 'attachAnchor').arguments as Map;

  final configJson = {
    'id': '9001',
    'config': {'adType': 'banner', 'refreshTimeSeconds': 30},
    'gamConfig': {
      'adUnitPath': '/1234/anchor',
      'adSizes': ['320x50'],
    },
    'prebidConfig': {
      'placementId': 'pb-anchor',
      'adSizes': ['320x50'],
    },
    'anchorConfig': {
      'position': 'top',
      'control': 'close',
    },
  };

  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    adInstanceManager.currentPage = 'home';
    adInstanceManager.lastReportedPage = 'home';
    AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting(
      [RemoteAdConfiguration.fromJson(configJson)],
    );
  });

  tearDown(() {
    AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting(null);
    messenger.setMockMethodCallHandler(channel, null);
    adInstanceManager.currentPage = null;
    adInstanceManager.lastReportedPage = null;
  });

  test('the backend anchorConfig survives the config round trip', () {
    final config = RemoteAdConfiguration.fromJson(configJson);
    expect(config.anchorConfig, {'position': 'top', 'control': 'close'});
    expect(config.toJson()['anchorConfig'], configJson['anchorConfig']);
  });

  testWidgets('docks with the ad config and only the settings the app set',
      (tester) async {
    await tester.pumpWidget(
      const Center(child: AudienzzAnchorBanner(adConfigId: '9001')),
    );
    final args = lastAttach();
    expect(args['adConfigId'], '9001');
    expect(args['pageKey'], 'home');
    // Unset settings are left to the backend anchorConfig.
    expect(args.containsKey('position'), isFalse);
    expect(args.containsKey('control'), isFalse);
    expect(args.containsKey('collapsible'), isFalse);
    expect(args.containsKey('colors'), isFalse);
    expect(args.containsKey('slotTargeting'), isFalse);
    final sent = jsonDecode(args['adConfig'] as String) as Map;
    expect(sent['id'], '9001');
    expect(sent['anchorConfig'], configJson['anchorConfig']);
    // Takes no space in the app's layout.
    expect(tester.getSize(find.byType(AudienzzAnchorBanner)), Size.zero);
  });

  testWidgets('forwards settings and colors', (tester) async {
    adInstanceManager.currentPage = 'article-1';
    await tester.pumpWidget(const AudienzzAnchorBanner(
      adConfigId: '9001',
      position: AnchorPosition.top,
      controlStyle: AnchorControlStyle.close,
      collapsible: false,
      collapsibleMaxPerSession: 2,
      collapsibleMinIntervalSeconds: 300,
      pageKey: 'article-1',
      colors: AnchorColors(
        background: AnchorColor(light: '#FFFFFF', dark: '#000000'),
        icon: AnchorColor(light: '#E30613'),
      ),
    ));
    expect(lastAttach(), containsPair('position', 'top'));
    expect(lastAttach(), containsPair('control', 'close'));
    expect(lastAttach(), containsPair('collapsible', false));
    expect(lastAttach(), containsPair('collapsibleMaxPerSession', 2));
    expect(lastAttach(), containsPair('collapsibleMinIntervalSeconds', 300));
    expect(lastAttach(), containsPair('pageKey', 'article-1'));
    expect(lastAttach()['colors'], {
      'background': {'light': '#FFFFFF', 'dark': '#000000'},
      'icon': {'light': '#E30613'},
    });
  });

  testWidgets('forwards closeDuration and showAfterSeconds, only when set',
      (tester) async {
    await tester.pumpWidget(const AudienzzAnchorBanner(adConfigId: '9001'));
    expect(lastAttach().containsKey('closeDuration'), isFalse);
    expect(lastAttach().containsKey('showAfterSeconds'), isFalse);
    expect(lastAttach().containsKey('showAfterScrollPoints'), isFalse);

    await tester.pumpWidget(const AudienzzAnchorBanner(
      adConfigId: '9001',
      closeDuration: '24h',
      showAfterSeconds: 3,
    ));
    expect(lastAttach(), containsPair('closeDuration', '24h'));
    expect(lastAttach(), containsPair('showAfterSeconds', 3.0));
    expect(lastAttach().containsKey('showAfterScrollPoints'), isFalse);
  });

  testWidgets('scroll trigger: docks only after the reader scrolled that far',
      (tester) async {
    final controller = ScrollController();
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: ListView(
        controller: controller,
        children: [
          const AudienzzAnchorBanner(
            adConfigId: '9001',
            showAfterScrollPoints: 300,
          ),
          for (var i = 0; i < 50; i++) const SizedBox(height: 100),
        ],
      ),
    ));
    expect(anchorCalls(), isEmpty);
    controller.jumpTo(200);
    await tester.pump();
    expect(anchorCalls(), isEmpty);
    controller.jumpTo(320);
    await tester.pump();
    // Dart waited, so native shows at once.
    expect(lastAttach(), containsPair('showAfterScrollPoints', 0.0));
    expect(lastAttach(), containsPair('showAfterSeconds', 0.0));
  });

  testWidgets('scroll trigger from the backend, watched via scrollController',
      (tester) async {
    AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([
      RemoteAdConfiguration.fromJson({
        ...configJson,
        'anchorConfig': {'showAfterScrollPoints': 100, 'showAfterSeconds': 5},
      }),
    ]);
    final controller = ScrollController();
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(children: [
        ListView(
          controller: controller,
          children: [for (var i = 0; i < 50; i++) const SizedBox(height: 100)],
        ),
        AudienzzAnchorBanner(adConfigId: '9001', scrollController: controller),
      ]),
    ));
    expect(anchorCalls(), isEmpty);
    // The delay comes first.
    await tester.pump(const Duration(seconds: 5));
    expect(anchorCalls().map((c) => c.method), ['attachAnchor']);
  });

  testWidgets('scroll trigger without a Scrollable docks at once',
      (tester) async {
    await tester.pumpWidget(const AudienzzAnchorBanner(
      adConfigId: '9001',
      showAfterScrollPoints: 300,
    ));
    expect(lastAttach(), containsPair('showAfterScrollPoints', 0.0));
  });

  testWidgets('undocks while another page is current, docks again on return',
      (tester) async {
    await tester.pumpWidget(const AudienzzAnchorBanner(adConfigId: '9001'));
    expect(anchorCalls().map((c) => c.method), ['attachAnchor']);
    final id = lastAttach()['anchorId'];

    await reportPage('article');
    expect(anchorCalls().last.method, 'detachAnchor');
    expect((anchorCalls().last.arguments as Map)['anchorId'], id);

    await reportPage('home');
    expect(anchorCalls().map((c) => c.method),
        ['attachAnchor', 'detachAnchor', 'attachAnchor']);
  });

  testWidgets('stays docked on a repeat report of its own page',
      (tester) async {
    await tester.pumpWidget(const AudienzzAnchorBanner(adConfigId: '9001'));
    await reportPage('home');
    expect(anchorCalls().map((c) => c.method), ['attachAnchor']);
  });

  testWidgets('removing the widget undocks the anchor', (tester) async {
    await tester.pumpWidget(const AudienzzAnchorBanner(adConfigId: '9001'));
    await tester.pumpWidget(const SizedBox());
    expect(
        anchorCalls().map((c) => c.method), ['attachAnchor', 'detachAnchor']);
  });

  testWidgets('sends slot key-values and updates them without docking again',
      (tester) async {
    await tester.pumpWidget(const AudienzzAnchorBanner(
      adConfigId: '9001',
      slotTargeting: {
        'position': [' anchor_bottom '],
        'zone': ['home', ''],
      },
    ));
    expect(lastAttach()['slotTargeting'], {
      'position': ['anchor_bottom'],
      'zone': ['home'],
    });

    // Equal after normalising: nothing sent.
    await tester.pumpWidget(const AudienzzAnchorBanner(
      adConfigId: '9001',
      slotTargeting: {
        'position': ['anchor_bottom'],
        'zone': ['home'],
      },
    ));
    expect(anchorCalls().map((c) => c.method), ['attachAnchor']);

    await tester.pumpWidget(const AudienzzAnchorBanner(
      adConfigId: '9001',
      slotTargeting: {
        'position': ['anchor_top'],
      },
    ));
    // Removing the prop clears the keys it set.
    await tester.pumpWidget(const AudienzzAnchorBanner(adConfigId: '9001'));
    expect(anchorCalls().map((c) => c.method),
        ['attachAnchor', 'setAnchorSlotTargeting', 'setAnchorSlotTargeting']);
    final updates = anchorCalls()
        .where((c) => c.method == 'setAnchorSlotTargeting')
        .map((c) => (c.arguments as Map)['slotTargeting'])
        .toList();
    expect(updates, [
      {
        'position': ['anchor_top'],
      },
      <String, List<String>>{},
    ]);
  });

  testWidgets('new settings dock a new anchor', (tester) async {
    await tester.pumpWidget(const AudienzzAnchorBanner(adConfigId: '9001'));
    await tester.pumpWidget(const AudienzzAnchorBanner(
      adConfigId: '9001',
      position: AnchorPosition.top,
    ));
    expect(
        anchorCalls().map((c) => c.method), ['attachAnchor', 'attachAnchor']);
    expect(lastAttach(), containsPair('position', 'top'));
  });

  testWidgets('an anchor of a page that is not current waits for it',
      (tester) async {
    await tester.pumpWidget(
      const AudienzzAnchorBanner(adConfigId: '9001', pageKey: 'article-1'),
    );
    expect(anchorCalls(), isEmpty);
    await reportPage('article-1');
    expect(lastAttach(), containsPair('pageKey', 'article-1'));
  });

  testWidgets('a missing ad config reports a failure and docks nothing',
      (tester) async {
    AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([]);
    AdError? error;
    await tester.pumpWidget(AudienzzAnchorBanner(
      adConfigId: '9001',
      onAdFailedToLoad: (e) => error = e,
    ));
    expect(anchorCalls(), isEmpty);
    expect(error, isNotNull);
  });

  testWidgets('maps native events to the callbacks and sends setCollapsed',
      (tester) async {
    final events = <String>[];
    final controller = AudienzzAnchorController();
    await tester.pumpWidget(AudienzzAnchorBanner(
      adConfigId: '9001',
      controller: controller,
      onAdLoaded: (size) => events.add('loaded $size'),
      onAdFailedToLoad: (e) => events.add('failed ${e.code} ${e.message}'),
      onAdSizeChanged: (size) => events.add('size $size'),
      onCollapseChanged: (collapsed) => events.add('collapsed $collapsed'),
      onClose: () => events.add('close'),
      onAdClicked: () => events.add('clicked'),
      onAdImpression: () => events.add('impression'),
    ));
    final id = lastAttach()['anchorId'];
    Future<void> event(String name, [Map<String, Object?> extra = const {}]) =>
        nativeSays(
            'onAnchorEvent', {'anchorId': id, 'eventName': name, ...extra});

    await event('onAdLoaded', {'width': 402, 'height': 126.0});
    await event('onAdFailedToLoad', {'code': 3, 'message': 'No fill'});
    await event('onAdSizeChanged', {'width': 320, 'height': 50});
    await event('onCollapseChanged', {'collapsed': true});
    await event('onClose');
    await event('onAdClicked');
    await event('onAdImpression');
    // Another anchor's events are not this one's.
    await nativeSays(
        'onAnchorEvent', {'anchorId': id + 1000, 'eventName': 'onClose'});
    expect(events, [
      'loaded Size(402.0, 126.0)',
      'failed 3 No fill',
      'size Size(320.0, 50.0)',
      'collapsed true',
      'close',
      'clicked',
      'impression',
    ]);

    await controller.setCollapsed(true);
    expect(calls.last.method, 'setAnchorCollapsed');
    expect(calls.last.arguments, {'anchorId': id, 'collapsed': true});
  });

  group('inline', () {
    Future<void> event(Object? id, String name, Map<String, Object?> extra) =>
        nativeSays(
            'onAnchorEvent', {'anchorId': id, 'eventName': name, ...extra});

    Widget column(Widget anchor) => Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              const Expanded(child: SizedBox()),
              anchor,
              const SizedBox(height: 56), // the app's own bottom navigation
            ],
          ),
        );

    testWidgets('asks native for an inline anchor and hosts it in a view',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final heights = <double>[];
      await tester.pumpWidget(column(AudienzzAnchorBanner(
        adConfigId: '9001',
        inline: true,
        onInlineHeightChanged: heights.add,
      )));
      final args = lastAttach();
      expect(args['inline'], isTrue);
      final view = tester.widget<UiKitView>(find.byType(UiKitView));
      expect(view.viewType, Constants.anchorInlineViewName);
      expect(view.creationParams, args['anchorId']);
      // 0 high until the first ad.
      expect(tester.getSize(find.byType(AudienzzAnchorBanner)).height, 0);

      await event(args['anchorId'], 'onInlineHeightChanged', {'height': 84.0});
      await tester.pump();
      expect(tester.getSize(find.byType(AudienzzAnchorBanner)).height, 84);
      expect(heights, [84.0]);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('Android starts 1 px high so the platform view is created',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await tester.pumpWidget(column(
        const AudienzzAnchorBanner(adConfigId: '9001', inline: true),
      ));
      expect(find.byType(PlatformViewLink), findsOneWidget);
      expect(tester.getSize(find.byType(AudienzzAnchorBanner)).height, 1);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('docked by default: no platform view, no space',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await tester.pumpWidget(column(
        const AudienzzAnchorBanner(adConfigId: '9001'),
      ));
      expect(lastAttach().containsKey('inline'), isFalse);
      expect(find.byType(UiKitView), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('another page removes the view, its return brings it back',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await tester.pumpWidget(column(
        const AudienzzAnchorBanner(adConfigId: '9001', inline: true),
      ));
      await reportPage('article');
      await tester.pump();
      expect(find.byType(UiKitView), findsNothing);
      await reportPage('home');
      await tester.pump();
      expect(find.byType(UiKitView), findsOneWidget);
      expect(anchorCalls().map((c) => c.method),
          ['attachAnchor', 'detachAnchor', 'attachAnchor']);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('switching inline on docks again', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await tester.pumpWidget(column(
        const AudienzzAnchorBanner(adConfigId: '9001'),
      ));
      await tester.pumpWidget(column(
        const AudienzzAnchorBanner(adConfigId: '9001', inline: true),
      ));
      expect(lastAttach()['inline'], isTrue);
      expect(find.byType(UiKitView), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
