# Cursor shader profiling

## GPU time saved per effect

Measured on an Apple M5 Max with an offscreen Metal workload at 2560 × 1600.
Each percentage compares the original implementation with the optimized one
in the same workload. The figures include drawing a synthetic background.
Actual terminal cost also depends on glyphs, images, window size, GPU clocks
and how much of each swap-chain surface needs repainting.

| Effect | Terminal, single pass | Terminal, texture fallback | Gallery | Pane transition |
| --- | ---: | ---: | ---: | ---: |
| Warp | 72% | 47% | 45% | 69% |
| Sweep | 73% | 38% | 47% | 71% |
| Tail | 74% | 41% | 47% | 72% |
| Blaze | 64% | 45% | 39% | 66% |
| Blaze Tapered | 53% | 4% | 44% | 70% |
| Blaze No Trail | 55% | 3% | 28% | 54% |
| Frozen | 53% | 5% | 25% | 52% |
| Gradient | 53% | 5% | 45% | 71% |
| Rainbow | 55% | 5% | 45% | 71% |
| Tesla Coil | 87% | 75% | 77% | 87% |
| Neon | 77% | 51% | 55% | 76% |
| Aurora | 83% | 64% | 67% | 83% |
| Silk | 53% | 2% | 28% | 55% |

The one-off comparison used Ghostty's GLSL prefix, glslang and SPIRV-Cross
to run the terminal shaders on Metal. The single-pass test used framebuffer
fetch and the effect's scissor rectangle. Both terminal tests repainted the
whole background, so the numbers exclude the additional savings from dirty
rows and skipped animation wakes. Gallery and pane timings used the Metal
functions in fragment wrappers, excluding SwiftUI layout and compositing.

Each batch contained eight moves (short, long, horizontal, vertical, diagonal
and stationary) at 5%, 28% and 55% of the animation. The test rotated the order
of the pipelines, discarded three warm-up batches and took the median of
13 command-buffer GPU times per pipeline. The table reports the median
percentage reduction across three runs. Small differences in the fallback
column are sensitive to clock changes.

At 640 × 400 the original and optimized images differed by at most one
8-bit channel level across 15,288 frame pairs. The comparison covered
integer and fractional origins, shape changes, rounded corners, translucent
pixels and seven ages including expiry. It included a separate sRGB run
for the terminal path.

## Run the terminal benchmark

Use a local GhosttyKit build with the matching changes in
`src/renderer/cursor_local.zig`. From the rootshell checkout, run

```sh
scripts/render-bench/run.sh --build-kit --catalyst --label tesla \
    -- --cursor-effect tesla_coil --scenarios cursor-moves,typing --seconds 12
scripts/render-bench/run.sh --catalyst --label tesla-verify \
    -- --cursor-effect tesla_coil --scenarios cursor-moves,cursor-hidden,torture-rows --flags 16
```

Choose the filename between `cursor_` and `.glsl`, or use `aurora` for the
template with a fixed palette. The movement loop takes 2.4 seconds. Compare
`gpu ms/s` at similar frame rates and check `partial/s` and `Mpx/s` to see how
much work the renderer skipped.

The JSON records the requested `cursor_effect` and the counts of committed
cursor draws during the measured window. The table shows `cursor_fetch_passes`
as `fetch` and `cursor_texture_passes` as `texture`. Neither includes reference
draws. With `--cursor-effect`, `cursor-moves` fails if both are zero.
`cursor-hidden` starts with a visible cursor, then switches to the alternate
screen and hides the terminal cursor as Helix does. It fails if either
counter advances while the editor draws its own cursor. This catches a
stale tint even when the full redraw would reproduce it.

Run verification separately because it also draws a full reference frame
with the same cursor uniforms. With `--cursor-effect --flags 16`, at least
one scenario must have both framebuffer-fetch draws and verified frames.
Check for zero mismatches.

The simulator uses the texture fallback. A chain containing other custom
shaders also keeps the texture path. The first two lines of each bundled
shader opt into finite scheduling and declare its bounds. Keep the bounds
in Ghostty and the early test in `CursorTrails.metal` conservative when
changing trail length, glow width or arc displacement.
