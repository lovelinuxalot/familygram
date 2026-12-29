# To do

- [x] Crop photos on the New post screen before sharing (`d1384a8`). Spec: `docs/design/2026-12-16-upload-crop.md`. Tested on iPhone.
- [x] Block screenshots and screen recording on iOS and on every Android activity (`18d9e42`). Spec: `docs/design/2026-12-16-screenshot-block.md`. Tested on iPhone; Android device test open.
- [x] Video posts (max 30 s since 2026-12-29, see `docs/design/2026-12-29-video-quality.md`): committed `85562dd`, tested on iPhone. Android device test still open. Decisions (2026-12-16):
  - One video per post, no photos in the same post.
  - Feed: cover image with a play icon. Tap to play.
  - Over 30 s: trim screen in the app. No spatial crop; the feed shows the full video with bars.
  - Codec: H.265 (HEVC), 1080p, 30 fps maximum, about 6 Mbit/s, keyframe every 2 s (about 23 MB for 30 s). MP4 with the `hvc1` tag.
  - Server rejects uploads over 32 MB.
  - Replay plays from the existing disk cache (`flutter_cache_manager`).
  - Save width and height after the video rotation flag.
  - Must play on current Samsung Galaxy phones and on iPhones. Test both upload directions.
  - First spec task: find a package that makes H.265 with bitrate and frame-rate control on iOS and Android, and that can trim.
- [x] Delete a family from the admin panel. Spec: `docs/design/2026-12-16-delete-family.md`. Phone test still open.
- [ ] Release 1.7.0 with crop, screenshot block, video and family delete.
