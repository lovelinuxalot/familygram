# Video quality and 30 s videos

Status: implemented, 2026-12-29. Spec review: 2 rounds. Implementation review: 1 round, ready. Device tests open.

## Goal

Posted videos look soft. Make them sharper, and let a video be up to 30 s long (today 20 s).

## Measurements (2026-12-29)

Posted iOS videos, checked with `ffprobe`: H.265 Main, 1080 px short edge, 30 fps, BT.709, and 4.0 to 4.1 Mbit/s for the video stream. A 20 s clip is about 10.4 MB.

The encoder gives the target bitrate. Causes of the soft look:

1. A second encode at 4 Mbit/s. The iPhone records 1080p at about 8 Mbit/s and 4K at about 20 Mbit/s.
2. A keyframe every 28 frames (about 1 s). Keyframes use about 22% of the file (22 frames of about 105 KB in a 10.4 MB file). The other frames average about 32 KB (P-frames, 130 of them) and 7 KB (B-frames, 449 of them). The B-frames are visibly softer than the keyframes. A 2 s interval frees about 11 keyframes for each 20 s, which gives the other frames about 14% more data. The bitrate change gives 50% more.
3. Low-light sources. Noise uses much of the data.

## Decisions (owner, 2026-12-29)

| Topic | Decision |
|---|---|
| Maximum length | 30 s. |
| Order | After the admin debug info (`2026-12-29-admin-debug-info.md`), which shows the source and output bitrate for the check. |
| Video bitrate | 6 Mbit/s (proposed by Claude, accepted by the owner). |
| Keyframe interval | 2 s (proposed by Claude, accepted by the owner). |
| Size limit | 32 MiB, on the server and on the phone. The owner accepted 25 MB. Spec review raised it, because the Android encoder uses VBR and its overshoot is not measured. The limit does not change the stored size. |
| HDR | No change. The app still converts HDR to SDR (BT.709), so every phone plays the same file. |

## Size and cost

- A 30 s video at 6 Mbit/s video plus 128 kbit/s audio is about 23 MB (22 MiB). The limit is 32 MiB (33.6 MB), so there is about 46% margin for encoder overshoot. This is the same margin as today (10.4 MB against 15 MiB). The measured iOS overshoot at 4 Mbit/s is 1% to 3%. The Android overshoot is not measured.
- At 12 videos per month, storage grows about 280 MB per month. The 10 GB free tier lasts about 3 years (today about 7 years).
- R2 and Workers do not charge for data out. Each play of a 30 s video is about 23 MB of mobile data for the viewer.
- The viewer downloads the full file before it plays (`util/video_cache.dart`). On a 10 Mbit/s mobile link, the wait before the first frame is about 18 s for a 30 s video (today about 8 s for 20 s). A replay from the cache has no wait. Playback during the download is a separate change.
- The on-device video cache keeps 20 videos (`maxNrOfCacheObjects`). At 23 MB each, the worst case grows from about 200 MB to about 460 MB. This change keeps 20 and corrects the comment. A lower count is an owner decision.
- The upload has a 10-minute send timeout (`api_client.dart`). A 23 MB file needs an uplink of at least 0.31 Mbit/s (today 0.21 Mbit/s). This limit is accepted.

## Scope

In scope: the encoder settings on iOS and Android, the length and size limits on the server and on the phone, the user-facing text, and the docs.

Out of scope: HDR output, a different resolution, multi-pass encoding, playback during the download, and the photo pipeline.

Known limits:

- The target is always 6 Mbit/s. A small or low-bitrate source (for example a 480p messenger clip) grows to about 6 Mbit/s and uses more storage than it needs. The admin debug info shows this case. Fix it later if it occurs.
- If a file is still over the limit, the user cannot post that clip. The trim window is always 30 s, and the app does not encode again at a lower bitrate.

## Design

### 1. Encoder, iOS (`mobile/ios/Runner/VideoTools.swift`)

In `AVVideoCompressionPropertiesKey`:

- `AVVideoAverageBitRateKey: 6_000_000` (was `4_000_000`).
- Add `AVVideoMaxKeyFrameIntervalDurationKey: 2` and `AVVideoMaxKeyFrameIntervalKey: 60`. The encoder puts a keyframe at the limit that comes first, so both keys give the same 2 s at 30 fps.

Change the fallback `durationMs` (`?? 20_000`) to `30_000`. Dart always sends `durationMs`, so this value is only a fallback.

### 2. Encoder, Android (`mobile/android/app/src/main/kotlin/cc/lovelinuxalot/familygram/VideoTools.kt`)

`VideoEncoderSettings.Builder().setBitrate(6_000_000).setiFrameIntervalSeconds(2f).build()`. The Media3 default interval is 1 s.

Change the fallback `durationMs` (`?: 20_000`) to `30_000`.

### 3. Worker (`backend/src/index.ts`)

- `MAX_VIDEO_BYTES = 32 * 1024 * 1024`, and the 413 message `'video > 32 MB'`.
- `MAX_VIDEO_MS = 31_000`. It keeps the 1 s margin that `21_000` had over 20 s.
- The comment above `POST /media/video` says "15 MB form". Change it to "32 MB form".

### 4. Mobile Dart

- `mobile/lib/api/api_client.dart`: `maxVideoBytes = 32 * 1024 * 1024`.
- `mobile/lib/util/video_cache.dart`: change the size comment to about 460 MB. Keep `maxNrOfCacheObjects: 20`.
- `mobile/lib/screens/video_trim.dart`: `kMaxVideoMs = 30000`, the title "Choose 30 seconds", and the two "20 s" comments.
- `mobile/lib/screens/upload.dart`: the hint "Videos: up to 30 seconds, one video per post." and the "over 20 s" comment.

### 5. Docs

- `docs/ARCHITECTURE.md`: the R2 layout line (about 6 Mbit/s, 2 s keyframe interval, 30 s max, 32 MB max) and the Cloudflare Stream line (30 s clips).
- `docs/TODO.md`: the video lines.
- `docs/design/2026-12-16-video-posts.md`: add one line under Status that says this doc changes the limits. Do not change the rest, because it is the record of the first design.

## Rollout

1. Deploy the Worker first. An old app sends 20 s clips of 15 MB or less, so it keeps working.
2. Ship the app. A new app with an old Worker gets 400 on a clip over 21 s, and 413 on a file over 15 MiB.

The owner deploys the Worker (`make worker-deploy`). Claude does not.

After the new app ships, do not roll the Worker back to a version before this change. An old Worker rejects a clip over 21 s with the message "width, height and duration_ms required".

## Test

1. `make tc` passes.
2. iPhone (Claude cannot run this step; the owner runs it), with admin debug info on:
   1. Pick a library video longer than 30 s. The trim screen says "Choose 30 seconds". Choose 30 s.
   2. The `Output:` line shows about 30.0 s, about 23 MB and about 6.1 Mbit/s. Use a low-light clip with much motion.
   3. Post it. The post succeeds.
   4. Pick a video of 30 s or less. The trim screen does not open.
3. After the post, Claude downloads the file from R2 and runs `ffprobe`. Expect `hevc` with tag `hvc1`, about 6 Mbit/s for the video stream, and a keyframe about every 60 frames.
4. Android: the same steps on a device, with a low-light clip with much motion. The `Output:` line must show less than 33.5 MB. Record the Android overshoot (output bitrate ÷ 6.1) here. Download the Android post from R2 and do step 3 on it. The Android device test of video posts is still open (`docs/TODO.md`).
5. Compare the new post with an old post of a similar scene, on the same phone.
