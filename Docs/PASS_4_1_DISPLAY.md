# Pass 4.1 · 3DS presentation checks

## Reading the overlay

The counters cover the last second and refresh twice per second. Allow a full second after a reset.

* **Game** counts top-screen game swaps at Cytrus EndGameFrame, before frame limiting or display filtering.
* **Disp** counts real and generated effects drawables with a positive Metal presentation timestamp. On the direct MoltenVK path it counts accepted top swapchain presents because Vulkan owns those drawables. The two paths are never added together.
* **Gen** counts only presented interpolator outputs. An encoded reset, a dropped drawable, the bottom screen and the hidden Vulkan surface contribute zero. A positive count verifies presentation. It cannot establish the visual quality of synthesized motion.

A frame pair is available only when N arrives. The worker shows N−½ first and reserves N for the next half-interval, rounded to display ticks. After warm-up this adds about 16.7 ms of video latency at 30 FPS or 8.3 ms at 60 FPS. Emulation and audio do not wait for the midpoint. Pauses, speed changes, route changes, thermal suspension and missed source frames invalidate history. Actual refresh remains subject to the display and OS.

## Pass order

| Viewport relative to source | Real-image processing | Final output |
| --- | --- | --- |
| Larger in both axes | Optional FXAA at source size, then optional flow and interpolation | Spatial if requested and available, otherwise linear enlargement |
| Equal or smaller | Fuse optional FXAA and resampling into the smaller working grid before any flow search | No Spatial. FXAA alone writes the drawable directly. Spatial alone stays on Vulkan. |
| All effects off | No snapshot | Vulkan |

At 4× portrait, a 1600×960 source on a 1179×707 viewport uses 1179×707 color history, motion, depth and generated output. The two real textures alternate. Reset passes seed history and discard output. Motion is estimated from the composite frame in current-to-previous pixels. Depth is a neutral plane, so disocclusions, thin text and fast camera moves can still show artifacts.

## Hardware checks still required

Run the existing Scripts/test-3ds-display.sh on an Apple host for Swift settings and HUD tests, iOS syntax and shader compilation, and Metal readback on a compatible GPU. On a supported iOS 26 device, use Metal API Validation and repeat the following with the FPS HUD visible.

1. At normal speed, walk and pan in a 30 FPS game. With generation on, look for Game 30, Disp 60, Gen +30 on a 60 or 120 Hz screen. At 60 FPS on 120 Hz look for 60, 120, +60. A 60 Hz screen with 60 FPS input should report +0 and a refresh-rate fallback. Check movement and audio against generation off.
2. Pause, resume, background, restore and toggle 2× then 1×. Check for fresh history and no generated frames during fast-forward. Enter a battle or fade to black and check for clean recovery.
3. Repeat 1× through 4× with all eight FXAA, Spatial and generation combinations in portrait, landscape and on an external screen. Expect MetalFX only with a larger viewport in both axes. At native or smaller size expect MetalFX (native). Check bottom-screen touch, route changes, and 4× frame-time variance in Instruments.
4. Verify any labeled failure against the GPU log. A device without support should use the ordinary renderer and show the unsupported state for a saved preference.

## Windows host run

The display tests passed for the 30/60, 30/120, 60/120 and 60/60 game/display clock combinations, a jittered input sequence, rolling counters, cut and fade decisions, and the size and options matrix. The host checks also passed for the threaded ARM11 differential, fast-forward limiter, Vulkan presentation cache, thermal policy, restore, mobile profiles, archive metadata, project and skin assets. The CPU reference calculation of the shifted tile yielded (−8, −8). This run did not execute Metal.

The distribution configuration test expects Unix mode 0600 and observed 0666 on Windows. The full performance test needs symlink privileges. The remaining performance sections passed in a temporary build that omitted symlink cases. Retro failure and presentation, ROM archive, save-path and legacy resampling suites require unavailable POSIX APIs or host dependencies including zlib, Boost serialization and iostreams, compiled fmt, and SoundTouch. The real retro core integration harness requires built host cores. No test assertions in those suites were changed.
