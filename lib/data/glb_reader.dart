import 'dart:convert';
import 'dart:typed_data';

// ignore: implementation_imports
import 'package:scene3d/src/importer/src/gltf/meshopt_decoder.dart';
// ignore: implementation_imports
import 'package:scene3d/src/importer/src/gltf/types.dart';

// Reads LanternTown baked glTF 2.0 binaries (`base.glb`, `<m|n|r|f>_<cell>.glb`)
// and decodes their KHR_meshopt_compression vertex and index streams.

const int _kGlbMagic = 0x46546C67; // 'glTF'
const int _kJsonChunk = 0x4E4F534A; // 'JSON'
const int _kBinChunk = 0x004E4942; // 'BIN\0'

class GlbLevelEntry {
  const GlbLevelEntry({
    required this.cell,
    required this.level,
    required this.vertexOffset,
    required this.vertexByteLength,
    required this.vertexCount,
    required this.vertexStride,
    required this.indexOffset,
    required this.indexByteLength,
    required this.indexCount,
    required this.indexStride,
  });

  final String cell;
  final String level;
  final int vertexOffset;
  final int vertexByteLength;
  final int vertexCount;
  final int vertexStride;
  final int indexOffset;
  final int indexByteLength;
  final int indexCount;
  final int indexStride;
}

class DecodedCellMesh {
  const DecodedCellMesh({
    required this.vertices,
    required this.indices,
    required this.vertexCount,
    required this.vertexStride,
    required this.indexCount,
    required this.indexStride,
  });

  final Uint8List vertices;
  final Uint8List indices;
  final int vertexCount;
  final int vertexStride;
  final int indexCount;
  final int indexStride;
}

class BakedGlb {
  BakedGlb._({
    required this.binBytes,
    required this.entries,
    required this.bakedStamp,
  });

  final Uint8List binBytes;
  final Map<String, GlbLevelEntry> entries;
  final int? bakedStamp;

  static BakedGlb parse(Uint8List bytes) {
    if (bytes.length < 28) {
      throw const FormatException('GLB file truncated');
    }
    final dv = ByteData.sublistView(bytes);
    if (dv.getUint32(0, Endian.little) != _kGlbMagic ||
        dv.getUint32(4, Endian.little) != 2) {
      throw const FormatException('Invalid GLB header');
    }
    final jsonLen = dv.getUint32(12, Endian.little);
    if (dv.getUint32(16, Endian.little) != _kJsonChunk) {
      throw const FormatException('Missing GLB JSON chunk');
    }
    final binHeaderOff = 20 + jsonLen;
    if (bytes.length < binHeaderOff + 8) {
      throw const FormatException('Missing GLB BIN chunk header');
    }
    final binLen = dv.getUint32(binHeaderOff, Endian.little);
    if (dv.getUint32(binHeaderOff + 4, Endian.little) != _kBinChunk) {
      throw const FormatException('Invalid GLB BIN chunk type');
    }
    final binStart = binHeaderOff + 8;
    final binEnd = (binStart + binLen).clamp(binStart, bytes.length);
    final binBytes = Uint8List.sublistView(bytes, binStart, binEnd);

    final jsonMap =
        jsonDecode(utf8.decode(Uint8List.sublistView(bytes, 20, 20 + jsonLen)))
            as Map<String, dynamic>;

    int? bakedStamp;
    final scenes = jsonMap['scenes'] as List<dynamic>?;
    if (scenes != null && scenes.isNotEmpty) {
      final ex =
          (scenes[0] as Map<String, dynamic>)['extras']
              as Map<String, dynamic>?;
      final baked = ex?['baked'] as Map<String, dynamic>?;
      bakedStamp = (baked?['baked'] as num?)?.toInt();
    }

    final accessors = jsonMap['accessors'] as List<dynamic>;
    final bufferViews = jsonMap['bufferViews'] as List<dynamic>;
    final meshes = jsonMap['meshes'] as List<dynamic>;
    final nodes = jsonMap['nodes'] as List<dynamic>;

    Map<String, dynamic> streamForAccessor(int accessorIdx) {
      final acc = accessors[accessorIdx] as Map<String, dynamic>;
      final bv =
          bufferViews[(acc['bufferView'] as num).toInt()]
              as Map<String, dynamic>;
      final ext = bv['extensions'] as Map<String, dynamic>? ?? const {};
      final meshopt =
          (ext['KHR_meshopt_compression'] ?? ext['EXT_meshopt_compression'])
              as Map<String, dynamic>?;
      if (meshopt == null) {
        throw const FormatException('BufferView missing meshopt extension');
      }
      return meshopt;
    }

    final entries = <String, GlbLevelEntry>{};
    for (final rawNode in nodes) {
      final node = rawNode as Map<String, dynamic>;
      final extras = node['extras'] as Map<String, dynamic>?;
      final baked = extras?['baked'] as Map<String, dynamic>?;
      final meshIdx = (node['mesh'] as num?)?.toInt();
      if (baked == null || meshIdx == null) continue;
      final cell = baked['cell'] as String;
      final level = baked['level'] as String;
      final mesh = meshes[meshIdx] as Map<String, dynamic>;
      final prim =
          (mesh['primitives'] as List<dynamic>)[0] as Map<String, dynamic>;
      final attrs = prim['attributes'] as Map<String, dynamic>;
      final vStream = streamForAccessor((attrs['POSITION'] as num).toInt());
      final iStream = streamForAccessor((prim['indices'] as num).toInt());
      entries['$cell:$level'] = GlbLevelEntry(
        cell: cell,
        level: level,
        vertexOffset: (vStream['byteOffset'] as num?)?.toInt() ?? 0,
        vertexByteLength: (vStream['byteLength'] as num).toInt(),
        vertexCount: (vStream['count'] as num).toInt(),
        vertexStride: (vStream['byteStride'] as num).toInt(),
        indexOffset: (iStream['byteOffset'] as num?)?.toInt() ?? 0,
        indexByteLength: (iStream['byteLength'] as num).toInt(),
        indexCount: (iStream['count'] as num).toInt(),
        indexStride: (iStream['byteStride'] as num).toInt(),
      );
    }

    return BakedGlb._(
      binBytes: binBytes,
      entries: entries,
      bakedStamp: bakedStamp,
    );
  }

  DecodedCellMesh? decode(String cell, String level) {
    final entry = entries['$cell:$level'];
    if (entry == null) return null;
    return decodeEntry(entry);
  }

  DecodedCellMesh decodeEntry(GlbLevelEntry entry) {
    final doc = GltfDocument(
      buffers: <GltfBuffer>[GltfBuffer(byteLength: binBytes.length)],
      bufferViews: <GltfBufferView>[
        GltfBufferView(
          buffer: 0,
          byteOffset: 0,
          byteLength: entry.vertexCount * entry.vertexStride,
          byteStride: entry.vertexStride,
          meshopt: GltfMeshoptCompression(
            buffer: 0,
            byteOffset: entry.vertexOffset,
            byteLength: entry.vertexByteLength,
            byteStride: entry.vertexStride,
            count: entry.vertexCount,
            mode: 'ATTRIBUTES',
          ),
        ),
        GltfBufferView(
          buffer: 0,
          byteOffset: 0,
          byteLength: entry.indexCount * entry.indexStride,
          meshopt: GltfMeshoptCompression(
            buffer: 0,
            byteOffset: entry.indexOffset,
            byteLength: entry.indexByteLength,
            byteStride: entry.indexStride,
            count: entry.indexCount,
            mode: 'TRIANGLES',
          ),
        ),
      ],
    );

    final result = decodeMeshoptBufferViews(doc, binBytes);
    final vView = result.doc.bufferViews[0];
    final iView = result.doc.bufferViews[1];
    final vertices = Uint8List.fromList(
      Uint8List.sublistView(
        result.bufferData,
        vView.byteOffset,
        vView.byteOffset + vView.byteLength,
      ),
    );
    final indices = Uint8List.fromList(
      Uint8List.sublistView(
        result.bufferData,
        iView.byteOffset,
        iView.byteOffset + iView.byteLength,
      ),
    );
    return DecodedCellMesh(
      vertices: vertices,
      indices: indices,
      vertexCount: entry.vertexCount,
      vertexStride: entry.vertexStride,
      indexCount: entry.indexCount,
      indexStride: entry.indexStride,
    );
  }
}
