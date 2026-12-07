import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_ad_config_data.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_gam_config.dart';
import 'package:audienzz_sdk_flutter/src/entities/remote_config/remote_prebid_config.dart';
import 'package:audienzz_sdk_flutter/src/entities/slot_targeting.dart';

class RemoteAdConfiguration {
  const RemoteAdConfiguration({
    required this.id,
    required this.config,
    required this.gamConfig,
    required this.prebidConfig,
    this.targeting,
    this.anchorConfig,
  });

  factory RemoteAdConfiguration.fromJson(Map<String, dynamic> json) {
    final idRaw = json['id'];
    final id = idRaw is int ? idRaw.toString() : idRaw as String;

    return RemoteAdConfiguration(
      id: id,
      config: RemoteAdConfigData.fromJson(
        json['config'] as Map<String, dynamic>,
      ),
      gamConfig: RemoteGamConfig.fromJson(
        json['gamConfig'] as Map<String, dynamic>,
      ),
      prebidConfig: RemotePrebidConfig.fromJson(
        json['prebidConfig'] as Map<String, dynamic>,
      ),
      targeting: SlotTargeting.fromJson(json['targeting']),
      anchorConfig: (json['anchorConfig'] as Map?)?.cast<String, dynamic>(),
    );
  }

  final String id;
  final RemoteAdConfigData config;
  final RemoteGamConfig gamConfig;
  final RemotePrebidConfig prebidConfig;

  /// Key-values for this placement (proposed backend field), sent with every
  /// auction of an ad built from this config. See [SlotTargeting].
  final Map<String, List<String>>? targeting;

  /// The backend's settings for an anchor ad (position, control, colors), read
  /// by the native anchor that `AudienzzAnchorBanner` docks. Kept as the raw
  /// JSON: Dart only hands it on, so a field the backend adds needs no release.
  final Map<String, dynamic>? anchorConfig;

  Map<String, dynamic> toJson() => {
        'id': id,
        'config': config.toJson(),
        'gamConfig': gamConfig.toJson(),
        'prebidConfig': prebidConfig.toJson(),
        if (targeting != null) 'targeting': targeting,
        if (anchorConfig != null) 'anchorConfig': anchorConfig,
      };
}
