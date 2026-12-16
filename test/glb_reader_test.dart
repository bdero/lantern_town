@TestOn('vm')
library;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lantern_town/data/asset_store.dart';
import 'package:lantern_town/data/glb_reader.dart';

void main() {
  test(
    'decodes base.glb c_-1_2:lo byte-for-byte identical to meshoptimizer',
    () async {
      final store = TownAssetStore(cacheDir: 'assets_cache');
      addTearDown(store.dispose);
      final glb = BakedGlb.parse(await store.loadBytes('base.glb'));
      expect(glb.entries.length, equals(113));

      final mesh = glb.decode('c_-1_2', 'lo')!;
      expect(mesh.vertexCount, equals(23442));
      expect(mesh.vertexStride, equals(20));
      expect(mesh.indexCount, equals(41409));
      expect(mesh.indexStride, equals(2));
      expect(
        sha256.convert(mesh.vertices).toString(),
        equals(
          '97ee1b9d3ab71a2de17bbd9f3358eb256b3ee42a07902bd3503eb75a82cd4944',
        ),
      );
      expect(
        sha256.convert(mesh.indices).toString(),
        equals(
          'aceca353b41e48d8975d8dc7cd6676d797d8996443678f8c746483a9cbebae42',
        ),
      );
    },
  );

  test(
    'decodes f_c_-1_2.glb c_-1_2:fine byte-for-byte identical to meshoptimizer',
    () async {
      final store = TownAssetStore(cacheDir: 'assets_cache');
      addTearDown(store.dispose);
      final glb = BakedGlb.parse(await store.loadBytes('f_c_-1_2.glb'));

      final mesh = glb.decode('c_-1_2', 'fine')!;
      expect(mesh.vertexCount, equals(237011));
      expect(mesh.vertexStride, equals(24));
      expect(mesh.indexCount, equals(632043));
      expect(mesh.indexStride, equals(4));
      expect(
        sha256.convert(mesh.vertices).toString(),
        equals(
          '12aad0b24cb8e02c306d837056bce801684bb21a3fcc6370ccb7baa1e86804b3',
        ),
      );
      expect(
        sha256.convert(mesh.indices).toString(),
        equals(
          '8e00a210ae3c2c0a20e04198ff571cc94a6d92c087f803655499a0bb87294881',
        ),
      );
    },
  );
}
