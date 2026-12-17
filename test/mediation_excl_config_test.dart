import 'package:audienzz_sdk_flutter/src/ad_instance_manager.dart';
import 'package:audienzz_sdk_flutter/src/constants/constants.dart';
import 'package:audienzz_sdk_flutter/src/entities/initialization_status.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_publisher_configuration.dart';
import 'package:audienzz_sdk_flutter/src/message_codec/ad_message_codec.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// `mediationExclEnabled` turns `au_mediationExcl=1` off per publisher. Flutter fetches the
/// publisher config in Dart, so native never sees it: it has to survive parsing and be forwarded
/// at initialize. Absent must stay absent, so native applies its default (enabled).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> config([Object? value, bool present = false]) => {
        'id': 1,
        'prebidServer': {
          'url': 'https://example.test',
          'accountId': 1,
          'statusUrl': 'https://example.test/status',
        },
        'ortb': <String, dynamic>{},
        if (present) 'mediationExclEnabled': value,
      };

  test('absent or a wrong type parses as null, false and true are kept', () {
    expect(RemotePublisherConfiguration.fromJson(config()).mediationExclEnabled,
        isNull);
    expect(
        RemotePublisherConfiguration.fromJson(config('no', true))
            .mediationExclEnabled,
        isNull);
    expect(
        RemotePublisherConfiguration.fromJson(config(false, true))
            .mediationExclEnabled,
        isFalse);
    final round = RemotePublisherConfiguration.fromJson(
        RemotePublisherConfiguration.fromJson(config(true, true)).toJson());
    expect(round.mediationExclEnabled, isTrue);
  });

  group('the initialize payload', () {
    final codec = StandardMethodCodec(AdMessageCodec());
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(
        MethodChannel(Constants.methodChannelName, codec),
        (call) async {
          calls.add(call);
          return InitializationStatus.success;
        },
      );
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(
        MethodChannel(Constants.methodChannelName, codec),
        null,
      );
    });

    test('forwards mediationExclEnabled', () async {
      await adInstanceManager.initialize(
          companyId: '1', mediationExclEnabled: false);
      final args = calls.single.arguments as Map<Object?, Object?>;
      expect(args['mediationExclEnabled'], isFalse);
    });

    test('omits it when the backend said nothing', () async {
      await adInstanceManager.initialize(companyId: '1');
      final args = calls.single.arguments as Map<Object?, Object?>;
      expect(args.containsKey('mediationExclEnabled'), isFalse);
    });
  });
}
