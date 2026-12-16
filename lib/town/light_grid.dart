import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as internal_gpu;

import 'town_manifest.dart';

// Spatial lantern grid for specular glints (`web/master/materials/lightgrid.js`).
// Encodes the top K merged lanterns per ground cell into an RGBA32F texture.

class TownLightGrid {
  TownLightGrid({
    required this.texture,
    required this.k,
    required this.cellSize,
    required this.x0,
    required this.z0,
    required this.nx,
    required this.nz,
    required this.strideTexels,
    required this.reachFalloff,
    required this.lightCount,
  });

  static const double glintH2 = 2.25;
  static const double glintFade = 2.0;

  final gpu.Texture texture;
  final int k;
  final double cellSize;
  final double x0;
  final double z0;
  final int nx;
  final int nz;
  final int strideTexels;
  final double reachFalloff;
  final int lightCount;

  static double _lum(List<double> l) =>
      0.2126 * l[3] + 0.7152 * l[4] + 0.0722 * l[5];

  static bool _alike(List<double> a, List<double> b) {
    final u = _lum(a) + 1e-6;
    final v = _lum(b) + 1e-6;
    final dr = (a[3] / u - b[3] / v).abs();
    final dg = (a[4] / u - b[4] / v).abs();
    final db = (a[5] / u - b[5] / v).abs();
    return math.max(dr, math.max(dg, db)) < 0.3;
  }

  static TownLightGrid build({
    required TownManifest manifest,
    required int k,
    required double mergeDist,
    double hdrNeon = 2.5,
  }) {
    final nk = hdrNeon / (manifest.signK > 0.0 ? manifest.signK : 1.0);
    final src = List<List<double>>.generate(manifest.lights.length, (i) {
      final l = manifest.lights[i];
      if (nk != 1.0 && manifest.signLightIndices.contains(i)) {
        return <double>[
          l[0],
          l[1],
          l[2],
          l[3] * nk,
          l[4] * nk,
          l[5] * nk,
          l[6],
          l[7],
        ];
      }
      return l;
    });

    final fitHalos = manifest.halos
        .where((h) => h.length > 7 && h[7] > 0.0)
        .toList();
    final strong = List<bool>.generate(src.length, (i) {
      final l = src[i];
      return fitHalos.any(
        (h) =>
            (h[0] - l[0]).abs() < 0.03 &&
            (h[1] - l[1]).abs() < 0.03 &&
            (h[2] - l[2]).abs() < 0.03,
      );
    });

    final order = List<int>.generate(src.length, (i) => i)
      ..sort((a, b) {
        final c = _lum(src[b]).compareTo(_lum(src[a]));
        return c != 0 ? c : a.compareTo(b);
      });

    final taken = Uint8List(src.length);
    final merged = <List<double>>[];
    for (final i in order) {
      if (taken[i] != 0) continue;
      final a = src[i];
      final m = List<double>.filled(8, 0.0);
      var sum = 0.0;
      for (final j in order) {
        if (taken[j] != 0) continue;
        final b = src[j];
        final dx = a[0] - b[0];
        final dy = a[1] - b[1];
        final dz = a[2] - b[2];
        if (math.sqrt(dx * dx + dy * dy + dz * dz) > mergeDist ||
            !_alike(a, b)) {
          continue;
        }
        if (j != i && strong[j]) continue;
        taken[j] = 1;
        final u = _lum(b) + 1e-6;
        sum += u;
        m[0] += b[0] * u;
        m[1] += b[1] * u;
        m[2] += b[2] * u;
        m[3] += b[3];
        m[4] += b[4];
        m[5] += b[5];
        if (b[6] > m[6]) m[6] = b[6];
        m[7] += b[7] * u;
      }
      m[0] /= sum;
      m[1] /= sum;
      m[2] /= sum;
      m[7] /= sum;
      merged.add(m);
    }

    final reach = manifest.reach;
    final rf = reach > 0.0 ? 1.0 / (reach * reach) : 0.0;
    var x0 = double.infinity;
    var z0 = double.infinity;
    var x1 = double.negativeInfinity;
    var z1 = double.negativeInfinity;
    for (final l in merged) {
      x0 = math.min(x0, l[0] - l[6]);
      x1 = math.max(x1, l[0] + l[6]);
      z0 = math.min(z0, l[2] - l[6]);
      z1 = math.max(z1, l[2] + l[6]);
    }
    if (!x0.isFinite) {
      x0 = -10.0;
      x1 = 10.0;
      z0 = -10.0;
      z1 = 10.0;
    }

    final g = math.max(1.25, math.max((x1 - x0) / 320.0, (z1 - z0) / 320.0));
    final nx = math.max(1, ((x1 - x0) / g).ceil());
    final nz = math.max(1, ((z1 - z0) / g).ceil());
    final wStride = 2 * k + 1;
    final data = Float32List(nx * wStride * nz * 4);
    final lum = Float64List.fromList(merged.map(_lum).toList());
    final list = Int32List(nx * nz * k)..fillRange(0, nx * nz * k, -1);
    final tau = Float32List(nx * nz);
    final row = <int>[];
    final best = <(double, int)>[];

    for (var iz = 0; iz < nz; iz++) {
      final cz0 = z0 + iz * g;
      row.clear();
      for (var i = 0; i < merged.length; i++) {
        if (merged[i][2] > cz0 - merged[i][6] &&
            merged[i][2] < cz0 + g + merged[i][6]) {
          row.add(i);
        }
      }
      for (var ix = 0; ix < nx; ix++) {
        final cx0 = x0 + ix * g;
        best.clear();
        for (final i in row) {
          final l = merged[i];
          final dx = math.max(cx0 - l[0], math.max(0.0, l[0] - cx0 - g));
          final dz = math.max(cz0 - l[2], math.max(0.0, l[2] - cz0 - g));
          final d2 = dx * dx + dz * dz + glintH2;
          final q = d2 / (l[6] * l[6]);
          final w = math.max(0.0, 1.0 - q * q);
          final e = lum[i] * w * w / d2 / (1.0 + d2 * rf);
          if (e > 0.0) best.add((e, i));
        }
        best.sort((a, b) {
          final c = b.$1.compareTo(a.$1);
          return c != 0 ? c : a.$2.compareTo(b.$2);
        });
        final cellIdx = iz * nx + ix;
        final nTake = math.min(k, best.length);
        for (var j = 0; j < nTake; j++) {
          list[cellIdx * k + j] = best[j].$2;
        }
        tau[cellIdx] = best.length > k ? best[k].$1 : 0.0;
      }
    }

    double at(int ix, int iz) =>
        (ix < 0 || iz < 0 || ix >= nx || iz >= nz) ? 0.0 : tau[iz * nx + ix];
    double corner(int cx, int cz) => math.max(
      math.max(at(cx - 1, cz - 1), at(cx, cz - 1)),
      math.max(at(cx - 1, cz), at(cx, cz)),
    );

    for (var iz = 0; iz < nz; iz++) {
      for (var ix = 0; ix < nx; ix++) {
        var o = (iz * nx + ix) * wStride * 4;
        data[o + 0] = corner(ix, iz);
        data[o + 1] = corner(ix + 1, iz);
        data[o + 2] = corner(ix, iz + 1);
        data[o + 3] = corner(ix + 1, iz + 1);
        o += 4;
        for (var j = 0; j < k; j++) {
          final li = list[(iz * nx + ix) * k + j];
          if (li >= 0) {
            final l = merged[li];
            data[o + 0] = l[0];
            data[o + 1] = l[1];
            data[o + 2] = l[2];
            data[o + 3] = l[6];
            data[o + 4] = l[3];
            data[o + 5] = l[4];
            data[o + 6] = l[5];
            data[o + 7] = l[7];
          } else {
            data[o + 0] = 0.0;
            data[o + 1] = -1e4;
            data[o + 2] = 0.0;
            data[o + 3] = 1.0;
            data[o + 4] = 0.0;
            data[o + 5] = 0.0;
            data[o + 6] = 0.0;
            data[o + 7] = 1.0;
          }
          o += 8;
        }
      }
    }

    final tex = internal_gpu.gpuContext.createTexture(
      internal_gpu.StorageMode.hostVisible,
      nx * wStride,
      nz,
      format: internal_gpu.PixelFormat.r32g32b32a32Float,
      enableRenderTargetUsage: false,
      enableShaderReadUsage: true,
    );
    tex.overwrite(ByteData.sublistView(data));

    return TownLightGrid(
      texture: tex,
      k: k,
      cellSize: g,
      x0: x0,
      z0: z0,
      nx: nx,
      nz: nz,
      strideTexels: wStride,
      reachFalloff: rf,
      lightCount: merged.length,
    );
  }
}
