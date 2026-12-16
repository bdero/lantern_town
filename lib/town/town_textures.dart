import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as internal_gpu;

import '../data/asset_store.dart';
import 'town_manifest.dart';

// Procedural noise texture, 50-layer sRGB+height Texture2DArray, normal+roughness
// Texture2DArray, and combined ground AO + shadow mipmapped map.

final Float32List _srgbToLin = () {
  final t = Float32List(256);
  for (var i = 0; i < 256; i++) {
    final s = i / 255.0;
    t[i] = s <= 0.04045
        ? s / 12.92
        : math.pow((s + 0.055) / 1.055, 2.4).toDouble();
  }
  return t;
}();

final Uint8List _linToSrgb = () {
  final t = Uint8List(4096);
  for (var i = 0; i < 4096; i++) {
    final l = i / 4095.0;
    final s = l <= 0.0031308
        ? l * 12.92
        : 1.055 * math.pow(l, 1.0 / 2.4).toDouble() - 0.055;
    t[i] = (s * 255.0 + 0.5).clamp(0.0, 255.0).toInt();
  }
  return t;
}();

Uint8List _downsampleRgba(
  Uint8List src,
  int w,
  int h, {
  required bool srgbRgb,
}) {
  final nw = math.max(1, w >> 1);
  final nh = math.max(1, h >> 1);
  final dst = Uint8List(nw * nh * 4);
  for (var y = 0; y < nh; y++) {
    final sy0 = y * 2;
    final sy1 = math.min(h - 1, sy0 + 1);
    for (var x = 0; x < nw; x++) {
      final sx0 = x * 2;
      final sx1 = math.min(w - 1, sx0 + 1);
      final i00 = (sy0 * w + sx0) * 4;
      final i10 = (sy0 * w + sx1) * 4;
      final i01 = (sy1 * w + sx0) * 4;
      final i11 = (sy1 * w + sx1) * 4;
      final o = (y * nw + x) * 4;
      if (srgbRgb) {
        final r =
            0.25 *
            (_srgbToLin[src[i00]] +
                _srgbToLin[src[i10]] +
                _srgbToLin[src[i01]] +
                _srgbToLin[src[i11]]);
        final g =
            0.25 *
            (_srgbToLin[src[i00 + 1]] +
                _srgbToLin[src[i10 + 1]] +
                _srgbToLin[src[i01 + 1]] +
                _srgbToLin[src[i11 + 1]]);
        final b =
            0.25 *
            (_srgbToLin[src[i00 + 2]] +
                _srgbToLin[src[i10 + 2]] +
                _srgbToLin[src[i01 + 2]] +
                _srgbToLin[src[i11 + 2]]);
        dst[o] = _linToSrgb[(r * 4095.0 + 0.5).clamp(0.0, 4095.0).toInt()];
        dst[o + 1] = _linToSrgb[(g * 4095.0 + 0.5).clamp(0.0, 4095.0).toInt()];
        dst[o + 2] = _linToSrgb[(b * 4095.0 + 0.5).clamp(0.0, 4095.0).toInt()];
      } else {
        dst[o] = (src[i00] + src[i10] + src[i01] + src[i11] + 2) >> 2;
        dst[o + 1] =
            (src[i00 + 1] + src[i10 + 1] + src[i01 + 1] + src[i11 + 1] + 2) >>
            2;
        dst[o + 2] =
            (src[i00 + 2] + src[i10 + 2] + src[i01 + 2] + src[i11 + 2] + 2) >>
            2;
      }
      dst[o + 3] =
          (src[i00 + 3] + src[i10 + 3] + src[i01 + 3] + src[i11 + 3] + 2) >> 2;
    }
  }
  return dst;
}

int _mipCountFor(int w, int h) =>
    math.max(1, internal_gpu.Texture.fullMipCount(w, h));

Future<({Uint8List rgba, int width, int height})> decodeImageStraightRgba(
  Uint8List encodedBytes,
) async {
  final codec = await ui.instantiateImageCodec(encodedBytes);
  final frame = await codec.getNextFrame();
  final image = frame.image;
  try {
    final bd = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (bd == null) {
      throw StateError('Failed to extract rawStraightRgba bytes');
    }
    return (
      rgba: Uint8List.fromList(Uint8List.sublistView(bd, 0, bd.lengthInBytes)),
      width: image.width,
      height: image.height,
    );
  } finally {
    image.dispose();
    codec.dispose();
  }
}

/// Exact port of `makeNoiseTexture(256)` (`web/engine/materials.js`).
gpu.Texture createProceduralNoiseTexture({int size = 256}) {
  final data = Uint8List(size * size * 4);
  var seed = 1234567;
  double rnd() {
    seed = (seed * 1664525 + 1013904223) & 0xFFFFFFFF;
    return seed / 4294967296.0;
  }

  final acc = Float32List(size * size);
  for (var c = 0; c < 4; c++) {
    acc.fillRange(0, acc.length, 0.0);
    var amp = 1.0;
    for (var cells = 8; cells <= 64; cells *= 2) {
      final g = Float32List(cells * cells);
      for (var i = 0; i < g.length; i++) {
        g[i] = rnd();
      }
      final k = size / cells;
      for (var y = 0; y < size; y++) {
        final fy = y / k;
        final y0 = fy.floor();
        final ty = fy - y0;
        final sy = ty * ty * (3.0 - 2.0 * ty);
        final y1 = (y0 + 1) % cells;
        for (var x = 0; x < size; x++) {
          final fx = x / k;
          final x0 = fx.floor();
          final tx = fx - x0;
          final sx = tx * tx * (3.0 - 2.0 * tx);
          final x1 = (x0 + 1) % cells;
          final a = g[y0 * cells + x0];
          final b = g[y0 * cells + x1];
          final d = g[y1 * cells + x0];
          final e = g[y1 * cells + x1];
          acc[y * size + x] +=
              amp *
              (a + (b - a) * sx + (d - a) * sy + (a - b - d + e) * sx * sy);
        }
      }
      amp *= 0.5;
    }
    var lo = 1e9;
    var hi = -1e9;
    for (var i = 0; i < acc.length; i++) {
      if (acc[i] < lo) lo = acc[i];
      if (acc[i] > hi) hi = acc[i];
    }
    final inv = 255.0 / (hi - lo);
    for (var i = 0; i < acc.length; i++) {
      data[i * 4 + c] = ((acc[i] - lo) * inv).round().clamp(0, 255);
    }
  }

  final mips = _mipCountFor(size, size);
  final tex = internal_gpu.gpuContext.createTexture(
    internal_gpu.StorageMode.hostVisible,
    size,
    size,
    format: internal_gpu.PixelFormat.r8g8b8a8UNormInt,
    enableRenderTargetUsage: false,
    enableShaderReadUsage: true,
    mipLevelCount: mips,
  );
  var cur = data;
  var cw = size;
  var ch = size;
  for (var m = 0; m < mips; m++) {
    tex.overwrite(ByteData.sublistView(cur), mipLevel: m);
    if (m + 1 < mips) {
      cur = _downsampleRgba(cur, cw, ch, srgbRgb: false);
      cw = math.max(1, cw >> 1);
      ch = math.max(1, ch >> 1);
    }
  }
  return tex;
}

gpu.Texture createBlankTexture2D(List<int> rgba) {
  final tex = internal_gpu.gpuContext.createTexture(
    internal_gpu.StorageMode.hostVisible,
    1,
    1,
    format: internal_gpu.PixelFormat.r8g8b8a8UNormInt,
    enableRenderTargetUsage: false,
    enableShaderReadUsage: true,
  );
  tex.overwrite(ByteData.sublistView(Uint8List.fromList(rgba)));
  return tex;
}

gpu.Texture createBlankTexture2DArray(List<int> rgba, {int layers = 1}) {
  final tex = internal_gpu.gpuContext.createTexture(
    internal_gpu.StorageMode.hostVisible,
    1,
    1,
    format: internal_gpu.PixelFormat.r8g8b8a8UNormInt,
    textureType: internal_gpu.TextureType.texture2DArray,
    enableRenderTargetUsage: false,
    enableShaderReadUsage: true,
    layerCount: layers,
  );
  final px = Uint8List.fromList(rgba);
  for (var i = 0; i < layers; i++) {
    tex.overwrite(ByteData.sublistView(px), slice: i);
  }
  return tex;
}

/// Loads `tex512_0..6.webp` pages and slices them into a 50-layer mipmapped
/// `Texture2DArray` (`r8g8b8a8UNormIntSRGB` so RGB is hardware sRGB-decoded and
/// alpha relief height stays linear).
Future<gpu.Texture> loadLayerTextureArray({
  required TownAssetStore store,
  required TownManifest manifest,
  void Function(double progress)? onProgress,
}) async {
  final layerCount = manifest.layers.length;
  final tileSize = manifest.tex512Size;
  final cols = manifest.tex512Cols;
  final perPage = cols * manifest.tex512Rows;
  final mipCount = _mipCountFor(tileSize, tileSize);

  final tex = internal_gpu.gpuContext.createTexture(
    internal_gpu.StorageMode.hostVisible,
    tileSize,
    tileSize,
    format: internal_gpu.PixelFormat.r8g8b8a8UNormIntSRGB,
    textureType: internal_gpu.TextureType.texture2DArray,
    enableRenderTargetUsage: false,
    enableShaderReadUsage: true,
    mipLevelCount: mipCount,
    layerCount: layerCount,
  );

  final pageNames = manifest.tex512Pages;
  final pageBytes = await Future.wait(
    pageNames.map(
      (n) => store.loadBytes('$n.webp', version: manifest.bakedStamp),
    ),
  );

  final tileBuf = Uint8List(tileSize * tileSize * 4);
  for (var p = 0; p < pageBytes.length; p++) {
    final decoded = await decodeImageStraightRgba(pageBytes[p]);
    final pageW = decoded.width;
    final src = decoded.rgba;
    final startLayer = p * perPage;
    final endLayer = math.min(layerCount, startLayer + perPage);
    for (var layer = startLayer; layer < endLayer; layer++) {
      final k = layer - startLayer;
      final col = k % cols;
      final row = k ~/ cols;
      final ox = col * tileSize;
      final oy = row * tileSize;
      for (var y = 0; y < tileSize; y++) {
        final srcRowOff = ((oy + y) * pageW + ox) * 4;
        final dstRowOff = y * tileSize * 4;
        tileBuf.setRange(dstRowOff, dstRowOff + tileSize * 4, src, srcRowOff);
      }
      // Upload mip chain for this layer.
      var cur = tileBuf;
      var cw = tileSize;
      var ch = tileSize;
      for (var m = 0; m < mipCount; m++) {
        tex.overwrite(ByteData.sublistView(cur), mipLevel: m, slice: layer);
        if (m + 1 < mipCount) {
          cur = _downsampleRgba(cur, cw, ch, srgbRgb: true);
          cw = math.max(1, cw >> 1);
          ch = math.max(1, ch >> 1);
        }
      }
    }
    onProgress?.call((p + 1) / pageBytes.length);
  }
  return tex;
}

/// Loads `gao.png` + `gsh.webp` and combines them into a single mipmapped
/// `2400x2240` RGBA8 ground texture (`R=AO`, `G=height`, `B=sqrt(vis)`, `A=sqrt(fill)`).
Future<gpu.Texture> loadGroundMapsTexture({
  required TownAssetStore store,
  required TownManifest manifest,
}) async {
  final g = manifest.gao;
  final sh = manifest.gsh;
  final results = await Future.wait(<Future<Uint8List>>[
    store.loadBytes(g.file, version: manifest.bakedStamp),
    store.loadBytes(sh.file, version: manifest.bakedStamp),
  ]);
  final gaoImg = await decodeImageStraightRgba(results[0]);
  final gshImg = await decodeImageStraightRgba(results[1]);

  final w = gaoImg.width;
  final h = gaoImg.height;
  final combined = Uint8List(w * h * 4);
  final pGao = gaoImg.rgba;
  final pGsh = gshImg.rgba;
  for (var i = 0; i < combined.length; i += 4) {
    combined[i + 0] = pGao[i + 0];
    combined[i + 1] = pGao[i + 1];
    combined[i + 2] = pGsh[i + 0];
    combined[i + 3] = pGsh[i + 1];
  }

  final mips = _mipCountFor(w, h);
  final tex = internal_gpu.gpuContext.createTexture(
    internal_gpu.StorageMode.hostVisible,
    w,
    h,
    format: internal_gpu.PixelFormat.r8g8b8a8UNormInt,
    enableRenderTargetUsage: false,
    enableShaderReadUsage: true,
    mipLevelCount: mips,
  );
  var cur = combined;
  var cw = w;
  var ch = h;
  for (var m = 0; m < mips; m++) {
    tex.overwrite(ByteData.sublistView(cur), mipLevel: m);
    if (m + 1 < mips) {
      cur = _downsampleRgba(cur, cw, ch, srgbRgb: false);
      cw = math.max(1, cw >> 1);
      ch = math.max(1, ch >> 1);
    }
  }
  return tex;
}

/// Loads `n512_*.webp` normal + roughness maps into a mipmapped `Texture2DArray`.
Future<gpu.Texture?> loadNormalTextureArray({
  required TownAssetStore store,
  required TownManifest manifest,
}) async {
  final files = manifest.normalFiles;
  if (files.isEmpty) return null;
  final size = manifest.normalSize;
  final mips = _mipCountFor(size, size);
  final tex = internal_gpu.gpuContext.createTexture(
    internal_gpu.StorageMode.hostVisible,
    size,
    size,
    format: internal_gpu.PixelFormat.r8g8b8a8UNormInt,
    textureType: internal_gpu.TextureType.texture2DArray,
    enableRenderTargetUsage: false,
    enableShaderReadUsage: true,
    mipLevelCount: mips,
    layerCount: files.length,
  );

  final flatTile = Uint8List(size * size * 4);
  for (var i = 0; i < flatTile.length; i += 4) {
    flatTile[i + 0] = 128;
    flatTile[i + 1] = 128;
    flatTile[i + 2] = 153;
    flatTile[i + 3] = 255;
  }

  // Fetch in bounded batches of 4 to avoid saturating connections.
  for (var start = 0; start < files.length; start += 4) {
    final end = math.min(files.length, start + 4);
    final batch = await Future.wait(
      List<Future<Uint8List?>>.generate(end - start, (j) async {
        final name = files[start + j];
        if (name == null) return null;
        try {
          return await store.loadBytes(
            '$name.webp',
            version: manifest.bakedStamp,
          );
        } catch (_) {
          return null;
        }
      }),
    );
    for (var j = 0; j < batch.length; j++) {
      final slice = start + j;
      final encoded = batch[j];
      Uint8List pixels;
      if (encoded != null) {
        final decoded = await decodeImageStraightRgba(encoded);
        pixels = decoded.rgba;
      } else {
        pixels = flatTile;
      }
      var cur = pixels;
      var cw = size;
      var ch = size;
      for (var m = 0; m < mips; m++) {
        tex.overwrite(ByteData.sublistView(cur), mipLevel: m, slice: slice);
        if (m + 1 < mips) {
          cur = _downsampleRgba(cur, cw, ch, srgbRgb: false);
          cw = math.max(1, cw >> 1);
          ch = math.max(1, ch >> 1);
        }
      }
    }
  }
  return tex;
}
