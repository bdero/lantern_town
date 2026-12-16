# LanternTown in Flutter Scene

A [Flutter Scene](https://github.com/bdero/flutter_scene) port of [Johnathon Selstad’s LanternTown](https://github.com/zalo/LanternTown).

![Lantern light reflected in the paving around the fountain and clock tower](docs/lantern-town.jpg)

## Explore the town

Use Flutter 3.50 or newer on macOS for [texture array support](https://github.com/bdero/flutter_scene/blob/82933eee2f27e50e481c9908f71e6a5cb3e6739c/packages/scene3d/lib/src/texture/data_texture.dart#L104-L106).

```sh
flutter pub get
flutter run -d macos
```

- Use `flutter run -d chrome` for the web version.
- Drag to look around, walk with WASD or the arrow keys, and hold Shift to run.
- Press V to switch viewpoints, F for lens flare, G for ground shadows, or H for stats.
- The app and tests fetch baked assets from the original project on first use. On macOS, set `--dart-define=LANTERN_TOWN_DATA=/path/to/cache` to choose a cache folder.
- The app pins Flutter Scene to [82933ee](https://github.com/bdero/flutter_scene/commit/82933eee2f27e50e481c9908f71e6a5cb3e6739c) for public meshopt decoding, mipmapped texture arrays and per-draw vertex uniforms. Tested with Flutter 3.51.0-1.0.pre-411.
- Run `flutter test` to check mesh decoding, navigation and visibility.

## Record the walk

Use Python 3 and FFmpeg with libx264 on macOS to render a silent 45-second cut in either orientation.

```sh
flutter build macos --debug --target lib/film.dart
python3 tool/film.py build/film
python3 tool/film.py --vertical build/vertical
```

Each Python command writes `LanternTown.mp4` in its output folder. Add `--preview` for a low-resolution preview.

## Credits

- Johnathon Selstad created [LanternTown](https://github.com/zalo/LanternTown). See the [original license](third_party/lantern_town/LICENSE) and [original project’s third-party notices](third_party/lantern_town/THIRD_PARTY_NOTICES.md).
- The bloom pass follows LanternTown’s adaptation of [Sonic Ether’s Natural Bloom & Dirty Lens](https://github.com/sonicether/SE-Natural-Bloom-Dirty-Lens) ([license](third_party/sonicether/LICENSE)).
- This port is available under the [MIT license](LICENSE).
