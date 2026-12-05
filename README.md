# Gimbless

Gimbless is a front-camera follow-cam for rap, lip-sync and talking reels, for **iPhone and Android**.

The phone stays still on a tripod. A 9:16 window inside the camera's full view follows your face and
shoulders like a gimbal. Your hand and arm energy drives zoom punches and wobble. Each take is saved
as a 1080x1920 video, in Photos on iPhone and the gallery on Android.

| Folder | What |
|---|---|
| `FollowCam/`, `FollowCam.xcodeproj` | iPhone app: Swift/SwiftUI, AVFoundation, Vision, Core Image. Records 10-bit HDR, like the Camera app. |
| `android/` | Android app: Kotlin/Compose, Camera2, ML Kit, OpenGL ES, MediaCodec. Records 10-bit HLG HDR on phones that support it. |
| `shared/` | The cross-platform contract: golden test data plus its generator. |
| `scripts/` | `release.sh` (iOS upload), `android-release.sh` (Play bundle). |
| `store/` | `appstore/` (App Store screenshots, footage sources) and `play/` (Play release kit: listing, icon, feature graphic, screenshots, plus the git-ignored .aab and mapping). |

## What's left for you

1. **Android phone test:**
   - Plug the phone in with USB debugging on, then run `cd android && ./gradlew :app:installDebug`.
   - Record one take and check the picture is upright and the frame follows you.
   - If the HDR video colours look wrong, turn off Settings → "HDR video" and tell me.
2. **App Store**:
   - Done:
     - Listing text, categories, age rating 4+, free price and all territories.
     - Review contact and the 5 screenshots (`store/appstore/`).
     - Build attached, all via `scripts/appstore-metadata.py`.
   - Left: complete the compliance forms App Store Connect shows for new apps (security and
     AI-generated-content declarations). They're web-only.
   - Then submit: click "Add for Review" → Submit, or run
     `python3 scripts/appstore-metadata.py submit` with the `ASC_*` environment variables set.
   - Re-capture screenshots: `./scripts/appstore-screenshots.sh` (simulator, debug-only demo mode,
     no real faces).
3. **Google Play** ($25 once):
   - Create the account.
   - Run `./scripts/android-release.sh`.
   - Upload the .aab to closed testing (12 testers × 14 days).
   - Everything is in `store/play/`: the bundle, the mapping file, the icon, the feature graphic,
     the screenshots, and `LISTING.md` (copy plus the full Play Console checklist).
   - Apply for production.

**Privacy policy URL** (both stores): https://github.com/Rudransh-03/Gimbless/blob/main/PRIVACY.md

**One tracking engine, two platforms.** The follow / bounce / beat / smoothing core is written
once per platform: `FollowCam/Core/*.swift` and `android/app/src/main/java/com/rudransh/gimbless/core/*.kt`.
The two are checked against each other.
- `shared/tools/gen_golden.sh` runs the Swift core through fixed scenarios and writes
  `shared/golden/*.json`.
- The Android unit tests replay those scenarios through the Kotlin core and must match to about 1e-12 px.
- If you change one side, port the change, regenerate the golden data, and run both test suites.

## Run it on your iPhone (free Apple ID, no paid account)

1. Open `FollowCam.xcodeproj` in Xcode.
   If you add or remove source files, run `xcodegen generate` first (`brew install xcodegen`).
2. Add your Apple ID: Xcode → **Settings → Accounts → +** → Apple ID → sign in.
3. Select your Personal Team:
   - Click the **FollowCam** project → target **FollowCam** → **Signing & Capabilities**.
   - Make sure **Automatically manage signing** is checked.
   - Set **Team** to *Your Name (Personal Team)*.
   - If Xcode says the bundle identifier is unavailable, change `com.rudransh.followcam` to something
     unique, e.g. `com.yourname.followcam2`.
4. Plug in your iPhone with a cable, unlock it, and tap **Trust This Computer**.
5. Turn on Developer Mode on the iPhone:
   - **Settings → Privacy & Security → Developer Mode → On**. The phone restarts; confirm when asked.
   - If the option isn't there, do step 6 once and it will appear.
6. In Xcode, pick your iPhone as the run destination at the top, then press **Run** (⌘R).
7. The first launch is blocked until you trust yourself as a developer:
   - On the iPhone go to **Settings → General → VPN & Device Management**.
   - Under Developer App, tap your Apple ID → **Trust**.
   - Then open FollowCam (or press Run again).

**The app expires after 7 days** (free-account rule). When it stops opening, plug the phone in and
press Run again. Settings and Photos are untouched.

**A free account allows at most 3 sideloaded apps** on a device at a time.

The Run scheme builds **Release**, so the app runs at full speed and works without Xcode attached.

## Publish to the App Store

1. **Enroll**: developer.apple.com/programs → enroll ($99/yr) with this Apple ID and wait for approval.
   Then go to Xcode → Settings → Accounts, where the paid team appears. Note its **Team ID**
   (developer.apple.com → Membership).
2. **Create the app**: App Store Connect → Apps → + → New App.
   - Platform iOS, name "Gimbless: Auto-Follow Cam", bundle id `com.rudransh.followcam`.
   - If the bundle id isn't in the list, register it at developer.apple.com → Identifiers first.
   - If the id is refused as "in use", change `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml` (for
     example to `com.rudransh.gimbless`) and use that instead.
3. **Upload**: run `./scripts/release.sh <TEAM_ID>`. It archives, signs and uploads in one go, with
   the build number set from the clock.
4. **Fill the listing**:
   - Paste the text from `APPSTORE.md`.
   - Publish `PRIVACY.md` publicly (GitHub Gist, Notion or Google Sites) and paste the link.
   - App Privacy: "Data Not Collected". Age rating: 4+.
   - Add 3–5 screenshots taken on your iPhone.
5. **Submit**: select the processed build, then Submit for Review. Review usually takes 1–2 days.
   - Updates: bump `MARKETING_VERSION` in `project.yml`, re-run the script, and submit again.
   - Before step 3, set `DEVELOPMENT_TEAM` in `project.yml` to the paid Team ID, so Xcode Run
     also uses it. Store builds don't expire after 7 days.

## Android

### Build and run
- **Requirements**: Android Studio (or the command-line SDK) and JDK 17/21.
- **Android Studio**: open `android/`, pick a phone with USB debugging on, and press Run.
- **Command line**:
  - `cd android && ./gradlew :app:installDebug`
  - Unit tests: `./gradlew :app:testDebugUnitTest`. They include the iOS parity tests.
- **Phone requirements**: Android 10 (API 29) or newer, with a front camera.
- Videos land in **Gallery → Movies/Gimbless**.

### Publish to Google Play
1. **Developer account**: create one at play.google.com/console ($25 one-time, ID verification).
2. **Build**: run `./scripts/android-release.sh`.
   - The first run creates your **upload key**, `android/gimbless-upload.jks` plus
     `android/keystore.properties`. **Back both up.** They are git-ignored.
   - Output: `android/app/build/outputs/bundle/release/app-release.aab`.
3. **Create the app** in Play Console (name "Gimbless: Auto-Follow Cam") and accept Play App Signing.
4. **Closed testing first**: new personal accounts must run a closed test with **12+ testers for
   14 days** before production. Upload the .aab to Testing → Closed testing and invite testers by
   email or Google Group.
5. **Fill the listing** from `store/play/LISTING.md` (Data safety: no data collected), then apply for
   production and roll out.

Updates: re-run the script (the version code comes from the clock), upload the new .aab, roll out.

## Using it

- **Mode picker** (top):
  - **Follow**: smooth gimbal follow.
  - **Bounce**: Follow plus energy zoom, wobble and sway.
  - **Beat Sync**: Follow plus punches on the beats of your song.
  - **Push-In**: a slow zoom toward your face.
- **Record button**: 3-2-1 countdown (toggle in settings), then recording. Tap again to stop.
  The file goes straight to Photos.
- **30/60 button**: frame rate. 60 is used only if the front camera supports it at the chosen format.
- **Ladybug**: debug overlay. Shows a full-frame thumbnail with:
  - the crop (yellow), face (green), body (cyan) and hand (pink) points;
  - an energy bar, Vision Hz, render fps, zoom vs cap, the energy source, and Beat Sync error.
- **Sliders icon**: settings, with reset to defaults.
- **Film icon**: Replay. Pick a full-frame video from Photos and it runs through the tracker in real
  time, so you can tune the sliders without performing live. This works in the simulator too.

### Beat Sync

1. Pick **Beat Sync** and tap **Pick song**. It accepts any audio file in the Files app (mp3, m4a, wav…).
2. Wait for `beats found: N, BPM: X`. **Tick** plays 4 s of the song with a click on each detected beat.
3. Record. The song starts through the speaker (or headphones) and video frame 0 = song 0:00.
4. In your editor, drop the song at 0:00 on the clip. The filename (`…_songoffset0ms_…`) and the
   video description metadata both record the 0 offset and the BPM.

## Tuning guide

| Problem | Change |
|---|---|
| Too floaty / lags behind me | Lower **Follow smoothness** (stiffer spring, higher speed cap). |
| Too jittery / swims with every head bob | Raise **Dead zone** first, then raise **Follow smoothness**. |
| Not bouncy enough | Raise **Bounce strength** and **Energy sensitivity**. Raise **Wobble** for more tilt. Make the crop smaller (lower **Crop size**) to give zoom more room. |
| Zoom punches linger | Lower **Zoom ease-out**. |
| Punches on tiny movements | Lower **Energy sensitivity**. (Steady motion never zooms; only sudden hits do.) |
| Beat punches too hard / too soft | **Beat punch**. |
| Face gets too close to the edge | Raise **Crop size**. Smaller zoom leaves more room around you. |

## Tests

```
xcodebuild test -project FollowCam.xcodeproj -scheme FollowCam \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

- **CropSolver**:
  - zoom never exceeds 1.5x or the sharpness cap;
  - the crop never leaves the frame;
  - the face box always stays inside the (rotated) crop;
  - follow speed never exceeds the max;
  - the dead zone ignores small bobs;
  - lost tracking holds, then eases home;
  - beat punch timing and the intro settle.
- **BeatDetector**: 90 and 140 BPM click tracks find every click within ±20 ms (measured ~2 ms).
- **MotionEnergy**: hand → body → decay fallback with no jumps.

## Code layout

```
FollowCam/
  Core/        Pure math, unit-tested: CropSolver, MotionEnergy, BeatDetector, Smoothing
  Camera/      CameraController (AVCaptureSession, format pick, exposure lock, mic)
  Vision/      VisionTracker (face + body + hand pose on a 640 px copy)
  Render/      Renderer (Core Image/Metal crop into a CVPixelBuffer pool), PreviewView (MTKView)
  Recording/   RecordingWriter (AVAssetWriter HEVC/H.264), PhotoSaver
  Audio/       SongPlayer (decode, preview tick, host-time synced playback)
  Pipeline/    FramePipeline (per-frame glue), ReplaySource (debug replay)
  Settings/    SettingsStore (@AppStorage keys and defaults, snapshot for the capture queue)
  App/, Views/ SwiftUI app, record screen, settings, debug overlay, Beat Sync panel
```

See `DECISIONS.md` for every design choice and the numbers behind it.

## Known limitations

**Android** (tested on the emulator with the Mac webcam as the front camera; not yet on a real Android phone):
- HDR (10-bit HLG, HEVC Main10) needs Android 13+, a front camera with HLG10, an encoder with HDR
  editing support, and the right GPU extensions. Other phones record 8-bit HEVC/H.264 automatically.
  The emulator can't do HDR, so the HDR path is untested.
- Hand energy uses ML Kit pose points (wrist, thumb, index, pinky) instead of full hand landmarks.
- No Replay (debug) mode. The debug overlay shows a schematic instead of a camera thumbnail.
- Orientation and face tracking were verified on the emulator (webcam front camera, upright, face
  tracked at 30 Hz).
- ML Kit's fast face detector can miss faces in dim, smoky stage lighting (seen with stock footage).
  The frame then holds and drifts to centre. Good front light avoids it.

**iPhone**:

- **Free signing**: the app expires every 7 days, and there's a limit of 3 sideloaded apps.
- **Upscaling**: with a 1080p-only front camera, the 60–70% crop is upscaled and zoom effects are
  disabled (the cap drops to 1.0x). With 4K front cameras (iPhone 11 and later) the full 1.5x is available.
- **60 fps** only if the front camera offers it for the chosen format. Older phones may fall back to 30.
  4K60 with Vision is heavy, and the phone can get warm in long takes. Vision drops to 15 or 8 Hz first.
- **Vision latency**: Vision results are 1–2 frames old. Very fast head jerks can briefly bring the
  face near the crop edge. The face padding absorbs normal movement.
- **Beat Sync alignment** depends on the output latency iOS reports. Wired headphones and the speaker
  are accurate. Bluetooth latency is reported approximately, so check the "sync err" readout and
  line up by ear if needed. The beat tracker assumes a steady tempo; songs with big tempo changes
  get a best-fit grid.
- **Mic audio is on by default** (asked on first launch). Turn off "Keep mic audio" in settings
  for silent video. In Beat Sync the mic also picks up the song from the speaker; use headphones
  if you want a clean vocal.
- **Replay** is preview-only: no recording, and no audio.
- **The simulator** has no camera. Use Replay there.
- **The debug thumbnail** is not mirrored; the preview is.
