import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'main.dart' show LanternTownApp;
import 'render/town_passes.dart';
import 'town/town_levels.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final filming = Platform.environment.containsKey('FILM_PLAN');
  runApp(LanternTownApp(capture: filming ? _record : null));
}

// The shot list uses town coordinates, with north along Y and Z up.
PerspectiveCamera _camera(List<dynamic> sample) {
  final v = sample.cast<num>().map((n) => n.toDouble()).toList();
  final eye = vm.Vector3(v[1], v[3], -v[2]);
  final yaw = v[4], pitch = v[5], roll = v[6];
  final right = vm.Vector3(math.cos(yaw), 0, math.sin(yaw));
  final forward = vm.Vector3(
    math.sin(yaw) * math.cos(pitch),
    math.sin(pitch),
    -math.cos(yaw) * math.cos(pitch),
  );
  final up = right.cross(forward) * math.cos(roll) + right * math.sin(roll);
  return PerspectiveCamera(
    position: eye,
    target: eye + forward,
    up: up,
    fovRadiansY: v[7] * vm.degrees2Radians,
    fovNear: 0.08,
    fovFar: 1500,
  );
}

Future<void> _record(Scene scene, TownPrepPass prep, TownPostPass post) async {
  final file = File(Platform.environment['FILM_PLAN']!);
  final plan = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  final width = plan['width'] as int, height = plan['height'] as int;
  final outWidth = plan['outWidth'] as int;
  final outHeight = plan['outHeight'] as int;
  final fps = plan['fps'] as int;
  final samples = plan['samples'] as int;
  final warm = plan['warm'] as int;
  final region = ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  if (plan['msaa'] == true) scene.antiAliasingMode = AntiAliasingMode.msaa;
  prep.setPlanarWidth(plan['mirror'] as int, aspect: width / height);

  ui.Picture draw(List<dynamic> sample) {
    final time = (sample[0] as num).toDouble();
    prep.timeSec = post.timeSec = time;
    prep.forceMirrorNext = true;
    final rec = ui.PictureRecorder();
    scene.renderViews(
      [RenderView(camera: _camera(sample), layerMask: kLayerMain)],
      ui.Canvas(rec),
      region: region,
    );
    return rec.endRecording();
  }

  final watch = Stopwatch()..start();
  for (final take in plan['shots']) {
    final out = take['path'] as String;
    final frames = take['frames'] as List<dynamic>;
    final filters = [
      'scale=$outWidth:$outHeight:flags=lanczos+accurate_rnd:out_color_matrix=bt709:out_range=tv',
      'format=yuv420p',
      if (samples > 1) ...[
        'tmix=frames=$samples',
        "select='eq(mod(n,$samples),${samples - 1})'",
        'setpts=N/($fps*TB)',
      ],
    ];
    final encoder = await Process.start(
      Platform.environment['FFMPEG'] ?? 'ffmpeg',
      [
        '-loglevel',
        'error',
        '-y',
        '-f',
        'rawvideo',
        '-pixel_format',
        'rgba',
        '-video_size',
        '${width}x$height',
        '-framerate',
        '${fps * samples}',
        '-i',
        'pipe:0',
        '-filter_threads',
        '4',
        '-vf',
        filters.join(','),
        '-r',
        '$fps',
        '-fps_mode',
        'cfr',
        '-c:v',
        'libx264',
        '-threads',
        '8',
        '-preset',
        'fast',
        '-crf',
        '${plan["crf"]}',
        if (outHeight > outWidth) ...['-maxrate', '23M', '-bufsize', '24M'],
        '-colorspace',
        'bt709',
        '-color_primaries',
        'bt709',
        '-color_trc',
        'bt709',
        '-video_track_timescale',
        '60000',
        '-movflags',
        '+faststart',
        out,
      ],
    );
    final errors = stderr.addStream(encoder.stderr);
    stdout.writeln(
      'Recording $out, ${frames.length} samples at ${watch.elapsed}',
    );
    prep.resetMirror();
    for (var n = 0; n < warm; n++) {
      draw(frames.first as List<dynamic>).dispose();
    }
    // Read back in parallel, then drain in camera order.
    final pending = <Future<void>>[];
    for (var n = 0; n < frames.length; n++) {
      final pic = draw(frames[n] as List<dynamic>);
      final image = await pic.toImage(width, height);
      pic.dispose();
      final previous = pending.lastOrNull;
      final readback = image.toByteData(format: ui.ImageByteFormat.rawRgba);
      pending.add(() async {
        final data = (await readback)!;
        image.dispose();
        await previous;
        encoder.stdin.add(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        await encoder.stdin.flush();
      }());
      if (pending.length >= 3) await pending.removeAt(0);
      if ((n + 1) % 120 == 0) {
        stdout.writeln('  ${n + 1} of ${frames.length} at ${watch.elapsed}');
      }
    }
    await Future.wait(pending);
    await encoder.stdin.close();
    final result = await encoder.exitCode;
    await errors;
    if (result != 0) throw StateError('ffmpeg exited with $result');
    stdout.writeln('Finished $out at ${watch.elapsed}');
  }
}
