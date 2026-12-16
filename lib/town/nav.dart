import 'dart:math' as math;

// Walkable regions and collision resolution (`web/glbtown/nav.js`).
// Town coordinates: X east, Y north, Z up. Scene coordinates: (x, z, -y).

class WalkRamp {
  const WalkRamp({
    required this.ox,
    required this.oy,
    required this.dx,
    required this.dy,
    required this.len,
    required this.z0,
    required this.z1,
  });

  final double ox, oy, dx, dy, len, z0, z1;
}

class WalkArch {
  const WalkArch({required this.axisX, required this.rise});
  final bool axisX;
  final double rise;
}

class WalkRegion {
  const WalkRegion({
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.z,
    this.ramp,
    this.arch,
  });

  final double minX, minY, maxX, maxY, z;
  final WalkRamp? ramp;
  final WalkArch? arch;
}

class WalkCollider {
  const WalkCollider({
    required this.isCircle,
    required this.cx,
    required this.cy,
    this.rad = 0.0,
    this.hx = 0.0,
    this.hy = 0.0,
    this.cosA = 1.0,
    this.sinA = 0.0,
    this.zMin,
    this.zMax,
  });

  final bool isCircle;
  final double cx, cy, rad, hx, hy, cosA, sinA;
  final double? zMin, zMax;
}

class WalkPos {
  WalkPos({required this.x, required this.y, required this.z});
  double x;
  double y;
  double z;
}

class TownNav {
  TownNav({required this.regions, required this.colliders});

  static const double radius = 0.3;
  static const double maxStepUp = 0.5;
  static const double maxStepDown = 0.6;
  static const double headClearance = 1.9;

  final List<WalkRegion> regions;
  final List<WalkCollider> colliders;

  factory TownNav.fromWalkData(Map<String, dynamic> data) {
    final regionsRaw = data['regions'] as List<dynamic>? ?? const [];
    final regions = regionsRaw.map((raw) {
      final m = raw as Map<String, dynamic>;
      final rect = (m['rect'] as List<dynamic>)
          .map((v) => (v as num).toDouble())
          .toList();
      WalkRamp? ramp;
      if (m['ramp'] != null) {
        final q = m['ramp'] as Map<String, dynamic>;
        final o = q['o'] as List<dynamic>;
        final d = q['d'] as List<dynamic>;
        ramp = WalkRamp(
          ox: (o[0] as num).toDouble(),
          oy: (o[1] as num).toDouble(),
          dx: (d[0] as num).toDouble(),
          dy: (d[1] as num).toDouble(),
          len: (q['len'] as num).toDouble(),
          z0: (q['z0'] as num).toDouble(),
          z1: (q['z1'] as num).toDouble(),
        );
      }
      WalkArch? arch;
      if (m['arch'] != null) {
        final a = m['arch'] as Map<String, dynamic>;
        arch = WalkArch(
          axisX: a['axis'] == 'x',
          rise: (a['rise'] as num).toDouble(),
        );
      }
      return WalkRegion(
        minX: rect[0],
        minY: rect[1],
        maxX: rect[2],
        maxY: rect[3],
        z: (m['z'] as num?)?.toDouble() ?? 0.0,
        ramp: ramp,
        arch: arch,
      );
    }).toList();

    final collidersRaw = data['colliders'] as List<dynamic>? ?? const [];
    final colliders = collidersRaw.map((raw) {
      final c = raw as Map<String, dynamic>;
      final center = c['c'] as List<dynamic>;
      final cx = (center[0] as num).toDouble();
      final cy = (center[1] as num).toDouble();
      final zRange = c['z'] as List<dynamic>?;
      final zMin = zRange != null ? (zRange[0] as num).toDouble() : null;
      final zMax = zRange != null ? (zRange[1] as num).toDouble() : null;
      if (c['t'] == 'c') {
        return WalkCollider(
          isCircle: true,
          cx: cx,
          cy: cy,
          rad: (c['rad'] as num).toDouble(),
          zMin: zMin,
          zMax: zMax,
        );
      }
      final h = c['h'] as List<dynamic>;
      final a = ((c['r'] as num?)?.toDouble() ?? 0.0) * math.pi / 180.0;
      return WalkCollider(
        isCircle: false,
        cx: cx,
        cy: cy,
        hx: (h[0] as num).toDouble(),
        hy: (h[1] as num).toDouble(),
        cosA: math.cos(a),
        sinA: math.sin(a),
        zMin: zMin,
        zMax: zMax,
      );
    }).toList();

    return TownNav(regions: regions, colliders: colliders);
  }

  double heightOf(WalkRegion r, double x, double y) {
    final ramp = r.ramp;
    if (ramp != null) {
      final t = (((x - ramp.ox) * ramp.dx + (y - ramp.oy) * ramp.dy) / ramp.len)
          .clamp(0.0, 1.0);
      return ramp.z0 + (ramp.z1 - ramp.z0) * t;
    }
    final arch = r.arch;
    if (arch != null) {
      final t = arch.axisX
          ? (x - r.minX) / (r.maxX - r.minX)
          : (y - r.minY) / (r.maxY - r.minY);
      final k = 2.0 * t - 1.0;
      return r.z + arch.rise * (1.0 - k * k);
    }
    return r.z;
  }

  /// Highest walkable surface at town `(x, y)` reachable from height `z`.
  double? groundAt(double x, double y, double z) {
    double? best;
    for (final r in regions) {
      if (x < r.minX || x > r.maxX || y < r.minY || y > r.maxY) continue;
      final h = heightOf(r, x, y);
      if (h <= z + maxStepUp) {
        if (best == null || h > best) best = h;
      } else if (h < z + headClearance) {
        return null;
      }
    }
    if (best != null && best < z - maxStepDown) return null;
    return best;
  }

  /// Highest walkable surface below scene-space `(sx, sy, sz)`.
  double? pavingUnder(double sx, double sy, double sz) {
    final ty = -sz;
    double? best;
    for (final r in regions) {
      if (sx < r.minX || sx > r.maxX || ty < r.minY || ty > r.maxY) continue;
      final h = heightOf(r, sx, ty);
      if (h <= sy - 0.3 && (best == null || h > best)) best = h;
    }
    return best;
  }

  bool resolve(WalkPos p, double z) {
    var hit = false;
    for (final c in colliders) {
      if (c.zMin != null && c.zMax != null) {
        if (c.zMax! < z + 0.3 || c.zMin! > z + 1.7) continue;
      }
      if (c.isCircle) {
        final dx = p.x - c.cx;
        final dy = p.y - c.cy;
        final rSum = c.rad + radius;
        final d2 = dx * dx + dy * dy;
        if (d2 >= rSum * rSum) continue;
        final d = d2 > 0.0 ? math.sqrt(d2) : 1e-6;
        p.x = c.cx + dx / d * rSum;
        p.y = c.cy + dy / d * rSum;
        hit = true;
      } else {
        final dx = p.x - c.cx;
        final dy = p.y - c.cy;
        final lx = dx * c.cosA + dy * c.sinA;
        final ly = -dx * c.sinA + dy * c.cosA;
        final qx = lx.clamp(-c.hx, c.hx);
        final qy = ly.clamp(-c.hy, c.hy);
        final ex = lx - qx;
        final ey = ly - qy;
        final d2 = ex * ex + ey * ey;
        if (d2 >= radius * radius) continue;
        double nx, ny;
        if (d2 > 1e-10) {
          final d = math.sqrt(d2);
          nx = qx + ex / d * radius;
          ny = qy + ey / d * radius;
        } else {
          final px = c.hx - lx.abs();
          final py = c.hy - ly.abs();
          if (px < py) {
            nx = (lx >= 0.0 ? 1.0 : -1.0) * (c.hx + radius);
            ny = ly;
          } else {
            nx = lx;
            ny = (ly >= 0.0 ? 1.0 : -1.0) * (c.hy + radius);
          }
        }
        p.x = c.cx + nx * c.cosA - ny * c.sinA;
        p.y = c.cy + nx * c.sinA + ny * c.cosA;
        hit = true;
      }
    }
    return hit;
  }

  void move(WalkPos pos, double dx, double dy) {
    final steps = math.max(1, (math.sqrt(dx * dx + dy * dy) / 0.2).ceil());
    final probe = WalkPos(x: 0.0, y: 0.0, z: 0.0);
    final tries = <(double, double)>[
      (dx / steps, dy / steps),
      (dx / steps, 0.0),
      (0.0, dy / steps),
    ];
    for (var i = 0; i < steps; i++) {
      for (final (sx, sy) in tries) {
        if (sx == 0.0 && sy == 0.0) continue;
        probe.x = pos.x + sx;
        probe.y = pos.y + sy;
        resolve(probe, pos.z);
        resolve(probe, pos.z);
        final g = groundAt(probe.x, probe.y, pos.z);
        if (g == null) continue;
        pos.x = probe.x;
        pos.y = probe.y;
        pos.z = g;
        break;
      }
    }
  }
}
