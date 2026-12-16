import 'dart:io';
import 'dart:typed_data';

void writeFileBytes(String path, Uint8List bytes) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes);
}

void exitApp(int code) => exit(code);

String readConfigParam(String envKey, String queryKey, String fallback) {
  final procEnv = Platform.environment[envKey];
  if (procEnv != null && procEnv.isNotEmpty) return procEnv;
  switch (envKey) {
    case 'SHOT':
      const v = String.fromEnvironment('SHOT', defaultValue: '');
      return v.isNotEmpty ? v : fallback;
    case 'QUALITY':
      const v = String.fromEnvironment('QUALITY', defaultValue: '');
      return v.isNotEmpty ? v : fallback;
    case 'CAPTURE_OUT':
      const v = String.fromEnvironment('CAPTURE_OUT', defaultValue: '');
      return v.isNotEmpty ? v : fallback;
    case 'FLARE':
      const v = String.fromEnvironment('FLARE', defaultValue: '');
      return v.isNotEmpty ? v : fallback;
    default:
      return fallback;
  }
}

void registerWebHooks({
  required void Function(String shotName) onSetShot,
  required void Function(
    double px,
    double py,
    double pz,
    double tx,
    double ty,
    double tz,
    double fov,
  )
  onSetView,
  required Future<void> Function() onSettle,
  required Map<String, Object?> Function() onStats,
}) {}

void markWebReady() {}
