import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart' as vm;

import 'nav.dart';
import 'town_manifest.dart';

// Frustum AABB culling + precomputed visibility sets (`web/master/culling.js`).

class TownPvsCulling {
  TownPvsCulling({
    required List<TownChunkDesc> chunks,
    required this.nav,
    Map<String, dynamic>? pvsJson,
    required int bakedStamp,
  }) : _chunks = chunks,
       _hidden = Uint8List(chunks.length) {
    if (pvsJson != null &&
        pvsJson['v'] == 1 &&
        (pvsJson['baked'] as num?)?.toInt() == bakedStamp) {
      final keys = (pvsJson['keys'] as List<dynamic>).cast<String>();
      final keyIndex = <String, int>{
        for (var i = 0; i < keys.length; i++) keys[i]: i,
      };
      final sqBytes = base64Decode(pvsJson['sq'] as String);
      final bits = base64Decode(pvsJson['bits'] as String);
      _pvsS = (pvsJson['s'] as num).toDouble();
      _pvsX0 = (pvsJson['x0'] as num).toDouble();
      _pvsY0 = (pvsJson['y0'] as num).toDouble();
      _pvsNx = (pvsJson['nx'] as num).toInt();
      _pvsNy = (pvsJson['ny'] as num).toInt();
      _pvsNb = (pvsJson['nb'] as num).toInt();
      _pvsZ = Float64List.fromList(
        (pvsJson['z'] as List<dynamic>)
            .map((v) => (v as num).toDouble())
            .toList(),
      );
      _pvsSq = sqBytes.buffer.asUint16List(
        sqBytes.offsetInBytes,
        sqBytes.lengthInBytes ~/ 2,
      );
      _pvsBits = bits;
      _chunkBit = Int32List.fromList(
        chunks.map((c) => keyIndex[c.key] ?? -1).toList(),
      );
      _hasPvs = true;
    }
  }

  static const double _cullPad = 0.5;
  static const double _eyeHeight = 1.65;

  final List<TownChunkDesc> _chunks;
  final TownNav nav;
  final Uint8List _hidden;
  final Float64List _planes = Float64List(16);
  final WalkPos _probe = WalkPos(x: 0.0, y: 0.0, z: 0.0);

  bool _hasPvs = false;
  double _pvsS = 1.0;
  double _pvsX0 = 0.0;
  double _pvsY0 = 0.0;
  int _pvsNx = 0;
  int _pvsNy = 0;
  int _pvsNb = 0;
  late Float64List _pvsZ;
  late Uint16List _pvsSq;
  late Uint8List _pvsBits;
  late Int32List _chunkBit;

  int _lastSquare = -1;
  int _hiddenCount = 0;

  int get hiddenCount => !_hasPvs ? 0 : (_lastSquare > 0 ? _hiddenCount : -1);

  void prepareFrame(vm.Matrix4 viewProjection, vm.Vector3 camPos) {
    final s = viewProjection.storage;
    // Left, right, bottom, top frustum planes from column-major VP.
    for (var k = 0; k < 4; k++) {
      final sign = (k & 1) != 0 ? -1.0 : 1.0;
      final row = k >> 1;
      for (var col = 0; col < 4; col++) {
        _planes[k * 4 + col] = s[col * 4 + 3] + sign * s[col * 4 + row];
      }
    }
    for (var k = 0; k < 16; k += 4) {
      final len = math.sqrt(
        _planes[k] * _planes[k] +
            _planes[k + 1] * _planes[k + 1] +
            _planes[k + 2] * _planes[k + 2],
      );
      _planes[k + 3] += _cullPad * len;
    }

    if (_hasPvs) {
      _updatePvs(camPos);
    }
  }

  void _updatePvs(vm.Vector3 camPos) {
    final x = camPos.x;
    final y = -camPos.z;
    final h = camPos.y;
    final i = ((x - _pvsX0) / _pvsS).floor();
    final j = ((y - _pvsY0) / _pvsS).floor();
    var e = (i >= 0 && j >= 0 && i < _pvsNx && j < _pvsNy)
        ? _pvsSq[j * _pvsNx + i]
        : 0;
    if (e > 0 && (h < _pvsZ[e * 2 - 2] || h > _pvsZ[e * 2 - 1])) {
      e = 0;
    }
    if (e > 0) {
      _probe.x = x;
      _probe.y = y;
      if (nav.resolve(_probe, h - _eyeHeight)) {
        final dx = _probe.x - x;
        final dy = _probe.y - y;
        if (dx * dx + dy * dy > 0.05 * 0.05) e = 0;
      }
    }
    if (e != _lastSquare) {
      _lastSquare = e;
      _hiddenCount = 0;
      final offset = (e - 1) * _pvsNb;
      for (var k = 0; k < _chunks.length; k++) {
        final b = _chunkBit[k];
        final isHidden =
            e > 0 &&
            b >= 0 &&
            (((_pvsBits[offset + (b >> 3)] >> (b & 7)) & 1) == 0);
        _hidden[k] = isHidden ? 1 : 0;
        if (isHidden) _hiddenCount++;
      }
    }
  }

  bool isChunkVisible(int chunkIdx, List<double> bmin, List<double> bmax) {
    if (_hasPvs && _lastSquare > 0 && _hidden[chunkIdx] != 0) {
      return false;
    }
    for (var k = 0; k < 16; k += 4) {
      final px = _planes[k];
      final py = _planes[k + 1];
      final pz = _planes[k + 2];
      final pw = _planes[k + 3];
      final vx = px > 0.0 ? bmax[0] : bmin[0];
      final vy = py > 0.0 ? bmax[1] : bmin[1];
      final vz = pz > 0.0 ? bmax[2] : bmin[2];
      if (px * vx + py * vy + pz * vz + pw < 0.0) {
        return false;
      }
    }
    return true;
  }
}
