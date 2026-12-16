import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import '../data/asset_store.dart';
import '../data/glb_reader.dart';
import 'pvs_culling.dart';
import 'town_geometry.dart';
import 'town_manifest.dart';

// Layer bitmasks for multi-view rendering.
const int kLayerMain = 1 << 0;
const int kLayerMirror = 1 << 1;
const int kLayerWet = 1 << 2;

class TownMaterialSet {
  const TownMaterialSet({
    required this.opaquePlain,
    required this.opaqueFine,
    required this.glass,
    required this.water,
    required this.fall,
    required this.leaves,
    required this.vertPacked20,
    required this.vertPacked24,
  });

  final Material opaquePlain;
  final Material opaqueFine;
  final Material glass;
  final Material water;
  final Material fall;
  final Material leaves;
  final gpu.Shader vertPacked20;
  final gpu.Shader vertPacked24;

  Material mainMaterialFor(int kind, bool isFine) => switch (kind) {
    0 => isFine ? opaqueFine : opaquePlain,
    1 => glass,
    2 => water,
    3 => fall,
    4 => leaves,
    _ => opaquePlain,
  };
}

class _LoadedLevel {
  _LoadedLevel({required this.desc, required this.mainNodes});

  final TownLevelDesc desc;
  final List<Node> mainNodes;
}

class _CellState {
  _CellState({required this.index, required this.desc});

  final int index;
  final TownChunkDesc desc;
  final Map<String, _LoadedLevel> loaded = <String, _LoadedLevel>{};
  final Set<String> loading = <String>{};
  String activeLevel = 'lo';
  bool visibleThisFrame = true;
}

class TownLodStats {
  const TownLodStats({
    required this.loCount,
    required this.midCount,
    required this.nearCount,
    required this.fineCount,
    required this.pendingLoads,
    required this.hiddenPvs,
    required this.fineRadius,
  });

  final int loCount;
  final int midCount;
  final int nearCount;
  final int fineCount;
  final int pendingLoads;
  final int hiddenPvs;
  final double fineRadius;
}

/// Manages all 113 town cells, base `lo` loading, on-demand `mid`/`near`/`fine`
/// streaming, PVS + frustum culling, and `fineR` distance tracking.
class TownLevels {
  TownLevels({
    required this.scene,
    required this.manifest,
    required this.store,
    required this.materials,
    required this.passOverrides,
    required this.culling,
    required this.tier,
  }) : _cells = List<_CellState>.generate(
         manifest.chunks.length,
         (i) => _CellState(index: i, desc: manifest.chunks[i]),
       );

  final Scene scene;
  final TownManifest manifest;
  final TownAssetStore store;
  final TownMaterialSet materials;
  final TownPassOverrides passOverrides;
  final TownPvsCulling culling;
  TownQualityTier tier;

  final List<_CellState> _cells;
  int _inflightCount = 0;
  double fineRadius = 0.0;
  bool _disposed = false;

  static const int _maxConcurrentFetches = 4;

  /// Loads all 113 `lo` cells from `base.glb` and adds them to [scene].
  Future<void> loadBase({void Function(double progress)? onProgress}) async {
    final bytes = await store.loadBytes(
      manifest.baseGlbFile,
      version: manifest.bakedStamp,
    );
    final glb = BakedGlb.parse(bytes);
    for (var i = 0; i < _cells.length; i++) {
      if (_disposed) return;
      final cell = _cells[i];
      final decoded = glb.decode(cell.desc.key, 'lo');
      if (decoded != null) {
        final level = _mountLevel(cell, cell.desc.lo, decoded, isLo: true);
        cell.loaded['lo'] = level;
        cell.activeLevel = 'lo';
      }
      if ((i & 7) == 7 || i == _cells.length - 1) {
        onProgress?.call((i + 1) / _cells.length);
        // Yield briefly so the loading progress bar stays responsive.
        await Future<void>.delayed(Duration.zero);
      }
    }
  }

  /// Keep detail fixed through cuts and camera moves.
  Future<void> loadFilmDetail() async {
    for (final cell in _cells) {
      final desc = cell.desc.fine ?? cell.desc.near ?? cell.desc.mid;
      if (desc == null) continue;
      final bytes = await store.loadBytes(
        desc.glbFile!,
        version: manifest.bakedStamp,
      );
      final mesh = BakedGlb.parse(bytes).decode(cell.desc.key, desc.level);
      if (mesh == null) throw StateError('Missing ${desc.glbFile}');
      final detail = _mountLevel(cell, desc, mesh, isLo: false);
      cell.loaded[desc.level] = detail;
      cell.activeLevel = desc.level;
      for (final node in cell.loaded['lo']!.mainNodes) {
        node.layers = kLayerMirror;
      }
      for (final node in detail.mainNodes) {
        node.layers = kLayerMain;
      }
    }
    fineRadius = tier.fineDist;
  }

  _LoadedLevel _mountLevel(
    _CellState cell,
    TownLevelDesc desc,
    DecodedCellMesh decoded, {
    required bool isLo,
  }) {
    final isFine = desc.isFine;
    final vertShader = isFine ? materials.vertPacked24 : materials.vertPacked20;
    final pullM = isLo ? 0.06 : 0.0;
    final pullShare = isLo ? 0.0005 : 0.0;

    final geometry = TownCellGeometry(
      mesh: decoded,
      desc: desc,
      vertexShader: vertShader,
      manifest: manifest,
      passOverrides: passOverrides,
      pullM: pullM,
      pullShare: pullShare,
    );
    final mainNodes = <Node>[];
    for (var s = 0; s < desc.subMeshes.length; s++) {
      final sub = desc.subMeshes[s];
      if (sub.indexCount == 0) continue;
      final range = MeshDrawSelection(
        firstIndex: sub.indexOffset,
        indexCount: sub.indexCount,
      );
      final mainMat = materials.mainMaterialFor(sub.kind, isFine);
      final primitive = MeshPrimitive(geometry, mainMat)
        ..drawSelector = (_) => range;
      final mainNode = Node(name: '${cell.desc.key}:${desc.level}:$s')
        ..addComponent(MeshComponent(Mesh.primitives(primitives: [primitive])))
        ..frustumCulled = false
        ..layers = isLo ? (kLayerMain | kLayerMirror) : 0;
      scene.root.add(mainNode);
      mainNodes.add(mainNode);
    }

    return _LoadedLevel(desc: desc, mainNodes: mainNodes);
  }

  String _desiredLevelFor(TownChunkDesc desc, double dist) {
    if (tier.topLevel == 'fine' && desc.fine != null && dist <= tier.fineDist) {
      return 'fine';
    }
    if ((tier.topLevel == 'fine' || tier.topLevel == 'near') &&
        desc.near != null &&
        dist <= tier.nearDist) {
      return 'near';
    }
    if (desc.mid != null && dist <= tier.midDist) {
      return 'mid';
    }
    return 'lo';
  }

  double _distToBox(TownLevelDesc d, vm.Vector3 camPos) {
    final dx = math.max(
      d.bmin[0] - camPos.x,
      math.max(0.0, camPos.x - d.bmax[0]),
    );
    final dy = math.max(
      d.bmin[1] - camPos.y,
      math.max(0.0, camPos.y - d.bmax[1]),
    );
    final dz = math.max(
      d.bmin[2] - camPos.z,
      math.max(0.0, camPos.z - d.bmax[2]),
    );
    return math.sqrt(dx * dx + dy * dy + dz * dz);
  }

  /// Updates active LODs, queues background streaming, and applies PVS + frustum culling.
  void update(vm.Matrix4 viewProjection, vm.Vector3 camPos) {
    culling.prepareFrame(viewProjection, camPos);
    final toFetch = <(double dist, _CellState cell, TownLevelDesc desc)>[];
    var minNonFineDist = tier.fineDist;

    for (var i = 0; i < _cells.length; i++) {
      final cell = _cells[i];
      final lo = cell.desc.lo;
      final dist = _distToBox(lo, camPos);
      final visible = culling.isChunkVisible(i, lo.bmin, lo.bmax);
      cell.visibleThisFrame = visible;

      final want = _desiredLevelFor(cell.desc, dist);
      // Pick the best already-loaded level up to `want`.
      String chosen = 'lo';
      const order = <String>['lo', 'mid', 'near', 'fine'];
      final wantIdx = order.indexOf(want);
      for (var k = wantIdx; k >= 0; k--) {
        if (cell.loaded.containsKey(order[k])) {
          chosen = order[k];
          break;
        }
      }
      cell.activeLevel = chosen;

      if (chosen != 'fine' && visible) {
        final dXz = math.max(
          0.0,
          math.sqrt(
            math.pow(
                  math.max(
                    lo.bmin[0] - camPos.x,
                    math.max(0.0, camPos.x - lo.bmax[0]),
                  ),
                  2,
                ) +
                math.pow(
                  math.max(
                    lo.bmin[2] - camPos.z,
                    math.max(0.0, camPos.z - lo.bmax[2]),
                  ),
                  2,
                ),
          ),
        );
        if (dXz < minNonFineDist) minNonFineDist = dXz;
      }

      // Queue fetch if desired level is not loaded yet.
      if (want != chosen && !cell.loading.contains(want)) {
        final targetDesc = cell.desc.levelByName(want);
        if (targetDesc != null && targetDesc.glbFile != null) {
          toFetch.add((visible ? dist : dist + 40.0, cell, targetDesc));
        }
      }

      // Apply layer masks for every loaded level of this cell.
      for (final entry in cell.loaded.entries) {
        final lvlName = entry.key;
        final lvl = entry.value;
        final isActive = visible && lvlName == chosen;
        final mirrorBit = lvlName == 'lo' ? kLayerMirror : 0;
        final mainMask = (isActive ? kLayerMain : 0) | mirrorBit;
        for (final node in lvl.mainNodes) {
          node.layers = mainMask;
        }
      }
    }

    fineRadius = minNonFineDist;

    if (toFetch.isNotEmpty && _inflightCount < _maxConcurrentFetches) {
      toFetch.sort((a, b) => a.$1.compareTo(b.$1));
      for (final item in toFetch) {
        if (_inflightCount >= _maxConcurrentFetches) break;
        _startFetch(item.$2, item.$3);
      }
    }
  }

  /// Waits until all cells visible from [camPos] reach their desired LOD (used for
  /// initial frame settle and deterministic shot capture).
  Future<void> settle(
    vm.Matrix4 viewProjection,
    vm.Vector3 camPos, {
    double maxDist = 45.0,
    int maxSteps = 200,
  }) async {
    for (var step = 0; step < maxSteps; step++) {
      if (_disposed) return;
      update(viewProjection, camPos);
      var waiting = false;
      for (final cell in _cells) {
        final d = _distToBox(cell.desc.lo, camPos);
        if (!cell.visibleThisFrame || d > maxDist) continue;
        final want = _desiredLevelFor(cell.desc, d);
        if (!cell.loaded.containsKey(want) &&
            cell.desc.levelByName(want)?.glbFile != null) {
          waiting = true;
          break;
        }
      }
      if (!waiting && _inflightCount == 0) break;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    update(viewProjection, camPos);
  }

  void _startFetch(_CellState cell, TownLevelDesc desc) {
    final file = desc.glbFile;
    if (file == null) return;
    cell.loading.add(desc.level);
    _inflightCount++;
    store
        .loadBytes(file, version: manifest.bakedStamp)
        .then((bytes) {
          if (_disposed) return;
          final glb = BakedGlb.parse(bytes);
          final decoded = glb.decode(cell.desc.key, desc.level);
          if (decoded != null) {
            cell.loaded[desc.level] = _mountLevel(
              cell,
              desc,
              decoded,
              isLo: false,
            );
          }
        })
        .catchError((Object _) {
          // Transient fetch failure: will retry on next update.
        })
        .whenComplete(() {
          cell.loading.remove(desc.level);
          _inflightCount--;
        });
  }

  TownLodStats computeStats() {
    var lo = 0;
    var mid = 0;
    var near = 0;
    var fine = 0;
    var pending = 0;
    for (final c in _cells) {
      pending += c.loading.length;
      if (!c.visibleThisFrame) continue;
      switch (c.activeLevel) {
        case 'lo':
          lo++;
        case 'mid':
          mid++;
        case 'near':
          near++;
        case 'fine':
          fine++;
      }
    }
    return TownLodStats(
      loCount: lo,
      midCount: mid,
      nearCount: near,
      fineCount: fine,
      pendingLoads: pending,
      hiddenPvs: culling.hiddenCount,
      fineRadius: fineRadius,
    );
  }

  void dispose() {
    _disposed = true;
  }
}
