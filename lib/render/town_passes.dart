import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as internal_gpu;
import 'package:vector_math/vector_math.dart' as vm;

import '../town/light_grid.dart';
import '../town/nav.dart';
import '../town/town_geometry.dart';
import '../town/town_levels.dart';
import '../town/town_manifest.dart';

// TownPrepPass renders the reflection before the main view.
// TownPostPass reads fog scattering from alpha and composites the bloom pyramid.

class TownRenderSettings {
  bool groundShadows = true;
  bool lensFlare = false;
  bool mirrorEnabled = true;
  double exposure = 0.72;
  double bloomIntensity = 0.14;
  double bloomSpread = 0.70;
  double fogScatter = 0.70;
  double flareIntensity = 0.25;
}

/// Packs the shared `TownFragParams` std140 UBO consumed by all 5 town materials.
class TownFragUniforms {
  TownFragUniforms({
    required TownManifest manifest,
    required TownLightGrid lightGrid,
  }) {
    // 20 vec4s + 1 mat4 (4 vec4s) + 39 vec4s (relief/rough/metal) = 63 vec4s = 252 floats.
    // Layout matches `TownFragParams` in `lt_surface.frag` / `lt_surface_fine.frag`.
    _initStatic(manifest, lightGrid);
  }

  // 248 active floats (992 bytes) padded to 256 floats (1024 bytes) for mat4 struct alignment.
  static const int floatCount = 256;
  final Float32List data = Float32List(floatCount);

  void _initStatic(TownManifest manifest, TownLightGrid grid) {
    // Fog color: lerp((0.016, 0.026, 0.058), (0.085, 0.07, 0.075), haze=0.35).
    const haze = 0.35;
    data[4] = 0.016 + (0.085 - 0.016) * haze;
    data[5] = 0.026 + (0.070 - 0.026) * haze;
    data[6] = 0.058 + (0.075 - 0.058) * haze;
    data[7] = 0.0075; // fog density

    data[8] = 18.0; // fog height
    data[9] = 0.0; // mist
    data[10] = 5.0; // mist height
    data[11] = 0.04; // air density for fog scattering share

    final md = vm.Vector3(
      manifest.moonDir[0],
      manifest.moonDir[1],
      manifest.moonDir[2],
    )..normalize();
    data[12] = md.x;
    data[13] = md.y;
    data[14] = md.z;
    data[15] = manifest.moonIntensity * 0.5;

    data[16] = manifest.moonCol[0];
    data[17] = manifest.moonCol[1];
    data[18] = manifest.moonCol[2];
    data[19] = manifest.sourceRadius * manifest.sourceRadius;

    data[20] = manifest.skyCol[0];
    data[21] = manifest.skyCol[1];
    data[22] = manifest.skyCol[2];
    data[23] = 24.0; // fineR

    data[24] = manifest.groundCol[0];
    data[25] = manifest.groundCol[1];
    data[26] = manifest.groundCol[2];
    data[27] = 0.0; // normalsOn

    data[28] = 2.0; // knee
    data[29] = 2.8; // kneeGlow
    data[30] = 1.5; // hdrGlow
    data[31] = 2.5; // hdrHot

    data[32] = 48.0; // hdrTop
    data[33] = 8.0; // hdrCore
    data[34] = 2.5; // hdrNeon
    data[35] = manifest.cutAux;

    data[36] = manifest.wetAmount;
    data[37] = manifest.puddleRough;
    data[38] = manifest.filmRough;
    data[39] = manifest.poolCap;

    final gao = manifest.gao;
    data[40] = gao.x0;
    data[41] = gao.z0;
    data[42] = gao.sx;
    data[43] = gao.sz;

    data[44] = gao.h0;
    data[45] = gao.hs;
    data[46] = gao.floor;
    data[47] = 0.0; // gaoOn

    final gsh = manifest.gsh;
    data[48] = gsh.band[0];
    data[49] = gsh.band[1];
    data[50] = gsh.band[2];
    data[51] = gsh.band[3];

    data[52] = gsh.cF[0];
    data[53] = gsh.cF[1];
    data[54] = gsh.cF[2];
    data[55] = 1.0; // gshOn

    data[56] = gsh.cD[0];
    data[57] = gsh.cD[1];
    data[58] = gsh.cD[2];
    data[59] = math.max(0.0, math.log(3.0 / gao.texel) / math.ln2);

    data[60] = grid.x0;
    data[61] = grid.z0;
    data[62] = grid.cellSize;
    data[63] = grid.reachFalloff;

    data[64] = grid.nx.toDouble();
    data[65] = grid.nz.toDouble();
    data[66] = grid.strideTexels.toDouble();
    data[67] = grid.k.toDouble();

    // mat4 mirror_vp at floats 68..83 (identity initially).
    data[68] = 1.0;
    data[73] = 1.0;
    data[78] = 1.0;
    data[83] = 1.0;

    // mirror_info at floats 84..87.
    data[84] = 0.0; // groundY
    data[85] = 288.0; // focal
    data[86] = 0.0; // mirrorOn
    data[87] = manifest.capUp;

    // norm_info at floats 88..91.
    data[88] = manifest.normalStartLayer.toDouble();
    data[89] = (manifest.normalStartLayer + manifest.normalFiles.length)
        .toDouble();
    data[90] = math.max(1, manifest.normalFiles.length).toDouble();
    data[91] = 0.0; // mirrorPassActive

    // relief[13] at 96..147, rough_tbl[13] at 148..199, metal_tbl[13] at 200..251.
    // Wait: check offset of relief[13]!
    // floats 0..67 = 17 vec4s (272 bytes)
    // floats 68..83 = mat4 mirror_vp (4 vec4s, 64 bytes)
    // floats 84..87 = mirror_info (1 vec4)
    // floats 88..91 = norm_info (1 vec4)
    // So relief[0] starts at float 92!
    // 92 + 52 = 144 (rough_tbl), 144 + 52 = 196 (metal_tbl), 196 + 52 = 248 total floats!
    // Let's write at exact std140 offsets: 92, 144, 196!
    for (var i = 0; i < manifest.relief.length && i < 52; i++) {
      data[92 + i] = manifest.relief[i];
    }
    for (var i = 0; i < manifest.rough.length && i < 52; i++) {
      data[144 + i] = manifest.rough[i];
    }
    for (var i = 0; i < manifest.metal.length && i < 52; i++) {
      data[196 + i] = manifest.metal[i];
    }
  }

  ByteData get byteView => ByteData.sublistView(data);

  void setCamAndTime(vm.Vector3 camPos, double timeSec) {
    data[0] = camPos.x;
    data[1] = camPos.y;
    data[2] = camPos.z;
    data[3] = timeSec;
  }

  void setFineR(double r) => data[23] = r;
  void setNormalsOn(bool on) => data[27] = on ? 1.0 : 0.0;
  void setGaoOn(bool on) => data[47] = on ? 1.0 : 0.0;
  void setGshOn(bool on) => data[55] = on ? 1.0 : 0.0;
  void setMirrorPassActive(bool active) => data[91] = active ? 1.0 : 0.0;

  void setMirrorState({
    required vm.Matrix4 vp,
    required double groundY,
    required double focal,
    required bool on,
  }) {
    data.setRange(68, 84, vp.storage);
    data[84] = groundY;
    data[85] = focal;
    data[86] = on ? 1.0 : 0.0;
  }
}

class TownPrepPass extends CustomRenderPass {
  TownPrepPass({
    required this.manifest,
    required this.nav,
    required this.settings,
    required this.fragUniforms,
    required this.passOverrides,
    required this.dummyBlackTex,
    required this.onBindMirrorTex,
    required this.onSyncMaterialUniforms,
    required this.haloGeom,
    required this.flameGeom,
    required int planarWidth,
  }) : _planarWidth = planarWidth;

  final TownManifest manifest;
  final TownNav nav;
  final TownRenderSettings settings;
  final TownFragUniforms fragUniforms;
  final TownPassOverrides passOverrides;
  final gpu.Texture dummyBlackTex;
  final void Function(gpu.Texture mirrorTex) onBindMirrorTex;
  final void Function(vm.Vector3 camPos, double timeSec) onSyncMaterialUniforms;
  final TownSpriteGeometry haloGeom;
  final TownSpriteGeometry flameGeom;

  int _planarWidth;
  double _planarAspect = 16 / 9;
  gpu.Texture? _mirrorTex;
  int _mirrorW = 0;
  int _mirrorH = 0;

  double _mirrorLevel = 0.0;
  bool _hasMirror = false;
  bool forceMirrorNext = true;
  int _idleTick = 0;
  final vm.Vector3 _lastCamPos = vm.Vector3(1e9, 1e9, 1e9);
  final vm.Vector3 _lastCamTarget = vm.Vector3(1e9, 1e9, 1e9);
  final vm.Matrix4 _mirrorVp = vm.Matrix4.identity();
  double timeSec = 0.0;

  @override
  String get name => 'TownPrep';

  void resetMirror() {
    _hasMirror = false;
    forceMirrorNext = true;
  }

  @override
  RenderStage get stage => RenderStage.beforeScene;

  void setPlanarWidth(int width, {double aspect = 16 / 9}) {
    if (_planarWidth != width || _planarAspect != aspect) {
      _planarAspect = aspect;
      _planarWidth = width;
      forceMirrorNext = true;
    }
  }

  void _ensureMirrorTexture() {
    final w = math.max(64, _planarWidth);
    final h = math.max(36, (w / _planarAspect).round());
    if (_mirrorTex != null && _mirrorW == w && _mirrorH == h) return;
    _mirrorW = w;
    _mirrorH = h;
    _mirrorTex = internal_gpu.gpuContext.createTexture(
      internal_gpu.StorageMode.devicePrivate,
      w,
      h,
      format: internal_gpu.PixelFormat.r16g16b16a16Float,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
      mipLevelCount: math.min(6, internal_gpu.Texture.fullMipCount(w, h)),
    );
    _hasMirror = false;
    forceMirrorNext = true;
  }

  void _updateSpriteBasis(Camera cam) {
    final fwd = cam.forward.clone();
    if (fwd.length2 > 1e-10) {
      fwd.normalize();
    } else {
      fwd.setValues(0.0, 0.0, -1.0);
    }
    final right = fwd.cross(cam.up);
    if (right.length2 > 1e-10) {
      right.normalize();
    } else {
      right.setValues(1.0, 0.0, 0.0);
    }
    final up = right.cross(fwd)..normalize();
    haloGeom.setCameraBasis(right, up);
    flameGeom.setCameraBasis(right, up);
  }

  @override
  void execute(RenderPassContext context) {
    final mainCam = context.camera;
    final eye = mainCam.position;
    final fwd = mainCam.forward.clone();
    if (fwd.length2 > 1e-10) {
      fwd.normalize();
    } else {
      fwd.setValues(0.0, 0.0, -1.0);
    }
    final target = eye + fwd;

    if (settings.mirrorEnabled) {
      _ensureMirrorTexture();
      final still =
          (eye - _lastCamPos).length2 < 1e-8 &&
          (target - _lastCamTarget).length2 < 1e-8;
      var shouldRender = forceMirrorNext || !_hasMirror;
      if (!shouldRender) {
        if (still) {
          _idleTick = (_idleTick + 1) % 6;
          shouldRender = _idleTick == 0;
        } else {
          shouldRender = true;
        }
      }

      if (shouldRender && _mirrorTex != null) {
        forceMirrorNext = false;
        _lastCamPos.setFrom(eye);
        _lastCamTarget.setFrom(target);

        var g = nav.pavingUnder(eye.x, eye.y, eye.z) ?? _mirrorLevel;
        g = math.min(g, eye.y - 0.1);
        _mirrorLevel = !_hasMirror
            ? g
            : (_mirrorLevel + (g - _mirrorLevel) * 0.2);
        g = math.min(_mirrorLevel, eye.y - 0.1);

        final mEye = vm.Vector3(eye.x, 2.0 * g - eye.y, eye.z);
        final mTarget = vm.Vector3(
          eye.x + fwd.x,
          2.0 * g - (eye.y + fwd.y),
          eye.z + fwd.z,
        );
        final mUp = vm.Vector3(mainCam.up.x, -mainCam.up.y, mainCam.up.z);

        // Widened FOV by 1.3x horizontally & vertically (`mirror.js` wide = 1.3).
        final baseFovY = mainCam.projection is PerspectiveProjection
            ? (mainCam.projection as PerspectiveProjection).fovRadiansY
            : 62.0 * vm.degrees2Radians;
        final wideFovY = 2.0 * math.atan(math.tan(baseFovY * 0.5) * 1.3);
        final mirrorCam = PerspectiveCamera(
          fovRadiansY: wideFovY,
          fovNear: 0.08,
          fovFar: 1500.0,
          position: mEye,
          target: mTarget,
          up: mUp,
        );

        // Compute VP and focal length matching `mirror.js` (`e[5] * height / 2`).
        final mSize = Size2D(_mirrorW.toDouble(), _mirrorH.toDouble());
        _mirrorVp.setFrom(mirrorCam.getViewTransform(mSize));
        final focal = (1.0 / math.tan(wideFovY * 0.5)) * (_mirrorH * 0.5);

        // Bind dummy mirror texture during mirror pass to avoid WebGPU read+write hazard.
        onBindMirrorTex(dummyBlackTex);
        passOverrides
          ..pullAllX = 0.12
          ..pullAllY = 0.0
          ..clipEnabled = 1.0
          ..clipY = g;
        fragUniforms
          ..setMirrorPassActive(true)
          ..setMirrorState(vp: _mirrorVp, groundY: g, focal: focal, on: false);
        onSyncMaterialUniforms(mEye, timeSec);
        _updateSpriteBasis(mirrorCam);

        context.drawLitScene(
          target: _mirrorTex!,
          layerMask: kLayerMirror,
          camera: mirrorCam,
          clearColor: vm.Vector4(0.008, 0.012, 0.024, 1.0),
          depthMode: SubSceneDepthMode.clear,
          includeSkybox: false,
          enableMsaa: true,
        );

        // Generate 6-level Karis-weighted 13-tap mipchain on `_mirrorTex`.
        context.generateMipmaps(_mirrorTex!, filter: MipmapFilter.tent13Karis);

        _hasMirror = true;
        fragUniforms.setMirrorState(
          vp: _mirrorVp,
          groundY: g,
          focal: focal,
          on: true,
        );
      }
    } else {
      fragUniforms.setMirrorState(
        vp: _mirrorVp,
        groundY: _mirrorLevel,
        focal: 288.0,
        on: false,
      );
    }

    // Restore main-pass uniforms, mirror texture binding, and sprite camera basis.
    passOverrides
      ..pullAllX = 0.0
      ..pullAllY = 0.0
      ..clipEnabled = 0.0
      ..clipY = -1e6;
    fragUniforms.setMirrorPassActive(false);
    onBindMirrorTex(
      (settings.mirrorEnabled && _hasMirror && _mirrorTex != null)
          ? _mirrorTex!
          : dummyBlackTex,
    );
    onSyncMaterialUniforms(eye, timeSec);
    _updateSpriteBasis(mainCam);
  }
}

class TownPostPass extends CustomRenderPass {
  TownPostPass({
    required this.shaderLibrary,
    required this.settings,
    required this.dummyBlackTex,
    required this.tier,
  });

  final gpu.ShaderLibrary shaderLibrary;
  final TownRenderSettings settings;
  final gpu.Texture dummyBlackTex;
  TownQualityTier tier;
  double timeSec = 0.0;

  static const List<double> _kFogOctaves = <double>[
    0.1,
    0.27,
    0.45,
    0.55,
    0.45,
    0.38,
    0.23,
    0.0,
  ];

  static final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    mipFilter: gpu.MipFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  String get name => 'TownPost';

  @override
  RenderStage get stage => RenderStage.beforeToneMapping;

  @override
  void execute(RenderPassContext context) {
    final w = math.max(1, context.dimensions.width.round());
    final h = math.max(1, context.dimensions.height.round());
    final levels = tier.bloomLevels.clamp(1, 6);
    final div = tier.bloomDivisor >= 4 ? 4 : 2;
    final o0 = div >= 4 ? 1 : 0;

    final downShader = shaderLibrary['LtDownsampleFragment']!;
    final blurShader = shaderLibrary['LtBlurFragment']!;
    final brightShader = shaderLibrary['LtFlareBrightFragment']!;
    final flareShader = shaderLibrary['LtFlareFragment']!;
    final finalShader = shaderLibrary['LtFinalFragment']!;

    // 1. NaturalBloom initial downsample (with fog-weighted alpha).
    final scale0 = 1.0 / div;
    final downTex = context.createTransientTarget(
      'lt_nb_down',
      format: RenderTargetFormat.rgba16Float,
      scale: scale0,
    );
    context.applyShader(
      downShader,
      target: downTex,
      textures: <String, gpu.Texture>{'src_tex': context.currentColor},
      samplers: <String, gpu.SamplerOptions>{'src_tex': _linearClamp},
      uniforms: <String, ByteData>{
        'DownsampleParams': ByteData.sublistView(
          Float32List.fromList(<double>[
            1.0 / w,
            1.0 / h,
            div >= 4 ? 2.0 : 1.0,
            0.0,
          ]),
        ),
      },
      bindInputColor: false,
    );

    // 2. 6-level separable 9-tap Gaussian blur pyramid (`natbloom.js`).
    final vTargets = <gpu.Texture>[];
    var src = downTex;
    var curScale = scale0;
    for (var i = 0; i < levels; i++) {
      final lw = math.max(1, (w * curScale).round());
      final lh = math.max(1, (h * curScale).round());
      final hTex = context.createTransientTarget(
        'lt_nb_h$i',
        format: RenderTargetFormat.rgba16Float,
        scale: curScale,
      );
      final vTex = context.createTransientTarget(
        'lt_nb_v$i',
        format: RenderTargetFormat.rgba16Float,
        scale: curScale,
      );
      context.applyShader(
        blurShader,
        target: hTex,
        textures: <String, gpu.Texture>{'src_tex': src},
        samplers: <String, gpu.SamplerOptions>{'src_tex': _linearClamp},
        uniforms: <String, ByteData>{
          'BlurParams': ByteData.sublistView(
            Float32List.fromList(<double>[1.0 / lw, 0.0, 0.0, 0.0]),
          ),
        },
        bindInputColor: false,
      );
      context.applyShader(
        blurShader,
        target: vTex,
        textures: <String, gpu.Texture>{'src_tex': hTex},
        samplers: <String, gpu.SamplerOptions>{'src_tex': _linearClamp},
        uniforms: <String, ByteData>{
          'BlurParams': ByteData.sublistView(
            Float32List.fromList(<double>[0.0, 1.0 / lh, 0.0, 0.0]),
          ),
        },
        bindInputColor: false,
      );
      vTargets.add(vTex);
      src = vTex;
      curScale *= 0.5;
    }

    // 3. Optional chromatic lens flare (`natbloom.js`).
    var flareTex = dummyBlackTex;
    if (settings.lensFlare && settings.flareIntensity > 0.0) {
      const fScale = 0.25;
      final fw = math.max(1, (w * fScale).round());
      final fh = math.max(1, (h * fScale).round());
      final bright0 = context.createTransientTarget(
        'lt_fl_bright0',
        format: RenderTargetFormat.rgba16Float,
        scale: fScale,
      );
      final brightH = context.createTransientTarget(
        'lt_fl_brightH',
        format: RenderTargetFormat.rgba16Float,
        scale: fScale,
      );
      final brightV = context.createTransientTarget(
        'lt_fl_brightV',
        format: RenderTargetFormat.rgba16Float,
        scale: fScale,
      );
      final flareOut = context.createTransientTarget(
        'lt_fl_out',
        format: RenderTargetFormat.rgba16Float,
        scale: fScale,
      );

      context.applyShader(
        brightShader,
        target: bright0,
        textures: <String, gpu.Texture>{'src_tex': context.currentColor},
        samplers: <String, gpu.SamplerOptions>{'src_tex': _linearClamp},
        uniforms: <String, ByteData>{
          'FlareBrightParams': ByteData.sublistView(
            Float32List.fromList(<double>[1.0 / w, 1.0 / h, 4.0, 2.0]),
          ),
        },
        bindInputColor: false,
      );
      context.applyShader(
        blurShader,
        target: brightH,
        textures: <String, gpu.Texture>{'src_tex': bright0},
        samplers: <String, gpu.SamplerOptions>{'src_tex': _linearClamp},
        uniforms: <String, ByteData>{
          'BlurParams': ByteData.sublistView(
            Float32List.fromList(<double>[1.0 / fw, 0.0, 0.0, 0.0]),
          ),
        },
        bindInputColor: false,
      );
      context.applyShader(
        blurShader,
        target: brightV,
        textures: <String, gpu.Texture>{'src_tex': brightH},
        samplers: <String, gpu.SamplerOptions>{'src_tex': _linearClamp},
        uniforms: <String, ByteData>{
          'BlurParams': ByteData.sublistView(
            Float32List.fromList(<double>[0.0, 1.0 / fh, 0.0, 0.0]),
          ),
        },
        bindInputColor: false,
      );
      context.applyShader(
        flareShader,
        target: flareOut,
        textures: <String, gpu.Texture>{'bright_tex': brightV},
        samplers: <String, gpu.SamplerOptions>{'bright_tex': _linearClamp},
        uniforms: <String, ByteData>{
          'FlareParams': ByteData.sublistView(
            Float32List.fromList(<double>[
              w / h,
              2.0,
              0.5,
              0.012,
              0.42,
              0.35,
              0.0,
              0.0,
            ]),
          ),
        },
        bindInputColor: false,
      );
      flareTex = flareOut;
    }

    // 4. Compute exact NaturalBloom octave weights (`natbloom.js` `_weights`).
    final eb = settings.bloomSpread * 5.0 - 2.5;
    const ef = 0.5 * 4.0 - 1.0; // fogSpread = 0.5 -> ef = 1.0
    final wb = List<double>.filled(6, 0.0);
    final wf = List<double>.filled(6, 0.0);
    var sb = 0.0;
    for (var i = 0; i < levels; i++) {
      wb[i] = math.pow(i + o0 + 1, eb).toDouble();
      sb += wb[i];
    }
    for (var i = 0; i < levels; i++) {
      wb[i] /= math.max(sb, 1e-6);
      final oct = _kFogOctaves[math.min(i + o0, _kFogOctaves.length - 2)];
      wf[i] = oct * math.pow(i + o0 + 1, ef).toDouble();
    }

    gpu.Texture bloomAt(int idx) =>
        idx < vTargets.length ? vTargets[idx] : dummyBlackTex;

    final finalU = Float32List.fromList(<double>[
      settings.bloomIntensity,
      settings.fogScatter,
      1.0,
      settings.lensFlare ? settings.flareIntensity : 0.0,
      settings.exposure,
      0.35, // vignette
      1.0, // contrast
      1.03, // saturation
      0.012, // grain
      timeSec,
      levels.toDouble(),
      0.0,
      wb[0], wb[1], wb[2], wb[3],
      wb[4], wb[5], 0.0, 0.0,
      wf[0], wf[1], wf[2], wf[3],
      wf[4], wf[5], 0.0, 0.0,
    ]);
    // Omitting target advances the render stage's color chain automatically.
    context.applyShader(
      finalShader,
      textures: <String, gpu.Texture>{
        'scene_tex': context.currentColor,
        'bloom0': bloomAt(0),
        'bloom1': bloomAt(1),
        'bloom2': bloomAt(2),
        'bloom3': bloomAt(3),
        'bloom4': bloomAt(4),
        'bloom5': bloomAt(5),
        'flare_tex': flareTex,
      },
      samplers: <String, gpu.SamplerOptions>{
        'scene_tex': _linearClamp,
        'bloom0': _linearClamp,
        'bloom1': _linearClamp,
        'bloom2': _linearClamp,
        'bloom3': _linearClamp,
        'bloom4': _linearClamp,
        'bloom5': _linearClamp,
        'flare_tex': _linearClamp,
      },
      uniforms: <String, ByteData>{
        'FinalPostParams': ByteData.sublistView(finalU),
      },
      bindInputColor: false,
    );
  }
}
