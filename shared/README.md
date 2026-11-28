# shared/

This is the contract that keeps tracking identical on iPhone and Android.

- `tools/golden/main.swift` runs the Swift core (`FollowCam/Core`) through fixed, deterministic
  scenarios:
  - every mode, two parameter sets, 30 and 60 fps;
  - motion energy with dropouts;
  - three click tracks.
- `tools/gen_golden.sh` builds and runs it, writing `golden/*.json`.
- `android/app/src/test/.../GoldenParityTest.kt` replays the same scenarios through the Kotlin core
  and must match.

To change tracking behaviour:
1. Edit the Swift core.
2. Port the same change to the Kotlin core.
3. Run `shared/tools/gen_golden.sh`.
4. Run the iOS tests and `cd android && ./gradlew :app:testDebugUnitTest`.
