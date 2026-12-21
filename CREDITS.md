# Credits

## Original project

**Tidewater** by Dan Greenheck — <https://github.com/dgreenheck/tidewater>
Copyright (c) 2026 DRG Software Solutions LLC, released under the MIT license.

Tidewater for Godot is an unofficial port of Tidewater's ocean, sky and water rendering to
Godot 4.8. The simulation and shading techniques, their constants and the overall look come from
Tidewater. The port is not affiliated with or endorsed by the original author. Tidewater's game,
user interface and assets are not included.

## Research

The rendering builds on published work:

- Jerry Tessendorf, *Simulating Ocean Water* (2001): FFT ocean synthesis.
- Christopher J. Horvath, *Empirical Directional Wave Spectra for Computer Graphics* (2015):
  JONSWAP and TMA spectra, directional spreading.
- Sébastien Hillaire, *A Scalable and Production Ready Sky and Atmosphere Rendering Technique*
  (2020): transmittance, multiple scattering and sky-view lookup tables.
- Andrew Schneider and Nathan Vos, *The Real-Time Volumetric Cloudscapes of Horizon Zero Dawn*
  (2015) and later Nubis talks: cloud shapes from Perlin-Worley noise and weather maps.
- Filip Strugar, *Continuous Distance-Dependent Level of Detail for Rendering Heightmaps* (2009):
  CDLOD terrain meshes, used for the sea surface.
- Photon mapping (Henrik Wann Jensen, 1996), here as a light-weight splat of refracted sunlight:
  caustics.

## Godot port

Copyright (c) 2026 Tidewater for Godot contributors, MIT license. See [LICENSE](LICENSE).
