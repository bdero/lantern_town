import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

// Fetches LanternTown baked assets with a local disk cache.

class TownAssetStore {
  TownAssetStore({
    this.remoteBaseUrl = 'https://zalo.github.io/LanternTown/out/web/_next',
    String? cacheDir,
  }) : _cacheDir = cacheDir ?? _resolveDefaultCacheDir();

  final String remoteBaseUrl;
  final String _cacheDir;
  final http.Client _client = http.Client();
  final Map<String, Future<Uint8List>> _inflight =
      <String, Future<Uint8List>>{};

  static String _resolveDefaultCacheDir() {
    const envDir = String.fromEnvironment(
      'LANTERN_TOWN_DATA',
      defaultValue: '',
    );
    if (envDir.isNotEmpty) return envDir;
    if (Directory('assets_cache').existsSync()) return 'assets_cache';
    return '${Directory.systemTemp.path}/lantern_town_cache';
  }

  Future<Uint8List> loadBytes(String fileName, {int? version}) {
    if (!RegExp(r'^[a-zA-Z0-9_-]+\.[a-zA-Z0-9]+$').hasMatch(fileName)) {
      throw FormatException('Invalid town asset name', fileName);
    }
    return _inflight.putIfAbsent(fileName, () async {
      try {
        final cacheFile = File('$_cacheDir/$fileName');
        if (await cacheFile.exists()) {
          final bytes = await cacheFile.readAsBytes();
          if (bytes.isNotEmpty) return bytes;
        }
        final suffix = version != null ? '?v=$version' : '';
        final uri = Uri.parse('$remoteBaseUrl/$fileName$suffix');
        final response = await _client.get(uri);
        if (response.statusCode != 200) {
          throw HttpException('HTTP ${response.statusCode} fetching $uri');
        }
        final bytes = response.bodyBytes;
        try {
          await cacheFile.parent.create(recursive: true);
          final tmp = File(
            '${cacheFile.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
          );
          await tmp.writeAsBytes(bytes, flush: true);
          await tmp.rename(cacheFile.path);
        } catch (_) {
          // Cache write failure is non-fatal.
        }
        return bytes;
      } finally {
        _inflight.remove(fileName);
      }
    });
  }

  Future<Map<String, dynamic>> loadJson(String fileName, {int? version}) async {
    final bytes = await loadBytes(fileName, version: version);
    return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  }

  void dispose() {
    _client.close();
  }
}
