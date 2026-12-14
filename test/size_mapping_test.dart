import 'package:audienzz_sdk_flutter/audienzz_sdk_flutter.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/fit_filter.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/size_mapping.dart';
import 'package:audienzz_sdk_flutter/src/entities/slot_targeting.dart';
import 'package:audienzz_sdk_flutter/src/utils/size_fit_filter.dart';
import 'package:flutter_test/flutter_test.dart';

/// `config.sizeMapping` (SIZE-MAPPING.md). Rotation-driven rebuilds are not
/// covered: the Flutter SDK resolves sizes once at construction and has no
/// rebuild-before-load logic.
void main() {
  const top = ['320x50'];
  final mappingJson = [
    {
      'minWidthDp': 0,
      'googleAdSizes': ['320x50', '300x250'],
      'prebidAdSizes': ['320x50', '300x250'],
    },
    {
      'minWidthDp': 970,
      'minHeightDp': 600,
      'googleAdSizes': ['970x250', '800x250', '728x90'],
      'prebidAdSizes': ['970x250', '800x250', '728x90'],
    },
    {
      'minWidthDp': 728,
      'googleAdSizes': ['800x250', '728x90'],
      'prebidAdSizes': ['800x250', '728x90'],
    },
  ];
  final mapping = SizeMapping.fromJson(mappingJson);

  List<String> names(List<AdSize> s) =>
      s.map((e) => '${e.width}x${e.height}').toList();

  SizePlan plan(double w, double h,
          {SizeMapping? m, FitFilter? fit, List<String> gam = top}) =>
      SizePlan.resolve(
        googleAdSizes: gam,
        prebidAdSizes: gam,
        sizeMapping: m,
        fitFilter: fit,
        space: FitSpace(width: w, viewportHeight: h),
      );

  group('parsing', () {
    test('unsorted input is sorted descending', () {
      expect(mapping!.rules.map((r) => r.minWidthDp), [970, 728, 0]);
    });
    test('absent, empty or non-list is off', () {
      expect(SizeMapping.fromJson(null), isNull);
      expect(SizeMapping.fromJson(const []), isNull);
      expect(SizeMapping.fromJson('x'), isNull);
    });
    test('malformed rules and sizes are dropped', () {
      final m = SizeMapping.fromJson([
        {
          'minWidthDp': -1,
          'googleAdSizes': ['320x50']
        },
        {
          'minWidthDp': 1.5,
          'googleAdSizes': ['320x50']
        },
        {
          'minWidthDp': '300',
          'googleAdSizes': ['320x50']
        },
        {
          'minWidthDp': 400,
          'googleAdSizes': ['bad', '0x50']
        },
        'rule',
        {
          'minWidthDp': 300,
          'minHeightDp': 500,
          'googleAdSizes': ['300x250', 'big', 7],
        },
      ])!;
      expect(m.rules, hasLength(1));
      expect(m.rules.single.minWidthDp, 300);
      expect(m.rules.single.minHeightDp, 500);
      expect(m.rules.single.googleAdSizes, ['300x250']);
      expect(m.rules.single.prebidAdSizes, isEmpty);
    });
    test('config round trip keeps the mapping, bad mapping never fails', () {
      RemoteAdConfiguration parse(Object? sm) =>
          RemoteAdConfiguration.fromJson({
            'id': 9,
            'config': {'adType': 'banner', 'sizeMapping': sm},
            'gamConfig': {'adUnitPath': '/1/u', 'adSizes': top},
            'prebidConfig': {'placementId': 'p', 'adSizes': top},
          });
      final c = parse(mappingJson);
      final decoded = RemoteAdConfiguration.fromJson(c.toJson());
      expect(
          decoded.config.sizeMapping!.toJson(), c.config.sizeMapping!.toJson());
      expect(parse({'a': 1}).config.sizeMapping, isNull);
      expect(parse(null).gamConfig.adUnitPath, '/1/u');
    });
  });

  test('invalid minHeightDp drops the rule, null counts as absent', () {
    final m = SizeMapping.fromJson([
      for (final h in [0, -5, 1.5, '600', true])
        {
          'minWidthDp': 970,
          'minHeightDp': h,
          'googleAdSizes': ['970x250']
        },
      {
        'minWidthDp': 728,
        'minHeightDp': null,
        'googleAdSizes': ['728x90']
      },
      {
        'minWidthDp': 0,
        'googleAdSizes': [' 320x50', '320x50 ', '320X50']
      },
      {
        'minWidthDp': 1,
        'googleAdSizes': ['320x50', '1.5x2', '-1x5', '0x1']
      },
    ])!;
    expect(m.rules.map((r) => r.minWidthDp), [728, 1]);
    expect(m.rules.first.minHeightDp, isNull);
    expect(m.rules.last.googleAdSizes, ['320x50']);
  });

  group('rule selection', () {
    test('boundary: slotWidth == minWidthDp matches, one less does not', () {
      expect(plan(728, 400, m: mapping).matchedRule!.minWidthDp, 728);
      expect(plan(727, 400, m: mapping).matchedRule!.minWidthDp, 0);
      expect(plan(970, 600, m: mapping).matchedRule!.minWidthDp, 970);
    });
    test('minHeightDp miss falls through to the next rule', () {
      final p = plan(1000, 599, m: mapping);
      expect(p.matchedRule!.minWidthDp, 728);
      expect(names(p.googleSizes), ['800x250', '728x90']);
    });
    test('no rule matches: top-level lists', () {
      final m = SizeMapping.fromJson([
        {
          'minWidthDp': 728,
          'googleAdSizes': ['728x90']
        },
      ]);
      final p = plan(400, 800, m: m, gam: ['320x50', '300x250']);
      expect(p.matchedRule, isNull);
      expect(names(p.googleSizes), ['320x50', '300x250']);
    });
    test('mapping with the fit filter off uses the rule as is', () {
      final p = plan(1180, 820, m: mapping);
      expect(names(p.googleSizes), ['970x250', '800x250', '728x90']);
      expect(names(p.prebidSizes), ['970x250', '800x250', '728x90']);
    });
    test('fit filter then removes sizes from the chosen rule', () {
      // 1000x700: 970 rule; 0.35 * 700 = 245, so 970x250/800x250 are too tall.
      final p = plan(1000, 700,
          m: mapping, fit: const FitFilter(maxHeightRatio: 0.35));
      expect(p.matchedRule!.minWidthDp, 970);
      expect(names(p.googleSizes), ['728x90']);
    });
    test('unmeasured window: no rule, top-level lists', () {
      expect(plan(0, 0, m: mapping).matchedRule, isNull);
    });
  });

  group('empty lists in a rule', () {
    final m = SizeMapping.fromJson([
      {
        'minWidthDp': 500,
        'googleAdSizes': ['468x60']
      },
      {
        'minWidthDp': 0,
        'prebidAdSizes': ['320x50']
      },
    ]);
    test('empty Prebid list: GAM only', () {
      final p = plan(600, 800, m: m);
      expect(names(p.googleSizes), ['468x60']);
      expect(p.prebidSizes, isEmpty);
    });
    test('empty GAM list: no GAM size (no request)', () {
      final p = plan(400, 800, m: m);
      expect(p.googleSizes, isEmpty);
      expect(names(p.prebidSizes), ['320x50']);
    });
  });

  group('key-values', () {
    Map<String, List<String>> kv(double w, {SizeMapping? m, FitFilter? fit}) {
      final space = FitSpace(width: w, viewportHeight: 800);
      return SizePlan.keyValues(
        fitFilter: fit,
        sizeMapping: m,
        matchedRule: plan(w, 800, m: m).matchedRule,
        space: space,
      );
    }

    test('au_sm with the matched rule, au_bp unchanged', () {
      expect(kv(733, m: mapping), {
        'au_bp': ['730'],
        'au_sm': ['728'],
      });
      expect(kv(393, m: mapping), {
        'au_bp': ['390'],
        'au_sm': ['0'],
      });
    });
    test('no match: au_bp only; fit filter alone: au_bp only', () {
      final m = SizeMapping.fromJson([
        {
          'minWidthDp': 728,
          'googleAdSizes': ['728x90']
        },
      ]);
      expect(kv(393, m: m), {
        'au_bp': ['390'],
      });
      expect(kv(393, fit: const FitFilter()), {
        'au_bp': ['390'],
      });
    });
    test('both off or unmeasured: nothing', () {
      expect(kv(393), isEmpty);
      expect(kv(0, m: mapping), isEmpty);
    });
  });

  group('RemoteBannerAd (test window)', () {
    tearDown(
        () => AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting(null));

    RemoteBannerAd build(List<Object?> sm) {
      AudienzzRemoteConfig.instance.setAdUnitConfigsForTesting([
        RemoteAdConfiguration.fromJson({
          'id': 'slot',
          'config': {'adType': 'banner', 'sizeMapping': sm},
          'gamConfig': {
            'adUnitPath': '/1/u',
            'adSizes': ['320x50']
          },
          'prebidConfig': {
            'placementId': 'p',
            'adSizes': ['320x50']
          },
        }),
      ]);
      return RemoteBannerAd(
        configId: 'slot',
        onAdLoaded: (_) {},
        onAdFailedToLoad: (_, __) {},
      );
    }

    test('mapping without fitFilter sets sizes, au_sm and au_bp', () {
      TestWidgetsFlutterBinding.ensureInitialized();
      final space = FitSpace.current();
      expect(space.width, greaterThan(0));
      final ad = build([
        {
          'minWidthDp': 0,
          'googleAdSizes': ['300x250'],
        },
      ]);
      expect(names(ad.sizes.toList()), ['300x250']);
      expect(ad.prebidSizes, isNull);
      expect(ad.headerBidding, isFalse);
      expect(ad.sdkSlotTargeting['au_sm'], ['0']);
      expect(
          ad.sdkSlotTargeting['au_bp'], [SizeFitFilter.breakpointValue(space)]);
      expect(ad.slotTargeting.containsKey('au_bp'), isFalse,
          reason: 'the SDK layer, not the app slot key-values');
    });

    test('the app and the ad config cannot set the SDK-owned keys', () {
      expect(
        SlotTargeting.merge(
          {
            'au_bp': ['1'],
            'position': ['top'],
          },
          {
            'au_sm': ['2'],
          },
        ),
        {
          'position': ['top'],
        },
      );
    });
  });
}
