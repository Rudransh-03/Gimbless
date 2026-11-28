# Google Play Console: copy-paste listing

**App name** (30 max): Gimbless: Auto-Follow Cam
**Short description** (80 max): Phone on a tripod, camera operator in your pocket. Auto-follow selfie reels.
**Category**: Video Players & Editors · **Free** · **Contains ads**: No · **In-app purchases**: No

**Full description**: reuse the Description from `APPSTORE.md`, with one change in PRO QUALITY:
- iPhone: "4K sensor, 10-bit HDR video like the Camera app".
- Android: replace it with "Highest-resolution front camera stream, HEVC video, 30 or 60 fps".

**App icon**: 512×512 PNG. Use `FollowCam/Assets.xcassets/AppIcon.appiconset/icon-1024.png` resized:
`sips -Z 512 FollowCam/Assets.xcassets/AppIcon.appiconset/icon-1024.png --out play-icon-512.png`

**Feature graphic**: 1024×500 PNG. The icon centred on a dark purple background works.

**Screenshots**: phone, at least 2 (1080×1920 or similar). Take them on an Android phone, or use
iPhone screenshots of the same screens.

**Privacy policy URL**: the same public `PRIVACY.md` page as the App Store.

**Data safety** form:
- Does your app collect or share any of the required user data types? **No.**
  - Camera, microphone and tracking are processed on the device and never leave it.
  - The app has no INTERNET permission at all; it's removed in the manifest.
- Is all data encrypted in transit? Not applicable (no data transmitted).
- Data deletion request: not applicable.

**Content rating** (IARC questionnaire): Utility/Productivity → answer "No" to everything → Everyone.
**Target audience**: 13+ (camera apps aimed at teens and adults; avoids the Families policy).
**Ads declaration**: No ads.

**Permissions** (Play may ask why):
- CAMERA: records the user with the front camera (core feature).
- RECORD_AUDIO: optional mic track as a sync reference; the user can turn it off in Settings.
