import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Material, Texture;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as internal_gpu;
import 'package:vector_math/vector_math.dart' as vm;

import 'data/asset_store.dart';
import 'render/capture_io.dart';
import 'render/town_passes.dart';
import 'town/light_grid.dart';
import 'town/nav.dart';
import 'town/pvs_culling.dart';
import 'town/town_geometry.dart';
import 'town/town_levels.dart';
import 'town/town_manifest.dart';
import 'town/town_textures.dart';
import 'town/walk_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LanternTownApp());
}

typedef CaptureTown =
    Future<void> Function(Scene scene, TownPrepPass prep, TownPostPass post);

class LanternTownApp extends StatelessWidget {
  const LanternTownApp({super.key, this.capture});

  final CaptureTown? capture;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Lantern Town Square',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF05060A),
      ),
      home: LanternTownPage(capture: capture),
    );
  }
}

/// ShaderMaterial subclass configuring alpha or additive color blending while
/// preserving destination alpha (`fogShare`) for NaturalBloom fog scattering.
class _TownBlendMaterial extends ShaderMaterial {
  _TownBlendMaterial({
    required super.fragmentShader,
    required this.additive,
    super.cullingMode = internal_gpu.CullMode.none,
  }) : super(isOpaqueOverride: false);

  final bool additive;

  @override
  void bind(
    internal_gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    pass.setDepthWriteEnable(false);
    pass.setColorBlendEnable(true);
    pass.setColorBlendEquation(
      internal_gpu.ColorBlendEquation(
        colorBlendOperation: internal_gpu.BlendOperation.add,
        sourceColorBlendFactor: additive
            ? internal_gpu.BlendFactor.one
            : internal_gpu.BlendFactor.sourceAlpha,
        destinationColorBlendFactor: additive
            ? internal_gpu.BlendFactor.one
            : internal_gpu.BlendFactor.oneMinusSourceAlpha,
        alphaBlendOperation: internal_gpu.BlendOperation.add,
        sourceAlphaBlendFactor: internal_gpu.BlendFactor.zero,
        destinationAlphaBlendFactor: internal_gpu.BlendFactor.one,
      ),
    );
  }
}

class LanternTownPage extends StatefulWidget {
  const LanternTownPage({super.key, this.capture});

  final CaptureTown? capture;

  @override
  State<LanternTownPage> createState() => _LanternTownPageState();
}

class _LanternTownPageState extends State<LanternTownPage>
    with SingleTickerProviderStateMixin {
  Scene? _scene;
  final SceneViewController _viewController = SceneViewController();
  final FocusNode _focusNode = FocusNode();
  final Set<LogicalKeyboardKey> _heldKeys = <LogicalKeyboardKey>{};

  final TownRenderSettings _settings = TownRenderSettings();
  final TownPassOverrides _passOverrides = TownPassOverrides();
  final TownAssetStore _store = TownAssetStore();

  late TownQualityTier _tier;
  TownWalkController? _walk;
  TownLevels? _levels;
  TownFragUniforms? _fragUniforms;
  TownPrepPass? _prepPass;
  TownPostPass? _postPass;

  // Materials whose uniforms/textures update dynamically.
  ShaderMaterial? _matOpaquePlain;
  ShaderMaterial? _matOpaqueFine;
  _TownBlendMaterial? _matGlass;
  ShaderMaterial? _matWater;
  _TownBlendMaterial? _matFall;
  ShaderMaterial? _matLeaves;
  ShaderMaterial? _matSky;
  _TownBlendMaterial? _matHalos;
  _TownBlendMaterial? _matFlames;

  final Float32List _skyUniforms = Float32List(16);
  final Float32List _haloUniforms = Float32List(4);
  final Float32List _flameUniforms = Float32List(4);

  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  double _elapsedSec = 0.0;

  // Touch virtual stick state.
  final Offset _stickDelta = Offset.zero;
  Offset? _lastLookPointer;

  // UI & loading state.
  bool _ready = false;
  double _loadProgress = 0.0;
  String _loadMessage = 'lighting the lamps...';
  Object? _error;
  bool _showHud = true;
  bool _isCaptureMode = false;

  // Live HUD counters.
  double _fps = 0.0;
  int _fpsFrames = 0;
  double _fpsAccum = 0.0;
  int _lastDraws = 0;
  int _lastTris = 0;
  TownLodStats? _lodStats;

  static final gpu.SamplerOptions _repeatMipLinear = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    mipFilter: gpu.MipFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.repeat,
    heightAddressMode: gpu.SamplerAddressMode.repeat,
    maxAnisotropy: 8,
  );

  static final gpu.SamplerOptions _clampMipLinear = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    mipFilter: gpu.MipFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
    maxAnisotropy: 8,
  );

  static final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    mipFilter: gpu.MipFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  void initState() {
    super.initState();
    _tier = TownQualityTier.byName(
      readConfigParam('QUALITY', 'quality', 'high'),
    );
    if (readConfigParam('FLARE', 'flare', '') == '1') {
      _settings.lensFlare = true;
    }
    _isCaptureMode =
        widget.capture != null ||
        (!kIsWeb && readConfigParam('CAPTURE_OUT', 'capture', '').isNotEmpty);
    if (_isCaptureMode) {
      _showHud = false;
    }
    _ticker = createTicker(_onTick);
    _initTown();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _levels?.dispose();
    _store.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _setLoad(double progress, String msg) {
    if (!mounted) return;
    setState(() {
      _loadProgress = progress.clamp(0.0, 1.0);
      _loadMessage = msg;
    });
  }

  Future<void> _initTown() async {
    try {
      _setLoad(0.05, 'initializing GPU...');
      await Scene.initializeStaticResources();
      final scene = Scene();
      _scene = scene;
      final bundleKey = await gpu.resolveShaderBundleKey(
        'lantern_town',
        package: 'lantern_town',
      );
      final shaderLibrary = await gpu.loadShaderLibraryAsync(bundleKey);
      if (shaderLibrary == null) {
        throw StateError('Failed to load shader bundle: $bundleKey');
      }

      _setLoad(0.12, 'reading town manifest...');
      final manifestJson = await _store.loadJson('manifest.json');
      final manifest = TownManifest.parse(manifestJson);

      final nav = TownNav.fromWalkData(manifest.rawWalkData);
      final walk = TownWalkController(
        nav: nav,
        spawnPos: manifest.spawnPos,
        spawnYawDeg: manifest.spawnYawDeg,
        shots: manifest.shots,
      );
      _walk = walk;

      final startShot = readConfigParam('SHOT', 'shot', '');
      if (startShot.isNotEmpty) {
        walk.selectShotByName(startShot);
      }

      // Fetch PVS in parallel with textures.
      final pvsFuture = manifest.pvsFile != null
          ? _store
                .loadJson(manifest.pvsFile!, version: manifest.bakedStamp)
                .catchError((Object _) => <String, dynamic>{})
          : Future<Map<String, dynamic>>.value(<String, dynamic>{});

      _setLoad(0.20, 'building noise and lantern light grid...');
      final noiseTex = createProceduralNoiseTexture(size: 256);
      final dummyBlackTex = createBlankTexture2D(const <int>[0, 0, 0, 255]);
      final blankGaoTex = createBlankTexture2D(const <int>[255, 0, 255, 255]);
      final blankNormalArray = createBlankTexture2DArray(const <int>[
        128,
        128,
        153,
        255,
      ], layers: math.max(1, manifest.normalFiles.length));
      final lightGrid = TownLightGrid.build(
        manifest: manifest,
        k: _tier.glints,
        mergeDist: _tier.mergeDist,
      );

      _setLoad(0.28, 'decoding 50 material texture layers...');
      final layerArrayTex = await loadLayerTextureArray(
        store: _store,
        manifest: manifest,
        onProgress: (p) =>
            _setLoad(0.28 + p * 0.27, 'decoding texture layers...'),
      );

      final fragUniforms = TownFragUniforms(
        manifest: manifest,
        lightGrid: lightGrid,
      );
      _fragUniforms = fragUniforms;

      // Initialize sky, halo, and flame uniform blocks.
      final md = vm.Vector3(
        manifest.moonDir[0],
        manifest.moonDir[1],
        manifest.moonDir[2],
      )..normalize();
      _skyUniforms[4] = md.x;
      _skyUniforms[5] = md.y;
      _skyUniforms[6] = md.z;
      _skyUniforms[7] = 0.0;
      _skyUniforms[8] = fragUniforms.data[4];
      _skyUniforms[9] = fragUniforms.data[5];
      _skyUniforms[10] = fragUniforms.data[6];
      _skyUniforms[11] = fragUniforms.data[7];
      _skyUniforms[12] = fragUniforms.data[8];
      _skyUniforms[13] = fragUniforms.data[9];
      _skyUniforms[14] = fragUniforms.data[10];
      _skyUniforms[15] = fragUniforms.data[11];

      _haloUniforms[0] = 0.1; // HALO
      _haloUniforms[1] = 24.0; // haloCore (LOOK.glare)
      _haloUniforms[2] = 8.0; // HDR.core
      _haloUniforms[3] = 0.0;

      _flameUniforms[0] = 0.0;
      _flameUniforms[1] = 4.0; // HDR.flame
      _flameUniforms[2] = 0.0;
      _flameUniforms[3] = 0.0;

      // Construct all 5 town materials + sky + sprites.
      final matOpaquePlain = ShaderMaterial(
        fragmentShader: shaderLibrary['LtSurfaceFragment']!,
        cullingMode: internal_gpu.CullMode.backFace,
      );
      final matOpaqueFine = ShaderMaterial(
        fragmentShader: shaderLibrary['LtSurfaceFineFragment']!,
        cullingMode: internal_gpu.CullMode.backFace,
      );
      final matGlass = _TownBlendMaterial(
        fragmentShader: shaderLibrary['LtGlassFragment']!,
        additive: false,
        cullingMode: internal_gpu.CullMode.none,
      );
      final matWater = ShaderMaterial(
        fragmentShader: shaderLibrary['LtWaterFragment']!,
        cullingMode: internal_gpu.CullMode.backFace,
      );
      final matFall = _TownBlendMaterial(
        fragmentShader: shaderLibrary['LtFallFragment']!,
        additive: false,
        cullingMode: internal_gpu.CullMode.none,
      );
      final matLeaves = ShaderMaterial(
        fragmentShader: shaderLibrary['LtLeavesFragment']!,
        cullingMode: internal_gpu.CullMode.none,
      );
      final matSky = ShaderMaterial(
        fragmentShader: shaderLibrary['LtSkyFragment']!,
        cullingMode: internal_gpu.CullMode.none,
      );
      final matHalos = _TownBlendMaterial(
        fragmentShader: shaderLibrary['LtHaloFragment']!,
        additive: true,
        cullingMode: internal_gpu.CullMode.none,
      );
      final matFlames = _TownBlendMaterial(
        fragmentShader: shaderLibrary['LtFlameFragment']!,
        additive: true,
        cullingMode: internal_gpu.CullMode.none,
      );

      _matOpaquePlain = matOpaquePlain;
      _matOpaqueFine = matOpaqueFine;
      _matGlass = matGlass;
      _matWater = matWater;
      _matFall = matFall;
      _matLeaves = matLeaves;
      _matSky = matSky;
      _matHalos = matHalos;
      _matFlames = matFlames;

      // Bind shared static textures.
      for (final m in <ShaderMaterial>[matOpaquePlain, matOpaqueFine]) {
        m.setTexture('layer_tex', layerArrayTex, sampler: _repeatMipLinear);
        m.setTexture('noise_tex', noiseTex, sampler: _repeatMipLinear);
        m.setTexture('gao_tex', blankGaoTex, sampler: _clampMipLinear);
        m.setTexture(
          'light_grid_tex',
          lightGrid.texture,
          sampler: _nearestClamp,
        );
        m.setTexture('mirror_tex', dummyBlackTex, sampler: _clampMipLinear);
      }
      matOpaqueFine.setTexture(
        'normal_tex',
        blankNormalArray,
        sampler: _repeatMipLinear,
      );
      matGlass.setTexture('noise_tex', noiseTex, sampler: _repeatMipLinear);
      matWater
        ..setTexture('noise_tex', noiseTex, sampler: _repeatMipLinear)
        ..setTexture(
          'light_grid_tex',
          lightGrid.texture,
          sampler: _nearestClamp,
        )
        ..setTexture('mirror_tex', dummyBlackTex, sampler: _clampMipLinear);
      matFall
        ..setTexture('noise_tex', noiseTex, sampler: _repeatMipLinear)
        ..setTexture(
          'light_grid_tex',
          lightGrid.texture,
          sampler: _nearestClamp,
        );
      matLeaves.setTexture(
        'layer_tex',
        layerArrayTex,
        sampler: _repeatMipLinear,
      );
      matSky.setTexture('noise_tex', noiseTex, sampler: _repeatMipLinear);
      matFlames.setTexture('noise_tex', noiseTex, sampler: _repeatMipLinear);

      // Sky dome, halos, and flames.
      final skyGeom = TownSkyGeometry(
        vertexShaderRef: shaderLibrary['LtSkyVertex']!,
      );
      final skyNode = Node(name: 'SkyDome')
        ..addComponent(
          MeshComponent(
            Mesh.primitives(
              primitives: <MeshPrimitive>[MeshPrimitive(skyGeom, matSky)],
            ),
          ),
        )
        ..frustumCulled = false
        ..layers = kLayerMain | kLayerMirror;
      _scene!.root.add(skyNode);

      final haloGeom = TownSpriteGeometry(
        vertexShaderRef: shaderLibrary['LtSpriteVertex']!,
        rows: manifest.halos,
        isFlame: false,
      );
      final haloNode = Node(name: 'Halos')
        ..addComponent(
          MeshComponent(
            Mesh.primitives(
              primitives: <MeshPrimitive>[MeshPrimitive(haloGeom, matHalos)],
            ),
          ),
        )
        ..frustumCulled = false
        ..layers = kLayerMain | kLayerMirror;
      _scene!.root.add(haloNode);

      final flameGeom = TownSpriteGeometry(
        vertexShaderRef: shaderLibrary['LtSpriteVertex']!,
        rows: manifest.flames,
        isFlame: true,
      );
      final flameNode = Node(name: 'Flames')
        ..addComponent(
          MeshComponent(
            Mesh.primitives(
              primitives: <MeshPrimitive>[MeshPrimitive(flameGeom, matFlames)],
            ),
          ),
        )
        ..frustumCulled = false
        ..layers = kLayerMain | kLayerMirror;
      _scene!.root.add(flameNode);

      final pvsJson = await pvsFuture;
      final culling = TownPvsCulling(
        chunks: manifest.chunks,
        nav: nav,
        pvsJson: pvsJson.isEmpty ? null : pvsJson,
        bakedStamp: manifest.bakedStamp,
      );

      final levels = TownLevels(
        scene: _scene!,
        manifest: manifest,
        store: _store,
        materials: TownMaterialSet(
          opaquePlain: matOpaquePlain,
          opaqueFine: matOpaqueFine,
          glass: matGlass,
          water: matWater,
          fall: matFall,
          leaves: matLeaves,
          vertPacked20: shaderLibrary['LtPacked20Vertex']!,
          vertPacked24: shaderLibrary['LtPacked24Vertex']!,
        ),
        passOverrides: _passOverrides,
        culling: culling,
        tier: _tier,
      );
      _levels = levels;

      _setLoad(0.56, 'streaming 113 town cells...');
      await levels.loadBase(
        onProgress: (p) =>
            _setLoad(0.56 + p * 0.24, 'building town geometry...'),
      );

      _setLoad(0.82, 'loading ground shadows and ambient occlusion...');
      final groundTex = await loadGroundMapsTexture(
        store: _store,
        manifest: manifest,
      );
      matOpaquePlain.setTexture('gao_tex', groundTex, sampler: _clampMipLinear);
      matOpaqueFine.setTexture('gao_tex', groundTex, sampler: _clampMipLinear);
      fragUniforms
        ..setGaoOn(true)
        ..setGshOn(_settings.groundShadows);

      // Build custom render passes.
      _prepPass = TownPrepPass(
        manifest: manifest,
        nav: nav,
        settings: _settings,
        fragUniforms: fragUniforms,
        passOverrides: _passOverrides,
        dummyBlackTex: dummyBlackTex,
        onBindMirrorTex: (tex) {
          matOpaquePlain.setTexture(
            'mirror_tex',
            tex,
            sampler: _clampMipLinear,
          );
          matOpaqueFine.setTexture('mirror_tex', tex, sampler: _clampMipLinear);
          matWater.setTexture('mirror_tex', tex, sampler: _clampMipLinear);
        },
        onSyncMaterialUniforms: _syncMaterialUniforms,
        haloGeom: haloGeom,
        flameGeom: flameGeom,
        planarWidth: _tier.planarWidth,
      );
      _postPass = TownPostPass(
        shaderLibrary: shaderLibrary,
        settings: _settings,
        dummyBlackTex: dummyBlackTex,
        tier: _tier,
      );

      _scene!
        ..antiAliasingMode = AntiAliasingMode.taa
        ..toneMapping = ToneMappingMode.linear
        ..exposure = 1.0
        ..addRenderPass(_prepPass!)
        ..addRenderPass(_postPass!);

      // Settle nearby higher LODs around initial viewpoint before lifting veil.
      _setLoad(0.90, 'streaming nearby detail levels...');
      final cam0 = walk.buildCamera();
      final vp0 = cam0.getViewTransform(const Size2D(1280.0, 720.0));
      if (widget.capture != null) {
        await levels.loadFilmDetail();
      } else {
        await levels.settle(
          vp0,
          cam0.position,
          maxDist: _isCaptureMode ? 80.0 : 35.0,
          maxSteps: _isCaptureMode ? 400 : 120,
        );
      }
      _syncMaterialUniforms(cam0.position, 0.0);

      // Load normal map array (in background for interactive, awaited for capture).
      Future<void> loadNormals() async {
        if (!_tier.useNormals) return;
        final nTex = await loadNormalTextureArray(
          store: _store,
          manifest: manifest,
        );
        if (nTex != null && mounted) {
          matOpaqueFine.setTexture(
            'normal_tex',
            nTex,
            sampler: _repeatMipLinear,
          );
          fragUniforms.setNormalsOn(true);
          _viewController.requestFrame();
        }
      }

      if (_isCaptureMode) {
        _setLoad(0.96, 'loading normal maps...');
        await loadNormals();
      } else {
        unawaited(loadNormals());
      }

      if (widget.capture != null) {
        _setLoad(1.0, 'recording the town...');
        await widget.capture!(scene, _prepPass!, _postPass!);
        exitApp(0);
        return;
      }

      registerWebHooks(
        onSetShot: (name) {
          walk.selectShotByName(name);
          _prepPass?.forceMirrorNext = true;
          _viewController.requestFrame();
          if (mounted) setState(() {});
        },
        onSetView: (px, py, pz, tx, ty, tz, fov) {
          walk.activeShot = TownShot(
            name: '__custom',
            pos: <double>[px, py, pz],
            target: <double>[tx, ty, tz],
            fov: fov,
          );
          _prepPass?.forceMirrorNext = true;
          final c = walk.buildCamera();
          final vp = c.getViewTransform(const Size2D(1280.0, 720.0));
          levels.update(vp, c.position);
          _fragUniforms?.setFineR(levels.fineRadius);
          _viewController.requestFrame();
        },
        onSettle: () async {
          final c = walk.buildCamera();
          final vp = c.getViewTransform(const Size2D(1280.0, 720.0));
          await levels.settle(vp, c.position, maxDist: 80.0, maxSteps: 400);
          _prepPass?.forceMirrorNext = true;
          _viewController.requestFrame();
        },
        onStats: () {
          final st = levels.computeStats();
          return <String, Object?>{
            'fps': _fps.round(),
            'draws': _lastDraws,
            'tris': _lastTris,
            'lo': st.loCount,
            'mid': st.midCount,
            'near': st.nearCount,
            'fine': st.fineCount,
            'pending': st.pendingLoads,
            'hiddenPvs': st.hiddenPvs,
            'tier': _tier.name,
          };
        },
      );

      if (!mounted) return;
      setState(() {
        _ready = true;
      });
      markWebReady();
      _ticker.start();

      // Optional native PNG capture for visual verification (`--dart-define=CAPTURE_OUT=...`).
      final captureOut = readConfigParam('CAPTURE_OUT', 'captureOut', '');
      if (!kIsWeb && captureOut.isNotEmpty) {
        unawaited(_captureNativeFrame(captureOut));
      }
    } catch (e, st) {
      debugPrint('[lantern_town] init failed: $e\n$st');
      if (_isCaptureMode) exitApp(1);
      if (mounted) {
        setState(() {
          _error = e;
        });
      }
    }
  }

  Future<void> _captureNativeFrame(String outPath) async {
    final walk = _walk!;
    final levels = _levels!;
    final cam = walk.buildCamera();
    final vp = cam.getViewTransform(const Size2D(1600.0, 900.0));
    levels.update(vp, cam.position);
    _fragUniforms?.setFineR(levels.fineRadius);
    _prepPass?.forceMirrorNext = true;

    // Render 2 warm frames so mirror reflection and shaders settle.
    for (var i = 0; i < 2; i++) {
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec);
      _scene!.renderViews(
        <RenderView>[RenderView(camera: cam, layerMask: kLayerMain)],
        canvas,
        region: const Rect.fromLTWH(0, 0, 1600, 900),
      );
      rec.endRecording().dispose();
    }

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    _scene!.renderViews(
      <RenderView>[RenderView(camera: cam, layerMask: kLayerMain)],
      canvas,
      region: const Rect.fromLTWH(0, 0, 1600, 900),
    );
    final pic = rec.endRecording();
    final img = await pic.toImage(1600, 900);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    if (bd != null) {
      writeFileBytes(outPath, Uint8List.sublistView(bd));
      debugPrint('[lantern_town] wrote capture to $outPath');
    }
    img.dispose();
    pic.dispose();
    exitApp(0);
  }

  void _syncMaterialUniforms(vm.Vector3 camPos, double timeSec) {
    final fu = _fragUniforms;
    if (fu == null) return;
    fu.setCamAndTime(camPos, timeSec);
    fu.setFineR(_levels?.fineRadius ?? 24.0);
    fu.setGshOn(_settings.groundShadows);

    final fragBytes = fu.byteView;
    _matOpaquePlain?.setUniformBlock('TownFragParams', fragBytes);
    _matOpaqueFine?.setUniformBlock('TownFragParams', fragBytes);
    _matGlass?.setUniformBlock('TownFragParams', fragBytes);
    _matWater?.setUniformBlock('TownFragParams', fragBytes);
    _matFall?.setUniformBlock('TownFragParams', fragBytes);
    _matLeaves?.setUniformBlock('TownFragParams', fragBytes);

    _skyUniforms[0] = camPos.x;
    _skyUniforms[1] = camPos.y;
    _skyUniforms[2] = camPos.z;
    _skyUniforms[3] = timeSec;
    _matSky?.setUniformBlock(
      'SkyFragParams',
      ByteData.sublistView(_skyUniforms),
    );

    _matHalos?.setUniformBlock(
      'HaloFragParams',
      ByteData.sublistView(_haloUniforms),
    );
    _flameUniforms[0] = timeSec;
    _matFlames?.setUniformBlock(
      'FlameFragParams',
      ByteData.sublistView(_flameUniforms),
    );
  }

  void _onTick(Duration elapsed) {
    if (!_ready) return;
    final dt = _lastTick == Duration.zero
        ? (1.0 / 60.0)
        : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _lastTick = elapsed;
    _elapsedSec += dt;

    final walk = _walk!;
    final levels = _levels!;

    var fwd = 0.0;
    var strafe = 0.0;
    var yawRate = 0.0;
    if (_heldKeys.contains(LogicalKeyboardKey.keyW) ||
        _heldKeys.contains(LogicalKeyboardKey.arrowUp)) {
      fwd += 1.0;
    }
    if (_heldKeys.contains(LogicalKeyboardKey.keyS) ||
        _heldKeys.contains(LogicalKeyboardKey.arrowDown)) {
      fwd -= 1.0;
    }
    if (_heldKeys.contains(LogicalKeyboardKey.keyD)) strafe += 1.0;
    if (_heldKeys.contains(LogicalKeyboardKey.keyA)) strafe -= 1.0;
    if (_heldKeys.contains(LogicalKeyboardKey.arrowLeft)) yawRate += 1.8;
    if (_heldKeys.contains(LogicalKeyboardKey.arrowRight)) yawRate -= 1.8;
    fwd += -_stickDelta.dy;
    strafe += _stickDelta.dx;
    final run =
        _heldKeys.contains(LogicalKeyboardKey.shiftLeft) ||
        _heldKeys.contains(LogicalKeyboardKey.shiftRight);

    walk.update(dt, forward: fwd, strafe: strafe, yawRate: yawRate, run: run);

    final cam = walk.buildCamera();
    final viewSz = MediaQuery.sizeOf(context);
    final vp = cam.getViewTransform(
      Size2D(math.max(1.0, viewSz.width), math.max(1.0, viewSz.height)),
    );
    levels.update(vp, cam.position);

    _prepPass?.timeSec = _elapsedSec;
    _postPass?.timeSec = _elapsedSec;
    _viewController.requestFrame();

    // Refresh HUD metrics every 0.5 s.
    _fpsAccum += dt;
    _fpsFrames++;
    if (_fpsAccum >= 0.5) {
      final latest = _scene?.renderStats.latest;
      setState(() {
        _fps = _fpsFrames / _fpsAccum;
        _fpsAccum = 0.0;
        _fpsFrames = 0;
        if (latest != null) {
          _lastDraws = latest.counters.draws;
          _lastTris = latest.counters.vertices ~/ 3;
        }
        _lodStats = levels.computeStats();
      });
    }
  }

  void _setTier(TownQualityTier newTier) {
    setState(() {
      _tier = newTier;
      _levels?.tier = newTier;
      _postPass?.tier = newTier;
      _prepPass?.setPlanarWidth(newTier.planarWidth);
      _fragUniforms?.setNormalsOn(newTier.useNormals);
    });
    _viewController.requestFrame();
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      _heldKeys.add(event.logicalKey);
      if (event.logicalKey == LogicalKeyboardKey.keyV) {
        _walk?.nextViewpoint();
        _prepPass?.forceMirrorNext = true;
        setState(() {});
      } else if (event.logicalKey == LogicalKeyboardKey.keyH) {
        setState(() => _showHud = !_showHud);
      } else if (event.logicalKey == LogicalKeyboardKey.keyF) {
        setState(() => _settings.lensFlare = !_settings.lensFlare);
      } else if (event.logicalKey == LogicalKeyboardKey.keyG) {
        setState(() => _settings.groundShadows = !_settings.groundShadows);
      } else if (event.logicalKey == LogicalKeyboardKey.keyR) {
        _walk?.resetToSpawn();
        _prepPass?.forceMirrorNext = true;
        setState(() {});
      }
    } else if (event is KeyUpEvent) {
      _heldKeys.remove(event.logicalKey);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Scaffold(
        backgroundColor: const Color(0xFF05060A),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Failed to start Lantern Town Square:\n$_error',
              style: const TextStyle(color: Color(0xFFFFCF8A)),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _onKeyEvent,
      child: Scaffold(
        backgroundColor: const Color(0xFF05060A),
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (_ready && _walk != null && _scene != null)
              Listener(
                onPointerDown: (e) {
                  _focusNode.requestFocus();
                  _lastLookPointer = e.localPosition;
                },
                onPointerMove: (e) {
                  if (_lastLookPointer != null) {
                    final d = e.localPosition - _lastLookPointer!;
                    _walk!.lookDelta(d.dx, d.dy);
                    _lastLookPointer = e.localPosition;
                  }
                },
                onPointerUp: (_) => _lastLookPointer = null,
                onPointerCancel: (_) => _lastLookPointer = null,
                child: SceneView(
                  _scene!,
                  viewsBuilder: (_) => <RenderView>[
                    RenderView(
                      camera: _walk!.buildCamera(),
                      layerMask: kLayerMain,
                    ),
                  ],
                  controller: _viewController,
                ),
              ),

            // Loading veil matching LanternTown's dark amber aesthetic.
            if (!_ready)
              Container(
                decoration: const BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment(0.0, 0.2),
                    radius: 0.9,
                    colors: <Color>[Color(0xFF1A130A), Color(0xFF05060A)],
                  ),
                ),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Text(
                        'LANTERN TOWN SQUARE',
                        style: TextStyle(
                          fontFamily: 'Georgia',
                          fontSize: 28,
                          fontWeight: FontWeight.w300,
                          letterSpacing: 4.0,
                          color: Color(0xFFFFCF8A),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        _loadMessage,
                        style: const TextStyle(
                          fontSize: 13,
                          color: Color(0xBFD8CFC0),
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: 300,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: _loadProgress,
                            minHeight: 3,
                            backgroundColor: const Color(0x18FFFFFF),
                            valueColor: const AlwaysStoppedAnimation<Color>(
                              Color(0xFFFFBF6A),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // Top-left monospace HUD (toggle with H).
            if (_ready && _showHud && !_isCaptureMode)
              Positioned(
                left: 12,
                top: 10,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x88000000),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: const Color(0x26FFFFFF)),
                    ),
                    child: Text(
                      _buildHudText(),
                      style: const TextStyle(
                        fontFamily: 'Menlo',
                        fontSize: 11,
                        height: 1.45,
                        color: Color(0xFFD8CFC0),
                      ),
                    ),
                  ),
                ),
              ),

            // Top-right control bar (quality, effects, viewpoints).
            if (_ready && !_isCaptureMode)
              Positioned(
                right: 12,
                top: 10,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.end,
                  children: <Widget>[
                    _pillDropdown(),
                    _pillButton(
                      label: 'Flare: ${_settings.lensFlare ? 'on' : 'off'}',
                      onTap: () => setState(
                        () => _settings.lensFlare = !_settings.lensFlare,
                      ),
                    ),
                    _pillButton(
                      label:
                          'Shadows: ${_settings.groundShadows ? 'on' : 'off'}',
                      onTap: () => setState(
                        () =>
                            _settings.groundShadows = !_settings.groundShadows,
                      ),
                    ),
                    _pillButton(
                      label: _walk?.activeShot != null
                          ? '${_walk!.activeShot!.name} ▸'
                          : 'View ▸',
                      onTap: () {
                        _walk?.nextViewpoint();
                        _prepPass?.forceMirrorNext = true;
                        setState(() {});
                      },
                    ),
                  ],
                ),
              ),

            // Bottom help bar.
            if (_ready && !_isCaptureMode)
              const Positioned(
                left: 0,
                right: 0,
                bottom: 14,
                child: IgnorePointer(
                  child: Text(
                    'drag to look · WASD/arrows walk · Shift run · V next viewpoint · F flare · G shadows · H stats',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: Color(0x99D8CFC0),
                      shadows: <Shadow>[
                        Shadow(
                          offset: Offset(0, 1),
                          blurRadius: 2,
                          color: Colors.black,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _buildHudText() {
    final st = _lodStats;
    final lodLine = st != null
        ? 'LOD ${st.loCount}/${st.midCount}/${st.nearCount}/${st.fineCount}'
              '  PVS hid ${st.hiddenPvs}'
              '${st.pendingLoads > 0 ? '  streaming ${st.pendingLoads}' : ''}'
        : '';
    final backend = kIsWeb ? 'WebGPU/Wasm' : 'Metal';
    final shot = _walk?.activeShot;
    final posLine = shot != null
        ? 'pos (${shot.pos[0].toStringAsFixed(1)}, ${shot.pos[1].toStringAsFixed(1)}, ${shot.pos[2].toStringAsFixed(1)})'
        : (_walk != null
              ? 'pos (${_walk!.x.toStringAsFixed(1)}, ${_walk!.y.toStringAsFixed(1)}, ${_walk!.z.toStringAsFixed(1)})'
              : '');
    return '${_fps.round()} fps  $_lastDraws draws  ${(_lastTris / 1e6).toStringAsFixed(2)} M tris\n'
        '$lodLine\n'
        '${_tier.name} baked · Flutter Scene $backend · $posLine';
  }

  Widget _pillButton({required String label, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0x99000000),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: const Color(0x33FFFFFF)),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 12, color: Color(0xFFD8CFC0)),
        ),
      ),
    );
  }

  Widget _pillDropdown() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        color: const Color(0x99000000),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0x33FFFFFF)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _tier.name,
          isDense: true,
          dropdownColor: const Color(0xEE101218),
          style: const TextStyle(fontSize: 12, color: Color(0xFFD8CFC0)),
          items: const <DropdownMenuItem<String>>[
            DropdownMenuItem(value: 'high', child: Text('High')),
            DropdownMenuItem(value: 'medium', child: Text('Medium')),
            DropdownMenuItem(value: 'low', child: Text('Low')),
            DropdownMenuItem(value: 'phone', child: Text('Phone')),
          ],
          onChanged: (v) {
            if (v != null) _setTier(TownQualityTier.byName(v));
          },
        ),
      ),
    );
  }
}
