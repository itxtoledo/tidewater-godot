# Tidewater for Godot (addon)

Physically based FFT ocean, atmosphere, volumetric clouds, underwater rendering with caustics,
buoyancy and boat wakes for **Godot 4.8** (Forward+).

Unofficial port of [Tidewater](https://github.com/dgreenheck/tidewater) by Dan Greenheck
(MIT). See `LICENSE.md`.

1. Keep this folder at `res://addons/tidewater`.
2. Enable **Tidewater** in *Project Settings > Plugins* (it registers the `tw_*` global shader
   uniforms).
3. Add a `TidewaterOcean` and a `TidewaterSky` to a 3D scene, or use the Tidewater dock.

Full documentation and examples: see the project's repository (`README.md` and `docs/`).
Press F1 in the editor and search for `Tidewater` for the class reference.
