# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [1.0.0] - 2026-12-21

First release, for Godot 4.8.

### Added

- `TidewaterOcean`: four-cascade FFT ocean with a two-system JONSWAP/TMA spectrum, whitecaps,
  CDLOD surface, water shading with reflections, refraction, absorption and scattering, debug
  views, and CPU wave queries.
- `TidewaterWaveSpectrum`, `TidewaterWaveSystem`, `TidewaterWaterAppearance`, `TidewaterSeabed`
  resources, with sea state and water presets.
- `TidewaterSky`: Hillaire 2020 atmosphere, sun, moon and stars, day/night cycle, volumetric
  clouds with cirrus and cloud shadows, automatic light and environment setup, night exposure
  boost.
- `TidewaterUnderwaterEffect`: underwater fog and waterline meniscus as a `CompositorEffect`;
  refraction caustics in world space.
- `TidewaterBuoyancy`: probe-based buoyancy for `RigidBody3D`.
- `TidewaterWake`: foam trails with `Trail3D` and bow spray.
- Shader includes for custom materials (`tidewater_common`, `tidewater_lighting`,
  `tidewater_sky`).
- Editor plugin: global shader uniforms, Tidewater dock, buoyancy probe gizmo, node icons.
- Examples: the island (terrain, boat, crates, settings panel) and a minimal scene.
- Documentation in `docs/`.
