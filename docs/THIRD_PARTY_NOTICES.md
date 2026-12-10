# Third-party notices (graphics)

Techniques and constants used by the renderer that come from outside this project. No third-party source file is
included verbatim; where published constants or a published fit are used, the source is credited here.

## AgX display transform (`Shaders/Post.metal`: `agxEncode`, `agxContrast`)

- AgX by Troy Sobotka (https://github.com/sobotka/AgX): the idea (log-encoded "inset" of the primaries, a sigmoid in
  the log domain, "outset" back) and the inset matrix / log range (−12.47393 … +4.026069 EV) as published for its
  default configuration.
- The 6th-order polynomial fit of AgX's default contrast curve and the inset / outset matrices in this form follow
  Benjamin Wrensch's "Minimal AgX implementation" (iolite engine blog,
  https://iolite-engine.com/blog_posts/minimal_agx_implementation), also used by Godot 4.x and three.js.
- The "punchy" look (ASC CDL in the AgX log domain: saturation 1.4, power) follows the same post; the power is 1.5 here
  (1.35 there) to keep the contrast of this game's previous ACES composite.
- The EDR highlight extension (`edrGain`) is this project's own.

## Cascaded shadow maps (`Renderer/Renderer+Shadows.swift`, `Shaders/ShaderCommon.h` `cascadedShadow`)

- Practical split scheme (log / uniform blend): Zhang et al., "Parallel-Split Shadow Maps" (2006).
- Bounding-sphere cascades with texel-snapped centres for shimmer-free shadows: Valient, "Stable Rendering of Cascaded
  Shadow Maps" (ShaderX6, 2008); the same approach is used by Godot 4.x (`RendererSceneRenderRD`, MIT) — technique
  reference only, no code taken.

## Temporal upscaling (`Renderer/Renderer+Upscale.swift`)

- Apple MetalFX (`MTLFXTemporalScaler` / `MTLFXSpatialScaler`), system framework.
- Halton (2, 3) sub-pixel jitter sequence (standard TAA practice).

## Godot Engine (technique reference)

Godot 4.x is used as a technique reference only (no code ported). Its licence, for completeness:

```
Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md).
Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```
