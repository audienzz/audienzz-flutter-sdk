import 'package:audienzz_sdk_flutter/src/entities/remote_config/android_config.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/ios_config.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/ortb.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/prebid_server.dart';

class RemotePublisherConfiguration {
  const RemotePublisherConfiguration({
    required this.id,
    required this.prebidServer,
    required this.ortb,
    this.sdkId,
    this.android,
    this.ios,
    this.ppidEnabled,
    this.smartRefreshV2,
    this.analyticsBatchSize,
    this.mediationExclEnabled,
  });

  factory RemotePublisherConfiguration.fromJson(Map<String, dynamic> json) {
    return RemotePublisherConfiguration(
      id: json['id'] as int,
      sdkId: _readSdkId(json['sdkId']),
      prebidServer: PrebidServer.fromJson(
        json['prebidServer'] as Map<String, dynamic>,
      ),
      ortb: Ortb.fromJson(json['ortb'] as Map<String, dynamic>),
      android: json['android'] != null
          ? AndroidConfig.fromJson(json['android'] as Map<String, dynamic>)
          : null,
      ios: json['ios'] != null
          ? IosConfig.fromJson(json['ios'] as Map<String, dynamic>)
          : null,
      ppidEnabled: json['ppidEnabled'] as bool?,
      smartRefreshV2: json['smartRefreshV2'] as bool?,
      analyticsBatchSize: _readBatchSize(json['analyticsBatchSize']),
      // A wrong type means absent: it must never break config decoding.
      mediationExclEnabled: json['mediationExclEnabled'] is bool
          ? json['mediationExclEnabled'] as bool
          : null,
    );
  }

  /// A string or a number; blank or anything else → null.
  static String? _readSdkId(Object? value) {
    final text = value is String
        ? value.trim()
        : value is int
            ? '$value'
            : null;
    return text == null || text.isEmpty ? null : text;
  }

  static int? _readBatchSize(Object? value) {
    final number = value is int
        ? value
        : value is String
            ? int.tryParse(value.trim())
            : null;
    return number != null && number > 0 ? number.clamp(1, 15) : null;
  }

  /// Backend delivery limit. Native defaults to 10 and caps it at 15.
  final int? analyticsBatchSize;

  final int id;

  /// The id analytics reports as `sdk_id`. Absent from older configs → the id
  /// the app passed.
  final String? sdkId;
  final PrebidServer prebidServer;
  final Ortb ortb;
  final AndroidConfig? android;
  final IosConfig? ios;

  /// Master backend switch for Publisher Provided Identifiers. `false` suppresses every PPID,
  /// including one the app supplied through [PpidManager.setPublisherPpid] — it is a per-publisher
  /// privacy switch, not a preference. Absent/null → enabled.
  final bool? ppidEnabled;

  /// Backend selection of the smart-refresh viewport gate. `true` selects the
  /// v2 directional rule, `false` or absent keeps the legacy v1 threshold.
  /// A local override set through
  /// [AudienzzSdkFlutter.setSmartRefreshV2Enabled] takes precedence.
  final bool? smartRefreshV2;

  /// Backend switch for `au_mediationExcl=1` (own campaigns served above AdX
  /// and the GAM floors). `false` → native never sends the key for this
  /// publisher. Absent/null → enabled.
  final bool? mediationExclEnabled;

  Map<String, dynamic> toJson() => {
        'id': id,
        if (sdkId != null) 'sdkId': sdkId,
        'prebidServer': prebidServer.toJson(),
        'ortb': ortb.toJson(),
        if (android != null) 'android': android!.toJson(),
        if (ios != null) 'ios': ios!.toJson(),
        if (ppidEnabled != null) 'ppidEnabled': ppidEnabled,
        if (smartRefreshV2 != null) 'smartRefreshV2': smartRefreshV2,
        if (analyticsBatchSize != null)
          'analyticsBatchSize': analyticsBatchSize,
        if (mediationExclEnabled != null)
          'mediationExclEnabled': mediationExclEnabled,
      };
}
