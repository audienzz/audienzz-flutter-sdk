import 'package:audienzz_sdk_flutter/src/entities/ad_size.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/fit_filter.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_configuration.dart';
import 'package:audienzz_sdk_flutter/src/utils/size_fit_filter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const candidates = [
    AdSize(width: 320, height: 50),
    AdSize(width: 300, height: 250),
    AdSize(width: 728, height: 90),
    AdSize(width: 800, height: 250),
    AdSize(width: 970, height: 250),
  ];
  const standard = FitFilter(maxHeightRatio: 0.35, minWidthRatio: 0.5);

  List<String> fit(double width, double height,
          [FitFilter? settings = standard]) =>
      SizeFitFilter.filter(
        candidates,
        settings,
        FitSpace(width: width, viewportHeight: height),
      ).map((s) => '${s.width}x${s.height}').toList();

  group('filter (acceptance table of the ticket)', () {
    test('iPhone portrait', () => expect(fit(393, 852), ['320x50', '300x250']));
    test('phone landscape keeps only the leaderboard',
        () => expect(fit(852, 393), ['728x90']));
    test(
        'tablet portrait', () => expect(fit(820, 1180), ['728x90', '800x250']));
    test('tablet landscape',
        () => expect(fit(1180, 820), ['728x90', '800x250', '970x250']));
    test('min width keeps a small size that is the only fit', () {
      expect(
        SizeFitFilter.filter(
          const [
            AdSize(width: 320, height: 50),
            AdSize(width: 970, height: 250)
          ],
          standard,
          const FitSpace(width: 800, viewportHeight: 1000),
        ),
        const [AdSize(width: 320, height: 50)],
      );
    });
    test('nothing fits', () => expect(fit(280, 852), isEmpty));
    test('without ratios only the width counts',
        () => expect(fit(393, 300, const FitFilter()), ['320x50', '300x250']));
    test('off or unmeasured leaves the list alone', () {
      expect(fit(300, 500, null), hasLength(5));
      expect(fit(0, 0), hasLength(5));
    });
    test('breakpoint rounds down to ten', () {
      expect(
          SizeFitFilter.breakpointValue(
              const FitSpace(width: 393, viewportHeight: 852)),
          '390');
      expect(
          SizeFitFilter.breakpointValue(
              const FitSpace(width: 1180, viewportHeight: 820)),
          '1180');
    });
  });

  group('config parsing', () {
    RemoteAdConfiguration parse(Object? fitFilter) =>
        RemoteAdConfiguration.fromJson({
          'id': 9,
          'config': {
            'adType': 'banner',
            if (fitFilter != null) 'fitFilter': fitFilter,
          },
          'gamConfig': {
            'adUnitPath': '/1/unit',
            'adSizes': ['320x50', '300x250'],
          },
          'prebidConfig': {
            'placementId': 'p',
            'adSizes': ['320x50', '300x250'],
          },
        });

    test('absent block is off',
        () => expect(parse(null).config.fitFilter, isNull));
    test('block is read', () {
      expect(
        parse({'maxHeightRatio': 0.35, 'minWidthRatio': 0.5}).config.fitFilter,
        const FitFilter(maxHeightRatio: 0.35, minWidthRatio: 0.5),
      );
    });
    test('out of range or malformed ratios are dropped, not fatal', () {
      expect(
        parse({'maxHeightRatio': 1.5, 'minWidthRatio': 'half'})
            .config
            .fitFilter,
        const FitFilter(),
      );
      final config = parse('yes');
      expect(config.config.fitFilter, isNull);
      expect(config.gamConfig.adUnitPath, '/1/unit');
    });
    test('cache round trip keeps the block', () {
      final original = parse({'maxHeightRatio': 0.35});
      final decoded = RemoteAdConfiguration.fromJson(original.toJson());
      expect(decoded.config.fitFilter, original.config.fitFilter);
    });
  });
}
