# To do

- [ ] Crop photos on the New post screen before sharing. No crop after posting. Spec: `docs/design/2026-12-16-upload-crop.md`.
- [ ] Block screenshots and screen recording on iOS and on every Android activity. Spec: `docs/design/2026-12-16-screenshot-block.md`.
- [x] Crop and screenshot block: tested on a real iPhone on 2026-12-16. Not committed yet.
- [ ] Video posts (max 20 s). Needs its own spec. Decisions (2026-12-16):
  - One video per post, no photos in the same post.
  - Feed: cover image with a play icon. Tap to play.
  - Over 20 s: trim screen in the app. No spatial crop; the feed shows the full video with bars.
  - Codec: H.265 (HEVC), 1080p, 30 fps maximum, about 4 Mbit/s (about 10 MB for 20 s). MP4 with the `hvc1` tag.
  - Server rejects uploads over 15 MB.
  - Replay plays from the existing disk cache (`flutter_cache_manager`).
  - Save width and height after the video rotation flag.
  - Must play on current Samsung Galaxy phones and on iPhones. Test both upload directions.
  - First spec task: find a package that makes H.265 with bitrate and frame-rate control on iOS and Android, and that can trim.
