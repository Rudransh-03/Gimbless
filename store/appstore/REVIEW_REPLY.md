# App Review reply: Guideline 2.1 Information Needed (1.0, build 202612051630)

1. Record the screen on the iPhone (latest iOS). Start on the Home Screen, launch Gimbless, and
   accept the Camera and Microphone prompts. Record a Follow take (3-2-1, move around, stop),
   which saves to Photos and shows the Photos prompt on the first save. Do a quick Bounce take,
   pick a song in Beat Sync, show Push-In, open Settings, then show the clip in Photos.
2. In App Store Connect, open the app, then App Review. Paste the text between the markers below
   as the reply and attach the recording.
3. `python3 scripts/appstore-metadata.py review-notes` puts the same text (with point 1 changed to
   "attached to our reply") into App Review Information > Notes. It does not resubmit. Resubmit
   in the web UI.

<!-- reply -->
Hello App Review team,

Thank you for reviewing Gimbless. Here is the information you asked for.

1. Screen recording
A screen recording made on a physical iPhone running the latest iOS is attached. It starts at launch and shows the typical flow: permission prompts, recording in each mode, saving to Photos, and Settings. Gimbless has no accounts, no user-generated content sharing, and no paid content, so there are no login, deletion, reporting, or purchase flows to show.

2. Purpose and audience
Gimbless is for solo creators who film themselves with the front camera while the phone sits on a tripod: dancers, lip-sync and talking-head creators, fitness instructors. Normally the shot is static, or they need someone to hold a gimbal. Gimbless records the full camera frame and moves a virtual 9:16 crop window that follows the person's face and upper body like a gimbal operator. In Bounce mode it adds quick zoom "punch-ins" when the person moves energetically. The finished 1080x1920 video is saved to the Photos library, ready to post.

3. How to use the main features
No login, account, or sample files are needed.
- Launch Gimbless and allow Camera and Microphone. Microphone is optional; it records the room audio track.
- Place the phone so the front camera sees you (a tripod or propped against something).
- Choose a mode at the top: Follow (smooth gimbal-style tracking), Bounce (tracking plus zoom punches and sway driven by movement), Beat Sync (punches on the beats of a song), or Push-In (a slow cinematic zoom).
- Beat Sync: tap "Pick song" and choose any audio file from the Files app (an MP3 or M4A you own or recorded). The app finds the beats on the device and plays the song in sync with the take.
- Tap the red record button. After a 3-2-1 countdown, move around, then tap stop. The video is saved to Photos. iOS asks for add-only Photos access on the first save.
- The sliders icon (top left) opens Settings: follow smoothness, crop size, framing height, bounce strength, 60 fps, HDR, and more.

4. External services, tools, or platforms
None. Everything runs on the device with Apple frameworks only: AVFoundation (camera, audio, video encoding), Vision (face and body tracking), Core Image and Metal (cropping and rendering), Accelerate (beat detection), and Photos (saving the video). The app makes no network requests and contains no third-party SDKs, analytics, advertising, AI services, or servers.

5. Regional differences
None. The app works the same in every region. China mainland is excluded from distribution as a business choice only. No feature changes by region.

6. Regulated industry or protected third-party material
Not applicable. Gimbless is not in a regulated industry and ships no third-party content. Users record themselves and pick their own audio files from Files. The app includes no music or other licensed material.

7. In-App Purchase
None. The app is free, with no In-App Purchases, subscriptions, ads, or accounts.

We have added this information to the Notes field in App Review Information for future submissions.

Thank you,
Rudransh Tyagi
<!-- /reply -->
