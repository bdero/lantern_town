import 'dart:math' as math;

// Parses LanternTown's `manifest.json` (look constants, layers, chunks/LODs,
// halos, flames, lights, ground AO/shadow descriptors, PVS, and walk data).

class TownQualityTier {
  const TownQualityTier({
    required this.name,
    required this.midDist,
    required this.nearDist,
    required this.fineDist,
    required this.topLevel,
    required this.glints,
    required this.mergeDist,
    required this.mirrorSteps,
    required this.planarWidth,
    required this.bloomLevels,
    required this.bloomDivisor,
    required this.useNormals,
    required this.maxPixelRatio,
  });

  final String name;
  final double midDist;
  final double nearDist;
  final double fineDist;
  final String topLevel; // 'fine' | 'near' | 'mid' | 'lo'
  final int glints;
  final double mergeDist;
  final int mirrorSteps;
  final int planarWidth;
  final int bloomLevels;
  final int bloomDivisor;
  final bool useNormals;
  final double maxPixelRatio;

  static const TownQualityTier high = TownQualityTier(
    name: 'high',
    midDist: 180.0,
    nearDist: 72.0,
    fineDist: 30.0,
    topLevel: 'fine',
    glints: 8,
    mergeDist: 2.0,
    mirrorSteps: 14,
    planarWidth: 512,
    bloomLevels: 6,
    bloomDivisor: 2,
    useNormals: true,
    maxPixelRatio: 1.5,
  );

  static const TownQualityTier medium = TownQualityTier(
    name: 'medium',
    midDist: 110.0,
    nearDist: 44.0,
    fineDist: 16.0,
    topLevel: 'fine',
    glints: 6,
    mergeDist: 3.0,
    mirrorSteps: 10,
    planarWidth: 384,
    bloomLevels: 6,
    bloomDivisor: 2,
    useNormals: true,
    maxPixelRatio: 1.0,
  );

  static const TownQualityTier low = TownQualityTier(
    name: 'low',
    midDist: 64.0,
    nearDist: 20.0,
    fineDist: 0.0,
    topLevel: 'near',
    glints: 4,
    mergeDist: 4.0,
    mirrorSteps: 0,
    planarWidth: 256,
    bloomLevels: 5,
    bloomDivisor: 2,
    useNormals: false,
    maxPixelRatio: 1.0,
  );

  static const TownQualityTier phone = TownQualityTier(
    name: 'phone',
    midDist: 40.0,
    nearDist: 14.0,
    fineDist: 0.0,
    topLevel: 'near',
    glints: 2,
    mergeDist: 5.0,
    mirrorSteps: 0,
    planarWidth: 192,
    bloomLevels: 4,
    bloomDivisor: 4,
    useNormals: false,
    maxPixelRatio: 1.0,
  );

  static TownQualityTier byName(String name) => switch (name.toLowerCase()) {
    'medium' => medium,
    'low' => low,
    'phone' => phone,
    _ => high,
  };
}

class TownSubMesh {
  const TownSubMesh({
    required this.kind,
    required this.indexOffset,
    required this.indexCount,
  });

  /// 0 = OPAQUE, 1 = GLASS, 2 = WATER, 3 = FALL, 4 = CUT (leaves)
  final int kind;
  final int indexOffset;
  final int indexCount;
}

class TownLevelDesc {
  const TownLevelDesc({
    required this.level,
    required this.file,
    required this.minPos,
    required this.q,
    required this.vertexCount,
    required this.indexCount,
    required this.indexStride,
    required this.wordCount,
    required this.subMeshes,
    required this.bmin,
    required this.bmax,
  });

  final String level;
  final String? file; // null for `lo` (lives in base.glb)
  final List<double> minPos;
  final double q;
  final int vertexCount;
  final int indexCount;
  final int indexStride;
  final int wordCount; // 10 (20 bytes) or 12 (24 bytes for fine with _g)
  final List<TownSubMesh> subMeshes;
  final List<double> bmin;
  final List<double> bmax;

  int get vertexStride => wordCount * 2;
  bool get isFine => wordCount >= 12;

  String? get glbFile {
    if (file == null) return null;
    return file!.endsWith('.bin')
        ? '${file!.substring(0, file!.length - 4)}.glb'
        : '$file.glb';
  }

  static TownLevelDesc parse(String level, Map<String, dynamic> j) {
    final subs = (j['sub'] as List<dynamic>).map((s) {
      final a = s as List<dynamic>;
      return TownSubMesh(
        kind: (a[0] as num).toInt(),
        indexOffset: (a[1] as num).toInt(),
        indexCount: (a[2] as num).toInt(),
      );
    }).toList();
    return TownLevelDesc(
      level: level,
      file: j['file'] as String?,
      minPos: (j['min'] as List<dynamic>)
          .map((v) => (v as num).toDouble())
          .toList(),
      q: (j['q'] as num).toDouble(),
      vertexCount: (j['nv'] as num).toInt(),
      indexCount: (j['ni'] as num).toInt(),
      indexStride: (j['it'] as num).toInt(),
      wordCount: (j['w'] as num?)?.toInt() ?? 10,
      subMeshes: subs,
      bmin: (j['bmin'] as List<dynamic>)
          .map((v) => (v as num).toDouble())
          .toList(),
      bmax: (j['bmax'] as List<dynamic>)
          .map((v) => (v as num).toDouble())
          .toList(),
    );
  }
}

class TownChunkDesc {
  const TownChunkDesc({
    required this.key,
    required this.lo,
    this.mid,
    this.near,
    this.fine,
    required this.centerX,
    required this.centerY,
    required this.centerZ,
    required this.radius,
  });

  final String key;
  final TownLevelDesc lo;
  final TownLevelDesc? mid;
  final TownLevelDesc? near;
  final TownLevelDesc? fine;
  final double centerX;
  final double centerY;
  final double centerZ;
  final double radius;

  TownLevelDesc? levelByName(String name) => switch (name) {
    'lo' => lo,
    'mid' => mid,
    'near' => near,
    'fine' => fine,
    _ => null,
  };

  static TownChunkDesc parse(Map<String, dynamic> j) {
    final lo = TownLevelDesc.parse('lo', j['lo'] as Map<String, dynamic>);
    final cx = 0.5 * (lo.bmin[0] + lo.bmax[0]);
    final cy = 0.5 * (lo.bmin[1] + lo.bmax[1]);
    final cz = 0.5 * (lo.bmin[2] + lo.bmax[2]);
    final dx = 0.5 * (lo.bmax[0] - lo.bmin[0]);
    final dy = 0.5 * (lo.bmax[1] - lo.bmin[1]);
    final dz = 0.5 * (lo.bmax[2] - lo.bmin[2]);
    return TownChunkDesc(
      key: j['k'] as String,
      lo: lo,
      mid: j['mid'] != null
          ? TownLevelDesc.parse('mid', j['mid'] as Map<String, dynamic>)
          : null,
      near: j['near'] != null
          ? TownLevelDesc.parse('near', j['near'] as Map<String, dynamic>)
          : null,
      fine: j['fine'] != null
          ? TownLevelDesc.parse('fine', j['fine'] as Map<String, dynamic>)
          : null,
      centerX: cx,
      centerY: cy,
      centerZ: cz,
      radius: math.sqrt(dx * dx + dy * dy + dz * dz),
    );
  }
}

class TownShot {
  const TownShot({
    required this.name,
    required this.pos,
    required this.target,
    required this.fov,
  });

  final String name;
  final List<double> pos; // town space [x, y, z] (Z up)
  final List<double> target; // town space [x, y, z] (Z up)
  final double fov;
}

class TownGaoDesc {
  const TownGaoDesc({
    required this.w,
    required this.h,
    required this.x0,
    required this.z0,
    required this.sx,
    required this.sz,
    required this.texel,
    required this.floor,
    required this.h0,
    required this.hs,
    required this.file,
  });

  final int w;
  final int h;
  final double x0;
  final double z0;
  final double sx;
  final double sz;
  final double texel;
  final double floor;
  final double h0;
  final double hs;
  final String file;
}

class TownGshDesc {
  const TownGshDesc({
    required this.band,
    required this.cF,
    required this.cD,
    required this.file,
  });

  final List<double> band;
  final List<double> cF;
  final List<double> cD;
  final String file;
}

class TownManifest {
  TownManifest({
    required this.bakedStamp,
    required this.uvRange,
    required this.colourScale,
    required this.cutAux,
    required this.paneR,
    required this.dirMax,
    required this.look,
    required this.layers,
    required this.relief,
    required this.rough,
    required this.metal,
    required this.tex512Pages,
    required this.tex512Size,
    required this.tex512Cols,
    required this.tex512Rows,
    required this.normalFiles,
    required this.normalStartLayer,
    required this.normalSize,
    required this.chunks,
    required this.halos,
    required this.flames,
    required this.lights,
    required this.signLightIndices,
    required this.signK,
    required this.gao,
    required this.gsh,
    required this.pvsFile,
    required this.baseGlbFile,
    required this.spawnPos,
    required this.spawnYawDeg,
    required this.shots,
    required this.rawWalkData,
  });

  final int bakedStamp;
  final double uvRange;
  final double colourScale;
  final double cutAux;
  final double paneR;
  final double dirMax;
  final Map<String, dynamic> look;
  final List<String> layers;
  final List<double> relief;
  final List<double> rough;
  final List<double> metal;
  final List<String> tex512Pages;
  final int tex512Size;
  final int tex512Cols;
  final int tex512Rows;
  final List<String?> normalFiles;
  final int normalStartLayer;
  final int normalSize;
  final List<TownChunkDesc> chunks;
  final List<List<double>> halos;
  final List<List<double>> flames;
  final List<List<double>> lights;
  final Set<int> signLightIndices;
  final double signK;
  final TownGaoDesc gao;
  final TownGshDesc gsh;
  final String? pvsFile;
  final String baseGlbFile;
  final List<double> spawnPos;
  final double spawnYawDeg;
  final List<TownShot> shots;
  final Map<String, dynamic> rawWalkData;

  List<double> get moonDir => (look['moon_dir'] as List<dynamic>)
      .map((v) => (v as num).toDouble())
      .toList();
  List<double> get moonCol => (look['moon_col'] as List<dynamic>)
      .map((v) => (v as num).toDouble())
      .toList();
  List<double> get skyCol =>
      (look['sky'] as List<dynamic>).map((v) => (v as num).toDouble()).toList();
  List<double> get groundCol => (look['ground'] as List<dynamic>)
      .map((v) => (v as num).toDouble())
      .toList();
  double get moonIntensity => (look['moon'] as num).toDouble();
  double get sourceRadius => (look['source_radius'] as num).toDouble();
  double get reach => (look['reach'] as num?)?.toDouble() ?? 0.0;
  double get capUp => (look['cap_up'] as num?)?.toDouble() ?? 0.25;
  double get wetAmount => (look['wet'] as num?)?.toDouble() ?? 0.68;
  double get puddleRough => (look['puddle_rough'] as num?)?.toDouble() ?? 0.09;
  double get filmRough => (look['film_rough'] as num?)?.toDouble() ?? 0.17;
  double get poolCap => (look['pool_cap'] as num?)?.toDouble() ?? 1.0;

  static TownManifest parse(Map<String, dynamic> j) {
    final bake = j['bake'] as Map<String, dynamic>;
    final look = j['look'] as Map<String, dynamic>;
    final tex = j['tex'] as Map<String, dynamic>;
    final t512 = (tex['512'] ?? tex['256']) as Map<String, dynamic>;
    final texn = j['texn'] as Map<String, dynamic>?;
    final n512 = (texn?['512'] ?? texn?['1024']) as Map<String, dynamic>?;
    final rawNormFiles =
        (n512?['files'] as List<dynamic>?)?.map((e) => e as String?).toList() ??
        const <String?>[];
    var n0 = rawNormFiles.indexWhere((e) => e != null);
    var n1 = rawNormFiles.lastIndexWhere((e) => e != null) + 1;
    if (n0 < 0) {
      n0 = 0;
      n1 = 0;
    }

    final gaoMap = j['gao'] as Map<String, dynamic>;
    final gshMap = j['gsh'] as Map<String, dynamic>;
    final signsMap = j['signs'] as Map<String, dynamic>? ?? const {};
    final dataMap = j['data'] as Map<String, dynamic>;
    final spawn = dataMap['spawn'] as Map<String, dynamic>;
    final shotsRaw = (dataMap['shots'] as List<dynamic>? ?? const []);
    final shots = shotsRaw.map((s) {
      final m = s as Map<String, dynamic>;
      return TownShot(
        name: m['name'] as String,
        pos: (m['pos'] as List<dynamic>)
            .map((v) => (v as num).toDouble())
            .toList(),
        target: (m['target'] as List<dynamic>)
            .map((v) => (v as num).toDouble())
            .toList(),
        fov: (m['fov'] as num?)?.toDouble() ?? 60.0,
      );
    }).toList();

    List<List<double>> parseRows(List<dynamic>? raw) =>
        (raw ?? const <dynamic>[])
            .map(
              (r) => (r as List<dynamic>)
                  .map((v) => (v as num).toDouble())
                  .toList(),
            )
            .toList();

    final glbMap = j['glb'] as Map<String, dynamic>?;
    final baseGlbFile =
        ((glbMap?['base'] as Map<String, dynamic>?)?['file'] as String?) ??
        'base.glb';

    return TownManifest(
      bakedStamp: (j['baked'] as num).toInt(),
      uvRange: (j['uv_range'] as num).toDouble(),
      colourScale: (j['colour_scale'] as num).toDouble(),
      cutAux: (j['cut_aux'] as num).toDouble(),
      paneR: (bake['pane_r'] as num?)?.toDouble() ?? 0.64,
      dirMax: (bake['dir_max'] as num?)?.toDouble() ?? 4.0,
      look: look,
      layers: (j['layers'] as List<dynamic>).cast<String>(),
      relief: (j['relief'] as List<dynamic>)
          .map((v) => (v as num).toDouble())
          .toList(),
      rough: (j['rough'] as List<dynamic>)
          .map((v) => (v as num).toDouble())
          .toList(),
      metal: (j['metal'] as List<dynamic>)
          .map((v) => (v as num).toDouble())
          .toList(),
      tex512Pages: (t512['pages'] as List<dynamic>).cast<String>(),
      tex512Size: (t512['size'] as num).toInt(),
      tex512Cols: (t512['cols'] as num).toInt(),
      tex512Rows: (t512['rows'] as num).toInt(),
      normalFiles: rawNormFiles.sublist(n0, n1),
      normalStartLayer: n0,
      normalSize: (n512?['size'] as num?)?.toInt() ?? 512,
      chunks: (j['chunks'] as List<dynamic>)
          .map((c) => TownChunkDesc.parse(c as Map<String, dynamic>))
          .toList(),
      halos: parseRows(j['halos'] as List<dynamic>?),
      flames: parseRows(j['flames'] as List<dynamic>?),
      lights: parseRows(j['lights'] as List<dynamic>?),
      signLightIndices:
          ((signsMap['lights'] as List<dynamic>?) ?? const <dynamic>[])
              .map((v) => (v as num).toInt())
              .toSet(),
      signK: (signsMap['k'] as num?)?.toDouble() ?? 1.0,
      gao: TownGaoDesc(
        w: (gaoMap['w'] as num).toInt(),
        h: (gaoMap['h'] as num).toInt(),
        x0: (gaoMap['x0'] as num).toDouble(),
        z0: (gaoMap['z0'] as num).toDouble(),
        sx: (gaoMap['sx'] as num).toDouble(),
        sz: (gaoMap['sz'] as num).toDouble(),
        texel: (gaoMap['texel'] as num).toDouble(),
        floor: (gaoMap['floor'] as num).toDouble(),
        h0: (gaoMap['h0'] as num).toDouble(),
        hs: (gaoMap['hs'] as num).toDouble(),
        file: gaoMap['file'] as String,
      ),
      gsh: TownGshDesc(
        band: (gshMap['band'] as List<dynamic>)
            .map((v) => (v as num).toDouble())
            .toList(),
        cF: (gshMap['cF'] as List<dynamic>)
            .map((v) => (v as num).toDouble())
            .toList(),
        cD: (gshMap['cD'] as List<dynamic>)
            .map((v) => (v as num).toDouble())
            .toList(),
        file: gshMap['file'] as String,
      ),
      pvsFile: (j['pvs'] as Map<String, dynamic>?)?['file'] as String?,
      baseGlbFile: baseGlbFile,
      spawnPos: (spawn['pos'] as List<dynamic>)
          .map((v) => (v as num).toDouble())
          .toList(),
      spawnYawDeg: (spawn['yaw'] as num?)?.toDouble() ?? 0.0,
      shots: shots,
      rawWalkData: dataMap,
    );
  }
}
