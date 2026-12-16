import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'nav.dart';
import 'town_manifest.dart';

// First-person walking controller and review viewpoints (`web/master/walk.js`).
// Town coordinates: X east, Y north, Z up. Scene coordinates: (x, z, -y).

class TownWalkController {
  TownWalkController({
    required this.nav,
    required this.spawnPos,
    required this.spawnYawDeg,
    required this.shots,
  }) : _pos = WalkPos(
         x: spawnPos[0],
         y: spawnPos[1],
         z: nav.groundAt(spawnPos[0], spawnPos[1], 50.0) ?? 0.0,
       ),
       yaw = spawnYawDeg * math.pi / 180.0 {
    _eyeZ = _pos.z;
  }

  static const double walkSpeed = 2.2;
  static const double runSpeed = 4.5;
  static const double eyeHeight = 1.65;
  static const double walkFovDeg = 62.0;

  final TownNav nav;
  final List<double> spawnPos;
  final double spawnYawDeg;
  final List<TownShot> shots;

  final WalkPos _pos;
  double yaw;
  double pitch = 0.0;
  double _eyeZ = 0.0;
  double _bob = 0.0;

  TownShot? activeShot;
  int _shotIndex = -1;

  double get x => _pos.x;
  double get y => _pos.y;
  double get z => _pos.z;

  void resetToSpawn() {
    activeShot = null;
    _shotIndex = -1;
    _pos.x = spawnPos[0];
    _pos.y = spawnPos[1];
    _pos.z = nav.groundAt(_pos.x, _pos.y, 50.0) ?? 0.0;
    _eyeZ = _pos.z;
    yaw = spawnYawDeg * math.pi / 180.0;
    pitch = 0.0;
    _bob = 0.0;
  }

  bool selectShotByName(String name) {
    final idx = shots.indexWhere((s) => s.name == name);
    if (idx < 0) return false;
    _shotIndex = idx;
    activeShot = shots[idx];
    return true;
  }

  TownShot? nextViewpoint() {
    if (shots.isEmpty) return null;
    _shotIndex = (_shotIndex + 1) % shots.length;
    activeShot = shots[_shotIndex];
    return activeShot;
  }

  void leaveView() {
    final shot = activeShot;
    if (shot == null) return;
    final dx = shot.target[0] - shot.pos[0];
    final dy = shot.target[1] - shot.pos[1];
    final dz = shot.target[2] - shot.pos[2];
    yaw = math.atan2(-dx, dy);
    pitch = math.atan2(dz, math.sqrt(dx * dx + dy * dy)).clamp(-1.35, 1.35);
    final g = nav.groundAt(shot.pos[0], shot.pos[1], shot.pos[2]);
    if (g != null && shot.pos[2] - g < 2.6) {
      _pos.x = shot.pos[0];
      _pos.y = shot.pos[1];
      _pos.z = _eyeZ = g;
    }
    activeShot = null;
  }

  void lookDelta(double dx, double dy, {double sensitivity = 0.0032}) {
    leaveView();
    yaw -= dx * sensitivity;
    pitch = (pitch - dy * sensitivity).clamp(-1.35, 1.35);
  }

  void update(
    double dt, {
    required double forward,
    required double strafe,
    required double yawRate,
    required bool run,
  }) {
    if (yawRate != 0.0) {
      leaveView();
      yaw += yawRate * dt;
    }
    final m = math.sqrt(forward * forward + strafe * strafe);
    if (m > 0.05) {
      leaveView();
      final speed =
          (run || m > 1.25 ? runSpeed : walkSpeed) * math.min(1.0, m) * dt;
      final f = forward / m;
      final s = strafe / m;
      // Yaw 0 looks north (+Y town / -Z scene); right is +X.
      final dx = (-math.sin(yaw) * f + math.cos(yaw) * s) * speed;
      final dy = (math.cos(yaw) * f + math.sin(yaw) * s) * speed;
      final ox = _pos.x;
      final oy = _pos.y;
      nav.move(_pos, dx, dy);
      final moved = math.sqrt(
        (_pos.x - ox) * (_pos.x - ox) + (_pos.y - oy) * (_pos.y - oy),
      );
      _bob += moved * 2.1;
    }
    _eyeZ += (_pos.z - _eyeZ) * math.min(1.0, dt * 10.0);
  }

  PerspectiveCamera buildCamera() {
    final shot = activeShot;
    if (shot != null) {
      return PerspectiveCamera(
        fovRadiansY: shot.fov * vm.degrees2Radians,
        fovNear: 0.08,
        fovFar: 1500.0,
        position: vm.Vector3(shot.pos[0], shot.pos[2], -shot.pos[1]),
        target: vm.Vector3(shot.target[0], shot.target[2], -shot.target[1]),
        up: vm.Vector3(0.0, 1.0, 0.0),
      );
    }

    final camY = _eyeZ + eyeHeight + math.sin(_bob * 2.0) * 0.018;
    final pos = vm.Vector3(_pos.x, camY, -_pos.y);
    final cosP = math.cos(pitch);
    // YXZ rotation matching Three.js: yaw 0 looks along -Z, +yaw turns left.
    final fwd = vm.Vector3(
      -math.sin(yaw) * cosP,
      math.sin(pitch),
      -math.cos(yaw) * cosP,
    );
    return PerspectiveCamera(
      fovRadiansY: walkFovDeg * vm.degrees2Radians,
      fovNear: 0.08,
      fovFar: 1500.0,
      position: pos,
      target: pos + fwd,
      up: vm.Vector3(0.0, 1.0, 0.0),
    );
  }
}
