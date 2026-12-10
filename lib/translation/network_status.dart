import 'dart:io';

import 'package:flutter/services.dart';

/// Current network transport category used for cellular download confirmation.
enum NetworkConnectionType {
  wifi,
  cellular,
  other,
  none,
  unknown,
}

/// Abstraction over platform network transport probing.
abstract class NetworkStatusProvider {
  Future<NetworkConnectionType> currentConnectionType();
}

/// Queries Android/iOS native connectivity via [MethodChannel].
///
/// Falls back to [NetworkConnectionType.unknown] on unsupported platforms or
/// if the platform channel is unavailable.
class MethodChannelNetworkStatusProvider implements NetworkStatusProvider {
  MethodChannelNetworkStatusProvider({
    MethodChannel? channel,
    bool? isPlatformSupported,
  })  : _channel = channel ?? const MethodChannel('memojourney/network'),
        _isPlatformSupported =
            isPlatformSupported ?? (Platform.isAndroid || Platform.isIOS);

  final MethodChannel _channel;
  final bool _isPlatformSupported;

  @override
  Future<NetworkConnectionType> currentConnectionType() async {
    if (!_isPlatformSupported) {
      return NetworkConnectionType.unknown;
    }
    try {
      final raw = await _channel.invokeMethod<String>('getConnectionType');
      switch (raw) {
        case 'wifi':
          return NetworkConnectionType.wifi;
        case 'cellular':
          return NetworkConnectionType.cellular;
        case 'other':
          return NetworkConnectionType.other;
        case 'none':
          return NetworkConnectionType.none;
        default:
          return NetworkConnectionType.unknown;
      }
    } catch (_) {
      return NetworkConnectionType.unknown;
    }
  }
}
