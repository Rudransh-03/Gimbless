# Screenshot footage sources

The App Store screenshots show real stock footage running through the app (DEBUG demo mode,
`-FCDemoVideo`). Tracking was recorded with Apple Vision on the Mac
(`shared/tools/screenshots/track.swift`), because Vision returns nothing in the iOS Simulator.

All clips are from Pexels under the [Pexels License](https://www.pexels.com/license/): free for
commercial use, no attribution required, modifications allowed. The license doesn't allow
depicting people in a bad light or implying endorsement; these screenshots only show the
performers using a camera app. The clips themselves are not committed.

| Screenshot | Pexels video |
|---|---|
| 01 auto-follow, 05 settings | https://www.pexels.com/video/man-wearing-camouflage-singing-in-a-studio-with-a-condenser-mic-8118116/ |
| 02 punch-ins (tracking overlay) | https://www.pexels.com/video/man-dancing-with-hands-6322571/ |
| 03 beat sync | https://www.pexels.com/video/a-woman-singing-a-song-8042854/ |
| 04 4K HDR (recording) | https://www.pexels.com/video/man-rapping-and-looking-at-the-camera-8688926/ |

## Google Play screenshots (store/play/screenshots)

Same footage, played through the Android app on the emulator (debug `demoVideo` extra, real ML Kit tracking), framed by
`shared/tools/screenshots/compose_android.swift`.

| Screenshot | Pexels video |
|---|---|
| 01 auto-follow, 05 settings | https://www.pexels.com/video/man-wearing-camouflage-singing-in-a-studio-with-a-condenser-mic-8118116/ |
| 02 punch-ins (tracking overlay) | https://www.pexels.com/video/man-dancing-with-hands-6322571/ |
| 03 beat sync | https://www.pexels.com/video/a-woman-singing-a-song-8042854/ |
| 04 4K HDR (recording) | https://www.pexels.com/video/7297390/ (cropped to portrait) |
