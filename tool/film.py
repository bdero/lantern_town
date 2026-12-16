"""Record the walk on macOS.

flutter build macos --debug --no-pub --target lib/film.dart
python3 tool/film.py build/film
python3 tool/film.py --vertical build/vertical
"""

import argparse
import json
import math
import os
import shutil
import subprocess
from math import atan2, cos, hypot, pi, radians, sin
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/macos/Build/Products/Debug/lantern_town.app/Contents/MacOS/lantern_town"

# Seconds and body position in metres, then the operator's pan, tilt and vertical FOV.
# Yaw turns clockwise from north. Keep reframing independent of foot placement.
TAKES = [
    (
        "gate",
        6.5,
        [
            (0, -1.35, -17.0, 1.42),
            (2.1, -1.12, -14.46, 1.49),
            (4.55, -0.72, -11.68, 1.57),
            (6.5, -0.84, -10.2, 1.55),
        ],
        [
            (0, 5, -5, 55),
            (0.6, 4, -3.6, 55),
            (2.65, -2, 9.1, 55),
            (3.32, -2.3, 8.3, 55),
            (5.55, -0.4, 5.4, 55),
            (6.5, 0.4, 5.6, 55),
        ],
    ),
    (
        "cafe",
        4.5,
        [
            (0, -5.76, -12.68, 1.52),
            (2.3, -7.58, -12.53, 1.54),
            (3.66, -8.19, -12.28, 1.56),
            (4.5, -8.28, -12.26, 1.56),
        ],
        [
            (0, -79.5, 8.8, 39),
            (1.16, -74.8, 8.1, 39),
            (3.55, -52, -3.0, 39),
            (4.5, -50.7, -1.9, 39),
        ],
    ),
    (
        "arcade",
        5.5,
        [
            (0, -19.65, 0.13, 1.60),
            (2.9, -23.41, -0.16, 1.57),
            (5.5, -26.86, -0.06, 1.59),
        ],
        [
            (0, -101, 3.4, 57),
            (1.8, -89.6, 8.5, 57),
            (2.24, -88.8, 8.2, 57),
            (4.82, -91.2, -0.35, 57),
            (5.5, -90.9, 0.4, 57),
        ],
    ),
    (
        "canal",
        5.5,
        [
            (0, -29.54, -11.1, 1.73),
            (2.73, -29.86, -9.09, 1.78),
            (4.62, -29.72, -7.45, 1.67),
            (5.5, -29.71, -7.35, 1.68),
        ],
        [
            (0, -49, -14, 48),
            (0.74, -48, -12.6, 48),
            (2.85, -33.8, -0.6, 48),
            (3.41, -32.8, 0.4, 47.5),
            (4.17, -32.3, -0.6, 39.2),
            (4.67, -32.6, -0.4, 39),
            (5.5, -33.1, 0.8, 38.3),
        ],
    ),
    (
        "market",
        4,
        [
            (0, 4.05, 7.80, 1.51),
            (2.34, 5.78, 8.4, 1.54),
            (4, 6.65, 8.88, 1.54),
        ],
        [
            (0, 87.5, 19, 33),
            (0.82, 84.8, 18.1, 33),
            (2.91, 57.5, 4.2, 33),
            (3.44, 55.4, 3.7, 33),
            (4, 56.1, 4.1, 33),
        ],
    ),
    (
        "fountain",
        5,
        [
            (0, -7.9, -1.04, 1.44),
            (2.27, -6.16, -0.74, 1.48),
            (3.9, -4.83, 0.02, 1.54),
            (5, -4.52, 0.64, 1.53),
        ],
        [
            (0, 77, 6.4, 39),
            (0.76, 78, 7.8, 39),
            (2.65, 83, 4.6, 39),
            (4.47, 96.6, -3.8, 39),
            (5, 100, -3.4, 39),
        ],
    ),
    (
        "tower",
        4.5,
        [
            (0, -6.15, 8.06, 1.55),
            (1.85, -5.34, 8.96, 1.57),
            (3.35, -5.09, 9.36, 1.63),
            (4.5, -5.14, 9.43, 1.62),
        ],
        [
            (0, -1, 12, 46),
            (0.67, 3.2, 14, 46),
            (2.78, 21.8, 42.8, 46),
            (3.42, 22.2, 43.8, 42),
            (4.5, 20.8, 42.2, 41),
        ],
    ),
    (
        "terrace",
        4.5,
        [
            (0, 18.1, -1.72, 3.67),
            (1.7, 16.96, -0.91, 3.69),
            (3.83, 15.45, 0.39, 3.69),
            (4.5, 15.27, 0.47, 3.68),
        ],
        [
            (0, -71.3, -0.3, 53),
            (1.19, -74, -2.8, 53),
            (3.63, -95, -8.5, 53),
            (4.5, -97.3, -7.6, 53),
        ],
    ),
    (
        "lanterns",
        5,
        [
            (0, 4.59, -12.38, 0.87),
            (1.9, 3.14, -12.64, 0.85),
            (3.96, 2.27, -12.35, 1.10),
            (5, 2.16, -12.32, 1.12),
        ],
        [
            (0, -13.5, -6.4, 57),
            (1.18, -16.6, -4.2, 57),
            (3.62, -10.4, 6.4, 57),
            (4.42, -10.2, 5.6, 57),
            (5, -10.3, 5.7, 57),
        ],
    ),
]


def curve(keys, t):
    """Cubic Hermite interpolation with flat tangents at reversals."""
    i = next((i for i in range(len(keys) - 1) if t <= keys[i + 1][0]), len(keys) - 2)
    dt = keys[i + 1][0] - keys[i][0]
    u = (t - keys[i][0]) / dt

    def slope(k, j):
        return (keys[k + 1][j] - keys[k][j]) / (keys[k + 1][0] - keys[k][0])

    def tangent(k, j):
        if k == 0 or k == len(keys) - 1:
            return slope(i, j)
        a, b = slope(k - 1, j), slope(k, j)
        return 2 * a * b / (a + b) if a * b > 0 else 0

    return tuple(
        keys[i][j]
        + (keys[i + 1][j] - keys[i][j]) * u * u * (3 - 2 * u)
        + dt * u * (1 - u) * ((1 - u) * tangent(i, j) - u * tangent(i + 1, j))
        for j in (1, 2, 3)
    )


def noise(x, seed):
    def grad(k):
        h = (k * 374761393 + seed * 668265263) & 0x7FFFFFFF
        h = ((h ^ (h >> 13)) * 1274126177) & 0x7FFFFFFF
        return ((h ^ (h >> 16)) & 0xFFFF) / 32767.5 - 1

    i = math.floor(x)
    f = x - i
    u = f**3 * (f * (6 * f - 15) + 10)
    return 2 * ((1 - u) * grad(i) * f + u * grad(i + 1) * (f - 1))


def wobble(t, hz, seed):
    return (
        0.60 * noise(t * hz, seed)
        + 0.28 * noise(t * hz * 2.17 + 3.1, seed + 1)
        + 0.12 * noise(t * hz * 4.63 + 7.7, seed + 2)
    )


def pose(take, index, start, t, stride):
    _, _, body, lens = take
    s = 7.18 + index * 13.34 + t
    x, y, z = curve(body, t)
    pan, tilt, fov = curve(lens, t)
    yaw, pitch = radians(pan), radians(tilt)
    # Lens drift, a slow weight transfer and small grip corrections.
    yaw += wobble(s, 0.35, 11) * 0.022 + wobble(s, 1.9, 17) * 0.003
    pitch += wobble(s, 0.3, 23) * 0.018 + wobble(s, 2.3, 29) * 0.0026 + noise(s * 0.22, 31) * 0.006
    roll = wobble(s, 0.25, 37) * 0.016 + wobble(s, 1.53, 101) * 0.0023
    dx = wobble(s, 0.2, 41) * 0.05
    dy = wobble(s, 0.27, 43) * 0.03
    dz = wobble(s, 0.17, 47) * 0.04
    # Alternating support feet move the body across the direction of travel.
    a = curve(body, t - 0.12)
    b = curve(body, t + 0.12)
    vx, vy = (b[0] - a[0]) / 0.24, (b[1] - a[1]) / 0.24
    speed = hypot(vx, vy)
    heading = atan2(vx, vy)
    weight = min(1.12, speed / 0.98) * (1 + 0.12 * noise(2.33 * s, 93))
    p = pi * stride
    shift = weight * (0.033 * sin(p - 0.65) + 0.004 * sin(3 * p + 0.12))
    rise = weight * (-0.016 * cos(2 * p - 0.51) - 0.003 * cos(4 * p - 0.17))
    along = weight * 0.009 * sin(2 * p + 0.07)
    x += cos(heading) * shift + sin(heading) * along
    y += -sin(heading) * shift + cos(heading) * along
    z += rise
    yaw += weight * (0.0027 * sin(p + 0.21) + 0.00072 * sin(3 * p - 0.62))
    pitch += weight * (0.00225 * sin(2 * p - 0.47) - 0.00064 * cos(4 * p - 0.38))
    roll += weight * (0.0044 * sin(p - 0.88) + 0.00065 * sin(2 * p - 0.24))
    # A turn loads one wrist. The torso catches up after the lens.
    lead = curve(lens, t + 0.05)
    lag = curve(lens, t - 0.24)
    roll += 0.023 * radians(lead[0] - lag[0]) / 0.29
    x += dx * cos(yaw) + dz * sin(yaw)
    y += -dx * sin(yaw) + dz * cos(yaw)
    z += dy
    return [start + t, x, y, z, yaw, pitch, roll, fov]


# Vertical FOV and framing offsets (pan, tilt) at the start and end of a take.
PORTRAIT = {
    "gate": (72, (-1.8, 4.0), (0, 0)),
    "cafe": (58, (6.0, -1.4), (-1.0, -0.4)),
    "arcade": (75, (2.5, 0), (0, 0)),
    "canal": (66, (-6, -3.4), (-0.4, -2.5)),
    "market": (49, (-2.2, 0), (0, 0)),
    "fountain": (60, (0, -1.5), (0, 4.5)),
    "tower": (61, (-3.4, 0), (-3.4, -3.2)),
    "terrace": (72, (-6.5, -2), (-2.4, 0)),
    "lanterns": (74, (0, 3.5), (0, 0)),
}


def sequence(index, fps, samples, contacts=None, vertical=False):
    take = TAKES[index]
    name, duration, body, lens = take
    if vertical:
        fov, first, last = PORTRAIT[name]
        portrait_lens = []
        for t, pan, tilt, angle in lens:
            u = (1 - cos(pi * t / duration)) / 2
            da, db = [a + (b - a) * u for a, b in zip(first, last)]
            portrait_lens.append((t, pan + da, tilt + db, fov * angle / lens[0][3]))
        lens = portrait_lens
        take = (name, duration, body, lens)
    start = sum(r[1] for r in TAKES[:index])
    assert body[-1][0] == lens[-1][0] == duration
    prev = curve(body, 0)
    stride = (0.33 + index * 0.751) % 2
    rows = []
    for frame in range(round(fps * duration)):
        for sample in range(samples):
            # Centre an open shutter on each output frame.
            t = (frame + 0.5 + ((sample + 0.5) / samples - 0.5) * 0.5) / fps
            pos = curve(body, t)
            dist = hypot(pos[0] - prev[0], pos[1] - prev[1])
            prev = pos
            a, b = curve(body, t - 0.1), curve(body, t + 0.1)
            pace = hypot(b[0] - a[0], b[1] - a[1]) / 0.2
            last = stride
            stride += dist / ((0.235 + 0.379 * pace) * (1 + 0.074 * noise(t * 1.4, index + 96)))
            if contacts is not None and int(last) != int(stride):
                contacts.append((start + t, int(stride) % 2, pace))
            rows.append(pose(take, index, start, t, stride))
    return rows


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("--takes", nargs="+", choices=[r[0] for r in TAKES])
    parser.add_argument("--vertical", action="store_true")
    parser.add_argument("--preview", action="store_true")
    parser.add_argument("--plan-only", action="store_true")
    args = parser.parse_args()
    out = args.directory.resolve()
    out.mkdir(exist_ok=True, parents=True)
    assert sum(r[1] for r in TAKES) == 45
    fps, samples = (2, 1) if args.preview else (60, 2)
    shots = []
    for i, (name, *_) in enumerate(TAKES):
        if args.takes and name not in args.takes:
            continue
        rows = sequence(i, fps, samples, vertical=args.vertical)
        path = out / f"{i + 1:02}_{name}.mp4"
        shots.append({"path": str(path), "frames": rows})
    width, height = (9, 16) if args.vertical else (16, 9)
    capture = 60 if args.preview else 180
    output = 60 if args.preview else 120
    plan = {
        "fps": fps,
        "samples": samples,
        "width": width * capture,
        "height": height * capture,
        "outWidth": width * output,
        "outHeight": height * output,
        "mirror": width * 56,
        "crf": 14,
        "msaa": True,
        "warm": 3,
        "shots": shots,
    }
    plan_file = out / "film.json"
    plan_file.write_text(json.dumps(plan))
    if args.plan_only:
        return
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        parser.error("ffmpeg is required for capture")
    env = dict(os.environ, FILM_PLAN=str(plan_file), FFMPEG=ffmpeg)
    subprocess.run([APP], env=env, cwd=ROOT, check=True)
    files = out / "takes.txt"
    files.write_text("".join(f"""file '{Path(s["path"]).name}'\n""" for s in shots))
    subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-y",
            "-f",
            "concat",
            "-i",
            files,
            "-c",
            "copy",
            "-movflags",
            "+faststart",
            out / "LanternTown.mp4",
        ],
        check=True,
    )


if __name__ == "__main__":
    main()
