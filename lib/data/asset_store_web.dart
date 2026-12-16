import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

// Fetches LanternTown baked assets over HTTP on web (`?data=` overrides base URL).

class TownAssetStore {
  TownAssetStore({String? remoteBaseUrl, String? cacheDir})
    : remoteBaseUrl = remoteBaseUrl ?? _resolveBaseUrl();

  final String remoteBaseUrl;
  final http.Client _client = http.Client();
  final Map<String, Future<Uint8List>> _inflight =
      <String, Future<Uint8List>>{};

  static String _resolveBaseUrl() {
    final qp = Uri.base.queryParameters['data'];
    if (qp != null && qp.isNotEmpty) {
      return qp.endsWith('/') ? qp.substring(0, qp.length - 1) : qp;
    }
    const envUrl = String.fromEnvironment(
      'LANTERN_TOWN_DATA',
      defaultValue: '',
    );
    if (envUrl.isNotEmpty) return envUrl;
    return 'https://zalo.github.io/LanternTown/out/web/_next';
  }

  Future<Uint8List> loadBytes(String fileName, {int? version}) {
    return _inflight.putIfAbsent(fileName, () async {
      try {
        final suffix = version != null ? '?v=$version' : '';
        final uri = Uri.parse('$remoteBaseUrl/$fileName$suffix');
        final response = await _client.get(uri);
        if (response.statusCode != 200) {
          throw Exception('HTTP ${response.statusCode} fetching $uri');
        }
        return response.bodyBytes;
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
