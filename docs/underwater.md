# Underwater and caustics

![Underwater view with caustics on the sea floor and a floating crate above](images/underwater.jpg)

Three parts work together when the camera dives:

1. **The water surface seen from below** is drawn by the water shader: Snell's window (the sky
   compressed into a cone straight above), total internal reflection outside it, and the
   refracted light at the surface.
2. **The water volume** is a `CompositorEffect`, `TidewaterUnderwaterEffect`: for every pixel
   whose near-plane point is under the animated surface, the light along the view ray is
   attenuated by the water's absorption and scattering and filled with in-scattered light that
   dims with depth. Where the waterline crosses the lens it draws a thin meniscus.
3. **Caustics** light the sea floor and everything under the water.

## The underwater effect

With `TidewaterOcean.underwater_effect` on (the default), the ocean adds a `Compositor` with a
`TidewaterUnderwaterEffect` to the camera it renders for, unless the camera's compositor already
has one. To control it yourself, turn the property off and add the effect to your camera's
`Compositor` (or your `WorldEnvironment`'s).

| Property | Meaning |
|---|---|
| `fog_scale` | multiplies the distances in the water (higher is murkier) |
| `waterline_thickness` | thickness of the meniscus (m) |
| `debug_mode` | 1: reconstructed world position, 2: raw depth |

The colours come from the ocean's `TidewaterWaterAppearance` (`absorption` and `scattering`), so
the underwater fog always matches the water seen from above. The effect runs at the
`POST_TRANSPARENT` stage and needs the resolved colour and depth buffers.

## Caustics

Caustics are computed in world space by splatting photons: for 512 × 512 points of the surface
the sunlight is refracted through the animated waves (one cascade, the 33 m one by default) and
accumulated where it lands at two depths, a shallow and a deep plane. The result is a tileable
texture (`tw_caustics`) that any material reads with the helpers of
`tidewater_lighting.gdshaderinc`, blending between the two depths and fading with depth.

| `TidewaterOcean` property | Meaning |
|---|---|
| `caustics` | compute the caustics |
| `caustics_strength` | brightness of the caustics on materials |
| `caustics_shallow_depth`, `caustics_deep_depth` | the two depths (m) the photons are splatted at |

The sea floor of the example island uses them through its terrain shader
(`examples/island/terrain.gdshader`); to get them on your own materials see
[Custom shaders](custom-shaders.md).

## Tips

- Floating objects seen from below look right when their materials use the Tidewater lighting
  include: the sunlight they receive under the water is absorbed by the water above them.
- The effect tests each pixel against the wave height under the camera's near plane, so the
  waterline follows the waves when the camera is half submerged.
- If you write your own post effects, run them after `TidewaterUnderwaterEffect` in the
  compositor so they see the fogged image.
