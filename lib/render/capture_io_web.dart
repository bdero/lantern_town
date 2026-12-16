import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

void writeFileBytes(String path, Uint8List bytes) {}

void exitApp(int code) {}

String readConfigParam(String envKey, String queryKey, String fallback) {
  final q = Uri.base.queryParameters[queryKey];
  if (q != null && q.isNotEmpty) return q;
  return fallback;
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
}) {
  globalContext.setProperty(
    '__ltSetShot'.toJS,
    ((JSString name) => onSetShot(name.toDart)).toJS,
  );
  globalContext.setProperty(
    '__ltSetView'.toJS,
    ((
          JSNumber px,
          JSNumber py,
          JSNumber pz,
          JSNumber tx,
          JSNumber ty,
          JSNumber tz,
          JSNumber fov,
        ) => onSetView(
          px.toDartDouble,
          py.toDartDouble,
          pz.toDartDouble,
          tx.toDartDouble,
          ty.toDartDouble,
          tz.toDartDouble,
          fov.toDartDouble,
        ))
        .toJS,
  );
  globalContext.setProperty('__ltSettle'.toJS, (() => onSettle().toJS).toJS);
  globalContext.setProperty('__ltStats'.toJS, (() => onStats().jsify()).toJS);
}

void markWebReady() {
  globalContext.setProperty('__ltReady'.toJS, true.toJS);
}
