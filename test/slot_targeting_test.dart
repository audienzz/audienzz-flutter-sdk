import 'dart:async';

import 'package:audienzz_sdk_flutter/src/ads/implementation/remote_banner_ad.dart';
import 'package:audienzz_sdk_flutter/src/ads/implementation/remote_interstitial_ad.dart';
import 'package:audienzz_sdk_flutter/src/constants/constants.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_configuration.dart';
import 'package:audienzz_sdk_flutter/src/entities/slot_targeting.dart';
import 'package:audienzz_sdk_flutter/src/message_codec/ad_message_codec.dart';
import 'package:audienzz_sdk_flutter/src/remote_config/audienzz_remote_config.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Per-ad key-values: the ad config's `targeting` with the app's on top, sent
/// to the plugins as `slotTargeting`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  RemoteAdConfiguration parse({Object? targeting, bool set = false}) =>
      RemoteAdConfiguration.fromJson({
        'id': 'slot',
        'config': {'adType': 'banner'},
        'gamConfig': {
          'adUnitPath': '/1234/unit',
          'adSizes': ['300x250'],
        },
        'prebidConfig': {
          'placementId': 'placement',
          'adSizes': ['300x250'],
        },
        if (set) 'targeting': targeting,
      });

  tearDown(
    () => AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting(null),
  );

  group('ad config', () {
    test('takes strings and lists of strings, drops the rest', () {
      final config = parse(
        set: true,
        targeting: {
          'position': 'wideboard_3',
          'zone': ['a', 1, 'b'],
          'n': 5,
          'o': {'x': 1},
          'e': <String>[],
        },
      );
      expect(config.targeting, {
        'position': ['wideboard_3'],
        'zone': ['a', 'b'],
      });
    });

    test('missing or malformed never fails the config', () {
      for (final raw in <Object?>[null, 'position=x', 1, <String, dynamic>{}]) {
        final config = parse(set: true, targeting: raw);
        expect(config.targeting, isNull, reason: '$raw');
        expect(config.gamConfig.adUnitPath, '/1234/unit', reason: '$raw');
      }
      expect(parse().targeting, isNull);
    });

    test('the cached copy keeps it', () {
      final cached = RemoteAdConfiguration.fromJson(
        parse(set: true, targeting: {'position': 'wideboard_3'}).toJson(),
      );
      expect(cached.targeting, {
        'position': ['wideboard_3'],
      });
    });
  });

  test('the app and the ad config add up on a key both set', () {
    expect(
      SlotTargeting.merge(
        {
          'position': ['config'],
          'zone': ['home'],
        },
        {
          'position': ['app'],
          ' ': ['x'],
          'blank': [' '],
        },
      ),
      {
        'position': ['config', 'app'],
        'zone': ['home'],
      },
    );
  });

  test('a value both set is sent once', () {
    expect(
      SlotTargeting.merge(
        {
          'position': ['wideboard_3'],
        },
        {
          'position': ['top', 'wideboard_3'],
        },
      ),
      {
        'position': ['wideboard_3', 'top'],
      },
    );
    expect(SlotTargeting.merge(null, {'k': ['v']}), {'k': ['v']});
    expect(SlotTargeting.merge({'k': ['v']}, null), {'k': ['v']});
  });

  group('plugins', () {
    late List<MethodCall> calls;

    setUp(() {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final channel = MethodChannel(
        Constants.methodChannelName,
        StandardMethodCodec(AdMessageCodec()),
      );
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    });

    Future<Map<dynamic, dynamic>> bannerArgs(
      Map<String, List<String>>? slotTargeting,
    ) async {
      final ad = RemoteBannerAd(
        configId: 'slot',
        onAdLoaded: (_) {},
        onAdFailedToLoad: (_, __) {},
        slotTargeting: slotTargeting,
      );
      await ad.load();
      await ad.dispose();
      return calls.singleWhere((c) => c.method == 'loadBannerAd').arguments
          as Map;
    }

    test('a remote banner sends config and app key-values together', () async {
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([
        parse(set: true, targeting: {'position': 'wideboard_3', 'zone': 'a'}),
      ]);
      final args = await bannerArgs({
        'zone': ['b'],
      });
      expect(args['slotTargeting'], {
        'position': ['wideboard_3'],
        'zone': ['a', 'b'],
      });
    });

    test('absent when there are none, so an older plugin is unchanged',
        () async {
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([parse()]);
      expect((await bannerArgs(null)).containsKey('slotTargeting'), isFalse);
    });

    test('a remote interstitial sends them too', () async {
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([
        parse(set: true, targeting: {'position': 'interstitial'}),
      ]);
      final ad = RemoteInterstitialAd(
        configId: 'slot',
        onAdLoaded: (_) {},
        onAdFailedToLoad: (_, __) {},
      );
      // The load waits for the native ad; only its arguments matter here.
      unawaited(ad.load().catchError((Object _) {}));
      await Future<void>.delayed(Duration.zero);
      final args =
          calls.singleWhere((c) => c.method == 'loadInterstitialAd').arguments
              as Map;
      expect(args['slotTargeting'], {
        'position': ['interstitial'],
      });
    });
  });
}
