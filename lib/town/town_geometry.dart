import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import '../data/glb_reader.dart';
import 'town_manifest.dart';

/// Pull and clipping for the reflection pass.
class TownPassOverrides {
  double pullAllX = 0.0;
  double pullAllY = 0.0;
  double clipEnabled = 0.0;
  double clipY = -1e6;
}

final VertexLayoutDescriptor kTownPacked20Layout = VertexLayoutDescriptor(
  buffers: const <VertexBufferDescriptor>[
    VertexBufferDescriptor(
      strideInBytes: 20,
      attributes: <VertexAttributeDescriptor>[
        VertexAttributeDescriptor(
          name: 'a_p0',
          format: gpu.VertexFormat.uint32x4,
          offsetInBytes: 0,
        ),
        VertexAttributeDescriptor(
          name: 'a_p1',
          format: gpu.VertexFormat.uint32,
          offsetInBytes: 16,
        ),
      ],
    ),
  ],
);

final VertexLayoutDescriptor kTownPacked24Layout = VertexLayoutDescriptor(
  buffers: const <VertexBufferDescriptor>[
    VertexBufferDescriptor(
      strideInBytes: 24,
      attributes: <VertexAttributeDescriptor>[
        VertexAttributeDescriptor(
          name: 'a_p0',
          format: gpu.VertexFormat.uint32x4,
          offsetInBytes: 0,
        ),
        VertexAttributeDescriptor(
          name: 'a_p1',
          format: gpu.VertexFormat.uint32x2,
          offsetInBytes: 16,
        ),
      ],
    ),
  ],
);

final VertexLayoutDescriptor kTownSkyLayout = VertexLayoutDescriptor(
  buffers: const <VertexBufferDescriptor>[
    VertexBufferDescriptor(
      strideInBytes: 12,
      attributes: <VertexAttributeDescriptor>[
        VertexAttributeDescriptor(
          name: 'a_pos',
          format: gpu.VertexFormat.float32x3,
          offsetInBytes: 0,
        ),
      ],
    ),
  ],
);

final VertexLayoutDescriptor kTownSpriteLayout = VertexLayoutDescriptor(
  buffers: const <VertexBufferDescriptor>[
    VertexBufferDescriptor(
      strideInBytes: 48,
      attributes: <VertexAttributeDescriptor>[
        VertexAttributeDescriptor(
          name: 'a_pos_size',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 0,
        ),
        VertexAttributeDescriptor(
          name: 'a_col_extra',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 16,
        ),
        VertexAttributeDescriptor(
          name: 'a_corner_misc',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 32,
        ),
      ],
    ),
  ],
);

class TownCellGeometry extends CustomGeometry {
  TownCellGeometry({
    required DecodedCellMesh mesh,
    required this.desc,
    required super.vertexShader,
    required this.manifest,
    required this.passOverrides,
    required this.pullM,
    required this.pullShare,
  }) : _kindByIndex = {
         for (final sub in desc.subMeshes)
           if (sub.indexCount > 0) sub.indexOffset: sub.kind,
       },
       super(
         layout: mesh.vertexStride == 24
             ? kTownPacked24Layout
             : kTownPacked20Layout,
       ) {
    uploadVertexStreams(
      [mesh.vertices],
      mesh.vertexCount,
      indices: mesh.indices,
      indexType: mesh.indexStride == 4 ? .int32 : .int16,
    );
    onBind = _bindCell;
    final bmin = vm.Vector3(desc.bmin[0], desc.bmin[1], desc.bmin[2]);
    final bmax = vm.Vector3(desc.bmax[0], desc.bmax[1], desc.bmax[2]);
    final center = (bmin + bmax) * 0.5;
    final radius = (bmax - bmin).length * 0.5;
    setLocalBounds(
      vm.Aabb3.minMax(bmin, bmax),
      vm.Sphere.centerRadius(center, radius),
    );
  }

  final TownLevelDesc desc;
  final Map<int, int> _kindByIndex;
  final TownManifest manifest;
  final TownPassOverrides passOverrides;
  final double pullM;
  final double pullShare;
  final _ubo = Float32List(48);
  late final _bytes = ByteData.sublistView(_ubo);

  void _bindCell(VertexUniforms uniforms) {
    _ubo.setRange(0, 16, uniforms.cameraTransform.storage);
    _ubo[16] = uniforms.cameraPosition.x;
    _ubo[17] = uniforms.cameraPosition.y;
    _ubo[18] = uniforms.cameraPosition.z;
    _ubo[19] = uniforms.depthBias;
    _ubo[20] = desc.minPos[0];
    _ubo[21] = desc.minPos[1];
    _ubo[22] = desc.minPos[2];
    _ubo[23] = desc.q;
    _ubo[24] = math.max(pullM, passOverrides.pullAllX);
    _ubo[25] = math.max(pullShare, passOverrides.pullAllY);
    _ubo[26] = manifest.uvRange;
    _ubo[27] = manifest.colourScale;
    _ubo[28] = manifest.paneR;
    _ubo[29] = manifest.dirMax;
    _ubo[30] = passOverrides.clipEnabled;
    _ubo[31] = passOverrides.clipY;
    _ubo[32] = (_kindByIndex[uniforms.firstIndex] ?? 0).toDouble();
    _ubo[33] = 0.0;
    _ubo[34] = 0.0;
    _ubo[35] = 0.0;

    uniforms.setUniformBlock('TownVertInfo', _bytes);
  }
}

class TownSkyGeometry extends CustomGeometry {
  TownSkyGeometry({
    required gpu.Shader vertexShaderRef,
    double radius = 600.0,
    int segX = 48,
    int segY = 24,
  }) : super(vertexShader: vertexShaderRef, layout: kTownSkyLayout) {
    final verts = <double>[];
    final idx = <int>[];
    for (var iy = 0; iy <= segY; iy++) {
      final v = iy / segY;
      final theta = v * math.pi;
      final sinT = math.sin(theta);
      final cosT = math.cos(theta);
      for (var ix = 0; ix <= segX; ix++) {
        final u = ix / segX;
        final phi = u * math.pi * 2.0;
        verts.add(-radius * math.cos(phi) * sinT);
        verts.add(radius * cosT);
        verts.add(radius * math.sin(phi) * sinT);
      }
    }
    final stride = segX + 1;
    for (var iy = 0; iy < segY; iy++) {
      for (var ix = 0; ix < segX; ix++) {
        final a = iy * stride + ix;
        final b = a + 1;
        final c = a + stride;
        final d = c + 1;
        // BackSide winding (visible from inside the sphere).
        if (iy != 0) {
          idx.addAll(<int>[a, b, d]);
        }
        if (iy != segY - 1) {
          idx.addAll(<int>[a, d, c]);
        }
      }
    }
    final vData = Float32List.fromList(verts);
    final iData = Uint16List.fromList(idx);
    uploadVertexStreams([vData], vData.length ~/ 3, indices: iData);
    onBind = _bindSky;
  }

  final _ubo = Float32List(32);
  late final _bytes = ByteData.sublistView(_ubo);

  void _bindSky(VertexUniforms uniforms) {
    _ubo.setRange(0, 16, uniforms.cameraTransform.storage);
    _ubo[16] = uniforms.cameraPosition.x;
    _ubo[17] = uniforms.cameraPosition.y;
    _ubo[18] = uniforms.cameraPosition.z;
    _ubo[19] = 0.0;
    uniforms.setUniformBlock('SkyVertInfo', _bytes);
  }
}

class TownSpriteGeometry extends CustomGeometry {
  TownSpriteGeometry({
    required gpu.Shader vertexShaderRef,
    required List<List<double>> rows,
    required this.isFlame,
  }) : super(vertexShader: vertexShaderRef, layout: kTownSpriteLayout) {
    // 4 vertices and 6 indices per billboard quad (small count: ~68 halos, ~30 flames).
    final count = rows.length;
    final vData = Float32List(math.max(1, count) * 4 * 12);
    final iData = Uint16List(math.max(1, count) * 6);
    const corners = <(double, double)>[
      (-0.5, -0.5),
      (0.5, -0.5),
      (0.5, 0.5),
      (-0.5, 0.5),
    ];

    for (var i = 0; i < count; i++) {
      final r = rows[i];
      final px = r[0];
      final py = r[1];
      final pz = r[2];
      final cr = r[3];
      final cg = r[4];
      final cb = r[5];
      final size = r[6];
      final p7 = r[7]; // halo: core; flame: glow
      final p8 = r[8]; // halo: towards; flame: speed
      final phase = (i * 0.61803) % 1.0;

      for (var c = 0; c < 4; c++) {
        final o = (i * 4 + c) * 12;
        final (cx, cy) = corners[c];
        vData[o + 0] = px;
        vData[o + 1] = py;
        vData[o + 2] = pz;
        vData[o + 3] = size;
        vData[o + 4] = cr;
        vData[o + 5] = cg;
        vData[o + 6] = cb;
        vData[o + 7] = p7;
        // Flame center sits at (0.5, 0.02) so quad extends upward from foot.
        vData[o + 8] = cx;
        vData[o + 9] = isFlame ? (cy + 0.48) : cy;
        vData[o + 10] = p8;
        vData[o + 11] = phase;
      }

      final baseV = i * 4;
      final io = i * 6;
      iData[io + 0] = baseV + 0;
      iData[io + 1] = baseV + 1;
      iData[io + 2] = baseV + 2;
      iData[io + 3] = baseV + 0;
      iData[io + 4] = baseV + 2;
      iData[io + 5] = baseV + 3;
    }

    uploadVertexStreams([vData], count * 4, indices: iData);
    onBind = _bindSprites;
  }

  final bool isFlame;
  final _ubo = Float32List(32);
  late final _bytes = ByteData.sublistView(_ubo);
  final vm.Vector3 _camRight = vm.Vector3(1.0, 0.0, 0.0);
  final vm.Vector3 _camUp = vm.Vector3(0.0, 1.0, 0.0);

  void setCameraBasis(vm.Vector3 right, vm.Vector3 up) {
    _camRight.setFrom(right);
    _camUp.setFrom(up);
  }

  void _bindSprites(VertexUniforms uniforms) {
    _ubo.setRange(0, 16, uniforms.cameraTransform.storage);
    _ubo[16] = uniforms.cameraPosition.x;
    _ubo[17] = uniforms.cameraPosition.y;
    _ubo[18] = uniforms.cameraPosition.z;
    _ubo[19] = isFlame ? 1.0 : 0.0;
    _ubo[20] = _camRight.x;
    _ubo[21] = _camRight.y;
    _ubo[22] = _camRight.z;
    _ubo[23] = 0.0;
    _ubo[24] = _camUp.x;
    _ubo[25] = _camUp.y;
    _ubo[26] = _camUp.z;
    _ubo[27] = 0.0;
    uniforms.setUniformBlock('SpriteVertInfo', _bytes);
  }
}
