@TestOn('vm')
library;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lantern_town/data/asset_store.dart';
import 'package:lantern_town/town/nav.dart';
import 'package:lantern_town/town/pvs_culling.dart';
import 'package:lantern_town/town/town_manifest.dart';
import 'package:vector_math/vector_math.dart' as vm;

void main() {
  late Map<String, dynamic> manifestJson;
  late Map<String, dynamic> pvsJson;

  setUpAll(() async {
    final store = TownAssetStore(cacheDir: 'assets_cache');
    addTearDown(store.dispose);
    manifestJson = await store.loadJson('manifest.json');
    pvsJson = await store.loadJson('pvs.json');
  });

  test('TownManifest parses all 113 cells, 50 layers, and 14 viewpoints', () {
    final m = TownManifest.parse(manifestJson);
    expect(m.chunks.length, 113);
    expect(m.layers.length, 50);
    expect(m.tex512Pages.length, 7);
    expect(m.shots.length, 14);
    expect(m.halos.isNotEmpty, isTrue);
    expect(m.flames.isNotEmpty, isTrue);
    expect(m.lights.isNotEmpty, isTrue);
    expect(m.gao.w, greaterThan(0));
    expect(m.gsh.file.isNotEmpty, isTrue);
    expect(m.shots.any((s) => s.name == '02_gate_view'), isTrue);
    expect(m.shots.any((s) => s.name == '05_fountain_close'), isTrue);
  });

  test('TownNav computes ground height, paving plane, and collision', () {
    final m = TownManifest.parse(manifestJson);
    final nav = TownNav.fromWalkData(m.rawWalkData);
    expect(nav.regions.isNotEmpty, isTrue);

    final pos = WalkPos(
      x: m.spawnPos[0],
      y: m.spawnPos[1],
      z: (m.spawnPos[2] - 1.65).clamp(0.0, 100.0),
    );
    nav.resolve(pos, pos.z);
    expect(pos.z.isFinite, isTrue);
    expect(nav.groundAt(pos.x, pos.y, pos.z), isNotNull);

    // Paving plane under gate viewpoint should be valid and below eye.
    final gate = m.shots.firstWhere((s) => s.name == '02_gate_view');
    final paving = nav.pavingUnder(gate.pos[0], gate.pos[2], -gate.pos[1]);
    expect(paving, isNotNull);
    expect(paving!, lessThan(gate.pos[2]));

    // Walking step resolves cleanly without NaN.
    final beforeX = pos.x;
    final beforeY = pos.y;
    nav.move(pos, 0.5, 0.5);
    expect(pos.x.isFinite && pos.y.isFinite && pos.z.isFinite, isTrue);
    expect(pos.x != beforeX || pos.y != beforeY, isTrue);
  });

  test('TownPvsCulling builds bitset visibility and frustum culls cells', () {
    final m = TownManifest.parse(manifestJson);
    final nav = TownNav.fromWalkData(m.rawWalkData);
    final cull = TownPvsCulling(
      chunks: m.chunks,
      nav: nav,
      pvsJson: pvsJson,
      bakedStamp: m.bakedStamp,
    );

    final gate = m.shots.firstWhere((s) => s.name == '02_gate_view');
    final cam = PerspectiveCamera(
      fovRadiansY: gate.fov * vm.degrees2Radians,
      fovNear: 0.08,
      fovFar: 1500.0,
      position: vm.Vector3(gate.pos[0], gate.pos[2], -gate.pos[1]),
      target: vm.Vector3(gate.target[0], gate.target[2], -gate.target[1]),
      up: vm.Vector3(0.0, 1.0, 0.0),
    );
    final vp = cam.getViewTransform(const Size2D(1600.0, 900.0));
    cull.prepareFrame(vp, cam.position);

    var visibleCount = 0;
    for (var i = 0; i < m.chunks.length; i++) {
      final c = m.chunks[i];
      if (cull.isChunkVisible(i, c.lo.bmin, c.lo.bmax)) {
        visibleCount++;
      }
    }
    expect(visibleCount, greaterThan(5));
    expect(visibleCount, lessThan(m.chunks.length));
  });
}
