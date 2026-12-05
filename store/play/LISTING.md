# Google Play: release kit and listing

This is the single source of truth for the Play Store release (it replaces the old `PLAYSTORE.md`).

## Files in this folder

| File | What | Where it goes in Play Console |
|---|---|---|
| `app-release.aab` | Signed release bundle. versionName **1.0**, versionCode **261205214**. Not in git; rebuild with `./scripts/android-release.sh`. | Release → Testing → Closed testing → Create release |
| `mapping.txt` | R8 deobfuscation map for this exact bundle. Not in git. | App bundle explorer → the release → Downloads → "Upload ReTrace mapping file" (or the release page's deobfuscation prompt) |
| `play-icon-512.png` | App icon, 512×512 | Store listing → App icon |
| `feature-graphic-1024x500.png` | Feature graphic | Store listing → Feature graphic |
| `screenshots/01…05.png` | Phone screenshots, 1080×1920 | Store listing → Phone screenshots (in order) |

- **Rebuilding:** `./scripts/android-release.sh` regenerates the bundle with a new clock-based versionCode. Copy the new `app-release.aab` and `mapping.txt` here.
- **Upload key:** `android/gimbless-upload.jks` + `android/keystore.properties` sign the bundle. They are not in git; keep a backup. Google holds the app-signing key (Play App Signing).
- **Screenshot footage:** the screenshots show real Pexels stock footage (license: free commercial use) running through the actual Android app on the emulator, via the debug-only `demoVideo` launch extra (not present in release builds). Sources per shot are in `store/appstore/SOURCES.md`. Composed with `shared/tools/screenshots/compose_android.swift`.

## Store listing copy

**App name** (30 max, 25 used): `Gimbless: Auto-Follow Cam`

**Short description** (80 max, 76 used):
`Phone on a tripod, camera operator in your pocket. Auto-follow selfie reels.`

**Full description** (4000 max):

```
Gimbless turns a phone on a tripod into a camera operator for rap, lip-sync and talking reels.

Record yourself with the front camera. A smooth, gimbal-style frame follows your face and shoulders, so the shot feels handheld and alive without anyone holding the phone.

MODES
• Follow: floaty, cinematic follow that keeps your face perfectly framed
• Bounce: sudden hand and arm moves trigger quick zoom punches, tilt and sway
• Beat Sync: pick your song; the camera punches on every beat, and video 0:00 = song 0:00
• Push-In: a slow dramatic zoom toward your face

PRO QUALITY
• Highest-resolution front camera stream, up to 4K
• 10-bit HDR video on phones that support it
• 30 or 60 fps, with automatic low-light frame rate
• Saves vertical 1080×1920 video straight to your gallery, ready for Reels, Shorts and TikTok
• Exposure lock, countdown timer, optional mic audio for easy syncing in your editor

PRIVATE BY DESIGN
All tracking runs on your phone. No accounts, no ads, no tracking, nothing uploaded. The app doesn't even have internet permission.
```

**Category:** Video Players & Editors
**Tags** (choose in Play Console, up to 5): Video editor, Camera, Music, Social video, Video recording
**Contact email:** rudranshtyagi2002@gmail.com
**Website:** https://github.com/Rudransh-03/Gimbless
**Privacy policy:** https://github.com/Rudransh-03/Gimbless/blob/main/PRIVACY.md
**Price:** Free · **Contains ads:** No · **In-app purchases:** No

## App content forms (Policy → App content)

| Form | Answer |
|---|---|
| Privacy policy | https://github.com/Rudransh-03/Gimbless/blob/main/PRIVACY.md |
| Ads | No, the app does not contain ads |
| App access | All functionality is available without special access (no login) |
| Content rating (IARC) | Category "Utility, Productivity, Communication, or Other". Answer **No** to violence, sexuality, language, controlled substances, gambling, user interaction/sharing, location sharing, and digital purchases. Expected: **Everyone / PEGI 3** |
| Target audience | **13+** (13–15, 16–17, 18+). Not designed for children; avoids the Families policy |
| News app | No |
| Data safety | **Does your app collect or share any of the required user data types? No.** Camera, microphone and face/pose tracking are processed on the device only and never leave it. The app has no INTERNET permission (removed in the manifest), so nothing can be sent. "Encrypted in transit" and "deletion request" don't apply |
| Government app | No |
| Financial features | None |
| Health | None |

**Permissions** (Play may ask for a justification):
- `CAMERA`: records the user with the front camera, the core feature.
- `RECORD_AUDIO`: optional mic track as a sync reference. Users can turn it off in Settings.

## Play Console checklist

1. **Create the app:** play.google.com/console → All apps → Create app.
   - Name "Gimbless: Auto-Follow Cam", language English (US), App, Free.
   - Accept the declarations.
2. **Store listing** (Grow → Store presence → Main store listing):
   - Paste the name, short description and full description above.
   - Upload `play-icon-512.png`, `feature-graphic-1024x500.png` and `screenshots/01…05.png` (phone).
   - Set the category, tags, email and website.
3. **App content:** fill every form from the table above.
4. **Closed testing:** Test and release → Testing → Closed testing → Create track.
   - Add **at least 12 testers** (an email list or Google Group).
   - Create a release, upload `app-release.aab`, add release notes ("First release"), then review and roll out.
   - Accept Play App Signing when asked, and upload `mapping.txt`.
5. **Wait 14 days.** New personal accounts must keep 12+ testers opted in for 14 continuous days.
6. **Apply for production:** Dashboard → "Apply for production". Answer the testing questions.
   - After approval: Production → Create release → promote the tested bundle → roll out.
