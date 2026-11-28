# Decisions

Choices made while building FollowCam, and why.

## Project
- **Location**: `~/FollowCam`, its own folder and git repo. The session started inside an unrelated
  Expo/React Native repo (`wislet-native`); a native Swift app doesn't belong in there.
- **XcodeGen** (`project.yml`) generates `FollowCam.xcodeproj`. Run `xcodegen generate` after
  adding or removing files. The generated project is kept in the folder, so Xcode opens it without XcodeGen.
- **Swift 6.3 compiler, Swift 5 language mode.** Avoids strict-concurrency churn around
  AVFoundation delegates. Builds have zero warnings.
  Classes that are synchronized by their own queues or locks (`CameraController`, `FramePipeline`,
  `RecordingWriter`) are marked `@unchecked Sendable`.
- **iOS 17 minimum, iPhone only, portrait only.** The Run action uses the **Release** configuration,
  so the build on the phone is optimized and keeps working without Xcode attached.
- **Signing**: automatic, `DEVELOPMENT_TEAM` left empty in `project.yml`, so you can pick your Personal
  Team in Xcode. Bundle id `com.rudransh.followcam`. No entitlements or capabilities at all.

## Camera
- Front `builtInWideAngleCamera`. The format picker prefers 3840x2160 at the requested fps.
  Otherwise it takes the largest 8-bit 4:2:0 format, preferring full range (`420f`). 10-bit/HDR
  formats are skipped to keep Core Image and the encoder simple.
- Buffers are rotated to portrait on the connection (`videoRotationAngle = 90`) and **not mirrored**.
  All tracking math runs in upright, unmirrored, top-left-origin source pixels.
- Mirroring happens only at the end:
  - The renderer mirrors the output buffer when "Mirror saved video" is on.
  - The preview flips on screen when it is off, so the preview always looks like a selfie.
  - Preview and file use the same buffer.
- Video stabilization is off. It would crop and add latency on top of our own crop.
- The capture session does not manage the audio session (`automaticallyConfiguresApplicationAudioSession = false`).
  We set `.playAndRecord` + `defaultToSpeaker` + `allowBluetoothA2DP` ourselves.
- Exposure and white balance lock when a take starts (toggle) and return to continuous auto when it stops.

## Tracking
- Vision runs face rectangles, body pose and hand pose (2 hands) in one request handler, on a
  640 px-long-side upright copy rendered by Core Image, on its own queue.
  - Frames are dropped while Vision is busy; nothing queues up.
  - Rate is 30 Hz, 15 Hz when thermal state is `serious`, and 8 Hz when `critical`.
- The **anchor** is the largest face's centre, blended 70/30 in x with the shoulder midpoint.
  The crop centre sits `0.12 x crop height` below the face, so the face lands in the upper third.
  Hands never touch the anchor.
- **Smoothing chain**, in order:
  1. One Euro filter on the raw anchor (removes detector jitter).
  2. Soft, oval dead zone (vertical = 40% of horizontal, so head moves up and down are followed sooner).
     The goal only moves by the error beyond the zone, with a 2.5 s (x) / 1.2 s (y) drift inside it,
     so you don't stay parked off-centre).
  3. Critically damped spring with a hard speed cap.
  - Slider mapping: `smoothness` sets ω from 9 to 1.8 rad/s and the speed cap from 1.4 to 0.45
    frame heights/s.
- **Interpolation**: the solver steps every rendered frame from the latest Vision result. The spring
  is what fills the gaps between 15–30 Hz Vision updates, so the crop moves smoothly at full frame rate.
- **Hard constraints**, applied after the effects, in priority order:
  1. Crop inside the frame.
  2. Padded face inside the crop (+30% above, +18% at the sides, extra below for the chin).
  3. Rotation dropped if needed.
  4. Window widened (zoom out) if the face doesn't fit.
  - Rotated containment uses the largest axis-aligned box inside the rotated window, so it is
    exact and conservative.
  - Corrections feed back into the spring so it never winds up against an edge.
- **Lost tracking**: holds the last window (and keeps the last face box as the constraint) for 1 s,
  then eases to the centre with a 1.5 s time constant.
- **Zoom cap** = `min(1.5, baseCropHeight / (1920 / 1.2))`. Allowing at most 1.2x upscaling keeps
  1080x1920 sharp. With a 4K source and crop size ≥ 0.63 that is the full 1.5x. The default crop is 0.75 (it was 0.65,
  which looked too zoomed in on device). A 1080p source gets
  no extra zoom.

## Camera-app quality (on-device feedback)
- **Front camera formats (iPhone 16 Plus)**: 4K60 exists in 8-bit (no Smart HDR) and 10-bit HLG
  (`x420`, `HLG_BT2020`). The 8-bit one looked flat and noisy next to the Camera app.
- **HDR video (default on)**: pick the 10-bit HLG format, as the Camera app does.
  - Set `activeColorSpace = .HLG_BT2020`, with `automaticallyConfiguresCaptureDeviceForWideColor = false`.
  - Core Image works in half float.
  - Output is 10-bit `x420` tagged BT.2020/HLG, written as HEVC Main10 (+25% bitrate). Photos
    shows it as HDR.
  - The preview `MTKView` is `rgba16Float`, EDR in extended linear Display P3.
  - SDR (8-bit, Smart HDR when the format has it) remains as a toggle.
- **Auto low-light FPS (default on)**: the max frame duration is allowed to stretch (60 → 30,
  30 → 24) like the Camera app's Auto FPS. Timestamps stay exact, so the file is variable frame rate.
- **Sharpness**: Lanczos downscale for the crop, then the small roll at output size.
- **Throughput**:
  - GPU renders are no longer awaited on the camera queue. A serial output queue waits and
    delivers frames to the preview and writer, in order, with at most 3 in flight.
  - Stopping drains that queue before finishing the file.
  - Vision's 640 px downscale also moved to the Vision queue.
  - Result: per-frame camera-queue time went from ~15 ms to ~7.5 ms at 4K60 HLG.
- **Verified on device** with the hidden `-FCAutoTest` launch argument (a hands-off 4 s take, copied
  to Documents) and ffprobe: HEVC Main 10, bt2020, arib-std-b67 (HLG), 1080x1920, no dropped frames.

## App Store
- User-facing name is **Gimbless**. Internal names stay FollowCam, including bundle id
  `com.rudransh.followcam`.
- `PrivacyInfo.xcprivacy`:
  - no tracking, no data collected;
  - required-reason APIs: UserDefaults (CA92.1) and system boot time (35F9.1, used for
    mach_absolute_time / CACurrentMediaTime frame and sync timing).
- **Info.plist**: `front-facing-camera` required capability, Photography category,
  `ITSAppUsesNonExemptEncryption = NO`.
- **Icon**: single 1024 px PNG with no alpha.
- **Upload**: `scripts/release.sh <TEAM_ID>` archives and uploads (`app-store-connect` export,
  automatic signing, clock-based build number).

## Framing height + less conservative soft edges (on-device feedback)
- A "Framing height" slider (0–0.30, default 0.12) sets how far below the face the crop centre sits,
  as a fraction of crop height. Higher = face higher in the shot, more body.
- Soft frame edges only reserve room for the roll the current mode can produce: Bounce = wobble
  setting, Beat Sync = 0.7°, otherwise 0. Previously they always reserved the 3° maximum.
- The knee is now 3.5% of crop height (was 6%). Together these give the crop back about 150–250 px
  of travel toward the frame edges.
- The crop can never leave the camera's full view. If the face sits low in the camera view, the
  shot can't move further down; raise or tilt the phone, or lower Crop size.

## Extra bounce range (on-device feedback)
- The Bounce strength slider goes to 2 (2x sway and punch), and Wobble goes to 3°; the roll clamp is 3°.
- Vertical sway is now as big as horizontal, because "bounce" reads as up and down.
- The total zoom cap is still 1.5x.

## Production smoothing (added after on-device feedback)
- **Face interpolation**: One Euro filter on each Vision result, then a fast spring (ω = 16) that
  interpolates the face every rendered frame. Anchor and soft framing use this smoothed face,
  so nothing moves in 20 Hz steps.
- **Follow speed limit**: a soft knee (tanh above 70% of max speed) instead of a hard cap, so big
  moves ease in and out.
- **Output springs** on every effect channel:
  - zoom ω = 22, roll ω = 12, sway ω = 10;
  - the Beat Sync micro-shake is added after them on purpose, to stay crisp;
  - frame 0 of a take snaps to the intro zoom.
- **Soft edges**: the window eases into the frame edges and the face limits (tanh knee, 6% of
  crop height).
  - Frame edges are computed from the resting zoom and the worst-case 2° tilt, so punches and
    wobble never move them.
  - Hard clamps (`fit`) remain only as a safety net. Corrections from them keep the spring's
    momentum and drop only the velocity component pushing into the wall.
- **Bounce punch shape**: 90 ms ease-out-cubic attack, smoothstep release over "Zoom ease-out".
  Max punch +25%. Wobble/sway fade in over 0.25 s.
- **Preview pacing**: each preview frame is held for exactly one camera frame period
  (`present(afterMinimumDuration:)`), so it shows no 1-or-3-refresh judder.
- **Test guard** (`testNoFrameToFrameJumps`), in Follow, Bounce and Push-In with busy motion:
  per-frame zoom change < 0.06, roll < 0.25°, position acceleration < 4 frame heights/s².
  Measured worst case: about 0.8 frame heights/s².

## Energy
- **Source priority**:
  1. Hands: wrist + 5 fingertips, matched hand-to-hand by nearest wrist.
  2. Body-pose wrists, then elbows (x0.6).
  3. Face centre motion.
- Speeds are normalized by face height, so distance from the camera doesn't matter.
  Full energy is 6 / 5 / 1.6 face heights per second (hands / body / face). (Briefly 3.2 for the face;
  reverted because head-driven sway and tilt felt too weak on device.)
- **Spikes and dropouts**:
  - Detections more than 0.2 s apart are not diffed, and per-joint speed is capped at 25 fh/s,
    so a hand reappearing can't fake a spike.
  - Envelope: 60 ms attack, 350 ms release, rate-limited to 6/s, so a source switch can never jump.
  - With no fresh data, the target decays with a 0.3 s time constant.

## Modes
- **Bounce**:
  - Zoom punches fire only on energy *spikes*: energy minus its 0.7 s running average must exceed 0.22.
    There is a 0.6 s cooldown between punches.
  - Each punch is +22.5% max x strength (raised 1.5x after on-device testing), with a 40 ms attack, then out over
    "Zoom ease-out" (default 0.4 s).
  - Changed after on-device testing: holding zoom for sustained motion kept fast-rap takes stuck zoomed
    in, so steady motion no longer zooms.
  - Sustained energy (80 ms attack, 0.9 s release) still drives a wobble of ±wobble° and a sway of up
    to 5.25% of the crop height.
- **Beat Sync**:
  - Beat punch shape: 12 ms attack, 160 ms decay. It drives zoom (+12% max x punch slider) and a small 7–9 Hz shake,
    both scaled by beat strength x punch slider. Effects sit on top of Follow, after the spring,
    so they land on the beat instead of being smoothed late.
- **Push-In**: smoothstep ramp to 1.35x (or the cap) over "push-in length" seconds, then hold.
  Headroom shrinks as it pushes, so it zooms toward the face.
- **Every mode**: the first 0.3 s of a take opens 6% tight and settles out ("motion from frame 1").

## Beat detection
- Decode to mono 22.05 kHz with `AVAudioConverter`.
- **Onset envelope**:
  - ~46 ms Hann window, ~5.8 ms hop, `vDSP_fft_zrip`.
  - log(1 + 100|X|) spectral flux, detrended with a ±125 ms moving mean, normalized by its std.
- **Tempo**: autocorrelation over 60–200 BPM, with a log-Gaussian prior centred at 120 BPM
  (σ = 0.9 octaves) to avoid half/double tempo. Parabolic refinement.
- **Beats**: dynamic-programming tracker (Ellis 2007, tightness 100), then parabolic sub-frame refinement.
  - Onset timing offset calibrated on synthetic clicks (0.75 x window length).
  - Measured error on 90/140 BPM click tracks: ~2 ms.

## Beat Sync playback / alignment
- `AVAudioEngine` + `AVAudioPlayerNode.play(at: AVAudioTime(hostTime: T0))`, with `T0 = now + 250 ms`.
- **Video timeline zero** = `T0 + AVAudioSession.outputLatency`, converted into the capture session's
  synchronization clock. The writer's session starts exactly there, and frames before it are dropped.
  So video t = 0 is when song sample 0 reaches your ears, and that includes Bluetooth latency as
  far as iOS reports it.
- **Verification**: 0.8 s in, the player's render timestamp is compared with the scheduled host time.
  The difference shows as "sync err" in the debug overlay and is logged to the console.
- **Song offset**:
  - Saved in the filename (`..._songoffset0ms_<bpm>bpm_<song>.mov`).
  - Also in the QuickTime description/comment metadata (`songOffset=0.000s bpm=… song=…`).

## Recording
- **Pipeline**: Core Image on Metal renders crop + rotate + scale (+ mirror) into a pool of
  1080x1920 BGRA IOSurface buffers tagged BT.709. The same buffer goes to the `MTKView` preview and
  to `AVAssetWriter`.
- **Encoding**:
  - HEVC Main at 20 Mbps (30 fps) or 40 Mbps (60 fps), 1 s keyframe interval, no B-frame reordering.
  - Falls back to H.264 High if HEVC can't be applied.
- **Audio**: mic on by default (your request), written as a mono AAC 48 kHz track. "Keep mic audio" off gives silent video.
- **Saving**: `PHPhotoLibrary` with add-only permission, moving the file into Photos and keeping the
  original filename.

## Thermal
- `serious` lowers the Vision rate to 15 Hz.
- `critical` lowers it to 8 Hz, and only then drops 60 fps to 30. Frame rate never changes mid-take.

## Replay
- The film button picks a video from Photos and plays it through the same pipeline in real time
  (looping), with the debug overlay. Recording is disabled while replaying. It also works in the
  simulator, which has no camera.

## Android + shared core
- **Native per platform, shared behaviour.** The iPhone app needed AVFoundation-level control to match
  the Camera app (10-bit HLG, Core Image half-float, EDR preview). A cross-platform UI framework would
  have put a bridge in the per-frame path, so Android is a native Kotlin app instead.
  - The pure core (CropSolver, MotionEnergy, BeatDetector, Smoothing) is a line-for-line Kotlin
    port of the Swift.
  - The contract is `shared/golden`: the Swift core writes deterministic scenario outputs, and the
    Kotlin tests replay them.
  - Measured parity: max position error 9e-13 px, zoom 2e-16, energy within 1e-9, beats within 1 ms.
- **BeatDetector port** reproduces the Accelerate conventions exactly: the vDSP_HANN_NORM window is
  0.8165·(1−cos), and vDSP's real FFT output is 2× the plain DFT. It uses a small radix-2 FFT (no
  dependencies).
- **Camera2**:
  - Largest 16:9 SurfaceTexture stream ≤ 4K whose min frame duration supports the fps (60 if the AE
    ranges allow it).
  - Plus a ~640 px 16:9 YUV stream for ML Kit.
  - AE target range [30,60] / [24,30] when auto low-light is on (the Auto FPS equivalent).
  - Stabilization off. AE/AWB lock while recording.
- **Orientation**: "upright source" = the buffer turned clockwise by SENSOR_ORIENTATION, unmirrored
  (the same space ML Kit reports in when given that rotation). `TextureMap` builds one 3×3 affine:
  output UV → mirror → crop window (centre, size, roll) → normalise → undo rotation → GL convention
  → SurfaceTexture matrix. It is unit-tested.
- **Rendering**: one EGL context with a recordable config; the OES texture is drawn with that affine.
  - Preview is aspect-fit and always selfie-mirrored.
  - The encoder surface gets the same draw (mirrored only if "Mirror saved video" is on), with
    `eglPresentationTimeANDROID` set to the camera timestamp.
- **Tracking**: ML Kit face detection (fast) and pose detection (stream, bundled model), on-device.
  - Pose wrist/thumb/index/pinky fill the same fixed hand-landmark slots the iOS energy model uses.
  - Frames are dropped while busy. Rate is 30 Hz, 15 Hz at SEVERE thermal, 8 Hz at CRITICAL.
- **Recording**:
  - MediaCodec HEVC (H.264 fallback) 1080×1920 from the input surface, 20/40 Mbps, 1 s GOP.
  - Mic is AAC 48 kHz, stamped from `AudioRecord.getTimestamp` on the camera's clock
    (BOOTTIME vs MONOTONIC from SENSOR_INFO_TIMESTAMP_SOURCE).
  - MediaMuxer MP4 rebased to the take start, then copied to MediaStore Movies/Gimbless (no storage
    permission on API 29+).
- **Beat Sync on Android**:
  - AudioTrack plays 300 ms of silence and then the song.
  - `AudioTrack.getTimestamp` maps song frame 0 to the clock, and that instant becomes video frame 0
    (same idea as iOS host-time scheduling).
  - Songs are decoded with MediaExtractor/MediaCodec and resampled to 22.05 kHz mono for analysis.
- **No network**: ML Kit merges INTERNET / ACCESS_NETWORK_STATE in for optional usage stats; both are
  removed in the manifest (`tools:node="remove"`). That keeps "no data collected" true for the Play
  Data safety form.
- **Store builds**:
  - Package `com.rudransh.gimbless`, minSdk 29, target/compile 36, R8 minify + resource shrink.
  - The upload key is generated by `scripts/android-release.sh` and git-ignored. Play App Signing
    holds the app key.
  - The version code comes from the clock.
- **Verified on the emulator** (host GPU, emulated front camera):
  - preview pipeline 29.5 fps at 2.5–5 ms/frame, tracker 16–32 Hz;
  - record → MP4 → gallery works in debug and in minified release.
  - The emulator's software H.264 encoder drops frames when writing (~10 fps in the file); real
    phones use hardware encoders.

## Android HDR, tracking input and orientation (second pass)
- **10-bit HLG HDR**, built the way CameraX / Media3 handle HDR. It is used only when every link is
  available, otherwise the app falls back to 8-bit:
  - camera `DYNAMIC_RANGE_TEN_BIT` + `HLG10` (Android 13+), via `OutputConfiguration.dynamicRangeProfile`;
  - an HEVC encoder with `FEATURE_HdrEditing` and Main10;
  - EGL `EGL_EXT_gl_colorspace_bt2020_hlg` plus GL `GL_EXT_YUV_target`.
- **HDR rendering**:
  - The shader samples raw 10-bit YUV (`__samplerExternal2DY2YEXT`) and converts it with the
    BT.2020 limited-range matrix, leaving HLG-encoded values HLG-encoded.
  - It renders into an RGBA1010102 EGL surface tagged BT.2020 HLG, for both preview and encoder.
  - The encoder writes HEVC Main10 (BT.2020/HLG, +25% bitrate).
  - The setting "HDR video" defaults on.
- **Sharper scaling**: four sub-pixel taps per output pixel (a box filter) instead of one bilinear
  sample, in both SDR and HDR.
- **Tracking input**: there is no second camera stream any more. Every tracker frame, the GL thread
  renders a 360×640 upright, unmirrored copy into an 8-bit FBO, reads it back, and passes it to
  ML Kit as a bitmap (two alternating bitmaps, one in flight).
  - One stream works on more devices and avoids HDR/YUV stream-combination limits.
  - Tracker images are always the same upright frame the solver works in.
- **Orientation**:
  - For SurfaceTexture outputs, Android's camera framework already rotates the buffer by
    SENSOR_ORIENTATION and mirrors the front camera, through the texture transform matrix.
  - Applying the rotation again turned the picture 90°. This was caught on the emulator's back
    camera, where the stock Camera app showed it upright and ours didn't.
  - `TextureMap` now reads the matrix: rotation present means use it and only undo the mirror
    (det > 0 means mirrored, since the matrix carries a V flip). No rotation means rotate manually.
  - Unit-tested for framework-rotated, framework-rotated+mirrored and raw buffers.
  - Verified on the emulator: back camera upright, front webcam upright with the face tracked at 30 Hz.
- **Debug launch extras** (not reachable from the UI):
  - `--ez dumpAnalysis true` saves one tracker frame to `files/analysis.png`;
  - `--ez backCamera true` uses the back camera.
