# Video posts

Status: draft, 2026-12-16. Package check done. Spec review rounds 1 and 2 done.

The limits changed on 2026-12-29 (30 s, 6 Mbit/s, keyframe every 2 s, 32 MB). See `2026-12-29-video-quality.md`. This doc keeps the first design.

## Goal

A family member can post one short video (20 s maximum). The family can watch it in the app. The video ships in the same release as the crop and screenshot-block changes (commits `f444349`, `d1384a8`, `18d9e42`).

## Decisions (owner, 2026-12-16)

| Topic | Decision |
|---|---|
| Post type | One video per post. No photos in the same post. |
| Feed | Cover image with a play icon. Tap to play, with sound. |
| Over 20 s | Trim screen in the app. No spatial crop. |
| Codec | H.265 (HEVC), 1080p maximum, 30 fps maximum, about 4 Mbit/s, AAC audio. MP4 with the `hvc1` sample entry. |
| Server limit | Reject a video upload over 15 MB. |
| Replay | Play from the disk cache. No second download. |
| Compression | Own small plugin (Swift and Kotlin). See §4. |
| Playback | Tap opens a full-screen player. No playback inside the feed. |
| Devices | Must record and play on current Samsung Galaxy phones and on iPhones. |

## Usage and cost (production, 2026-12-16)

- Usage is small: a few members and a few posts per month. The R2 bucket holds well under 1 GB.
- A 20 s video at the target settings is about 10 MB. At 12 videos per month, storage grows about 120 MB per month. The 10 GB free tier lasts about 7 years.
- R2 and Workers do not charge for data out. Each play is about 10 MB of mobile data for the viewer, and a replay from the cache is free.

## Scope

In scope:

- Pick a video from the library. The app does not record videos (owner decision, 2026-12-16).
- Trim a video that is longer than 20 s.
- Compress on the phone, make a cover image, and upload.
- Show video posts in the feed, post detail and profile grids.
- Full-screen playback.
- Share or save a video for members with the download permission.

Out of scope:

- Photos and a video in the same post.
- Autoplay in the feed.
- Spatial crop, filters, mute, or speed control.
- Server-side transcoding.
- HTTP Range support on `/media`. The app downloads the full file before it plays (see §6).

## Design

### 1. Database: migration `0011_video_media.sql`

- `post_media`: add `kind TEXT NOT NULL DEFAULT 'image' CHECK (kind IN ('image', 'video'))` and `duration_ms INTEGER`.
- `pending_media`: add the same two columns.
- For a video row: `image_key` is the MP4 file, `thumb_key` is the cover image, and `width` and `height` are the display size after the rotation flag.
- Existing rows stay `image`.

### 2. Worker: upload

The photo route `POST /media` parses a multipart form in memory. A 15 MB form can use more CPU than the Workers free plan allows, so a video uses a raw body and a stream to R2.

1. `POST /media/video?width=&height=&duration_ms=`
   - Body: the MP4 bytes. `Content-Length` is required.
   - Reject with 415 when `Content-Type` is not `video/mp4`. Store the literal `contentType: 'video/mp4'`, never the client header.
   - Reject with 413 when `Content-Length` > `15 * 1024 * 1024`. Reject with 400 unless all values are integers with `Content-Length` > 0, `1 ≤ duration_ms ≤ 21000` and `1 ≤ width, height ≤ 4096`.
   - Stream the body to R2 at `posts/<user>/<media_id>.mp4` (`c.env.MEDIA.put(key, c.req.raw.body, ...)`).
   - Insert a `pending_media` row with `kind = 'video'` and an empty `thumb_key`. Return `{ media_id }`.
   - Run `sweepPendingMedia` in `waitUntil`, like `POST /media`, so a member who posts only videos also cleans up.
2. `POST /media/video/:id/cover` (POST, because CORS allows no PUT and no route uses it)
   - Multipart field `thumb`, 1 MB maximum (checked after `formData()`, like the photo route). Accept only `image/webp`, and store the literal `image/webp`.
   - The pending row must belong to the caller and have `kind = 'video'`. Otherwise return 404.
   - Store at `posts/<user>/<media_id>_thumb.webp` and set `thumb_key`.
3. `sweepPendingMedia` already deletes `image_key` and `thumb_key`. Skip an empty `thumb_key`.

### 3. Worker: create post and read

- `createPostFromPendingMedia`: a video must be the only `media_id`, and it must have a `thumb_key`. Otherwise return 400. Copy `kind` and `duration_ms` to `post_media`.
- `fetchMediaForPosts`, `decoratePost` and the profile thumb query (`decorateThumb`): return `kind` and `duration_ms` for each media item.
- For a video item, `image_url` is the signed **cover** (`thumb_key`), and a new field `video_url` is the signed MP4. So an older app shows and shares the cover everywhere (§8). The legacy top-level `image_url` follows `media[0].image_url`.
- New-post push text: "shared a new video" for a video post (`fanOutNewPost`, now "shared a new photo").
- `GET /media/...` needs no change. It serves the MP4 with the stored `Content-Type`.
- Delete and report paths need no change. They already delete `image_key` and `thumb_key`.

### 4. Phone: compression plugin

#### Package check (2026-12-16)

No pub.dev package meets the codec decision on both platforms:

| Package | Result |
|---|---|
| `video_compress` 3.1.4 | No H.265 code on either platform. Presets only, no bitrate. |
| `light_compressor` 2.2.0 | iOS hard-codes `AVVideoCodecType.h264` (`LightCompressor.swift:327`). No trim. |
| `easy_video_editor` 0.1.7 | No codec or bitrate setting. |
| `video_trimmer` 6.0.0 | Trim only, no H.265 output. |
| `pro_video_editor` 2.61.0 | Needs Flutter 3.44. No H.265 output option found. |
| `ffmpeg_kit_flutter_new` 6.0.0 | H.265 through x265, but GPL 3.0 makes the app GPL. Adds tens of MB. |

So the app gets its own plugin: a method channel to native code in the Runner projects. It uses only Apple and Google libraries.

#### Channel `familygram/video`

Dart wrapper: `mobile/lib/util/video_tools.dart`. All native work runs off the main thread.

| Method | Input | Output |
|---|---|---|
| `probe` | `path` | `durationMs`, `width`, `height` (after the rotation flag), `hasAudio` |
| `frames` | `path`, `timesMs` (list), `maxHeight` | list of JPEG bytes (trim strip and cover). One time gives an exact frame; several give the nearest sync frames. |
| `compress` | `path`, `startMs`, `durationMs` | `path` of the MP4, `width`, `height`, `durationMs`, `codec` |

`compress` sends progress events (0.0 to 1.0) on an event channel `familygram/video/progress`. `cancel` stops a running `compress`; the upload screen calls it when the user leaves during preparation. A second `compress` while one runs fails with `busy`.

#### iOS: `mobile/ios/Runner/VideoTools.swift`

- Register the channel in `AppDelegate` with `self.registrar(forPlugin: "VideoTools")!.messenger()`. Do not use `window`: the app uses scenes, so `AppDelegate.window` is nil at launch.
- `AVAssetReader` with `timeRange` for the trim. `AVAssetReaderVideoCompositionOutput` with an `AVMutableVideoComposition`: `renderSize` from `preferredTransform` (scale so the short side is 1080 or less), `frameDuration` 1/30.
- HDR to SDR: set `colorPrimaries`, `colorTransferFunction` and `colorYCbCrMatrix` to the 709 values on the `AVMutableVideoComposition`, and ask the reader output for `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange`. Writer colour tags alone do not convert.
- `AVAssetWriter` (MP4): `AVVideoCodecType.hevc`, `AVVideoAverageBitRateKey` 4,000,000, `AVVideoExpectedSourceFrameRateKey` 30, profile HEVC Main (8-bit), colour properties BT.709. AAC audio, 128 kbit/s. `shouldOptimizeForNetworkUse = true`.
- If the app goes to the background during `compress`, cancel the writer, delete the partial file, and return the error "Video preparation stopped. Try again." The upload screen keeps the picked video so the user can retry.
- `frames`: `AVAssetImageGenerator` with `appliesPreferredTrackTransform = true`.
- A source without an audio track writes video only.

#### Android: `mobile/android/app/src/main/kotlin/.../VideoTools.kt`

- Register the channel in `MainActivity.configureFlutterEngine`.
- Build and start the `Transformer` on the main thread (it needs a `Looper` thread). Media3 does the encode work on its own threads, so the UI does not block. `probe` and `frames` run on a background thread.
- Add `androidx.media3:media3-transformer`, `media3-effect` and `media3-common` to `app/build.gradle.kts`. Pin them to the same version that the resolved `video_player_android` uses for `media3-exoplayer` (1.8.0 in `video_player_android` 2.9.1). All Media3 modules must have one version. Media3 needs minSdk 21; Flutter uses 24.
- `Transformer.Builder`: `setVideoMimeType(MimeTypes.VIDEO_H265)`, `setAudioMimeType(MimeTypes.AUDIO_AAC)`, `DefaultEncoderFactory` with `VideoEncoderSettings` bitrate 4,000,000.
- `MediaItem.ClippingConfiguration` for the trim. `Presentation.createForHeight(h)` with `h` computed so the short side is 1080, only when the short side is over 1080. `FrameDropEffect` to 30 fps.
- HDR sources: tone-map to SDR (`Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL`).
- The default muxer writes `hvc1` for H.265 (Media3 `Boxes.java`).
- `frames`: `MediaMetadataRetriever.getScaledFrameAtTime` on API 27 and later. Below 27, `getFrameAtTime` and `Bitmap.createScaledBitmap`.

#### Rules

- If the output codec is not H.265 (for example, Media3 falls back to H.264 on a phone with no H.265 encoder), stop with the error "This phone cannot prepare videos." Do not upload. Log the codec with `flog`.
- Never upload the original file.
- Delete the compressed output and the picker's copy of the source file after the post is created, and when the user leaves the screen. A 4K source copy can be hundreds of MB.
- The cover is the frame at the trim start, re-encoded to WebP with the existing `flutter_image_compress`, 1200 px long edge, like the photo thumb.

### 5. Phone: upload screen

- Add a "Choose video" button next to the photo buttons. It picks from the library with `image_picker`. There is no "Record video" button.
- `Info.plist`: change the photo library strings to mention videos. No microphone permission is needed, because the app does not record. This is a native change: run `make clean && make setup`.
- After a video is picked, the photo buttons and the crop strip hide. The preview shows the cover with a play icon and the duration.
- If the video is longer than 20 s, open the trim screen (§7) before compression.
- Show progress for compression, then for upload.
- `api_client.dart`: add `uploadVideo(File, width, height, durationMs)` and `uploadVideoCover(mediaId, bytes)`. Then use the existing `createPost`.
- `uploadVideo` streams the file with `Options(contentType: 'video/mp4', headers: {Headers.contentLengthHeader: length})`. Dio sets neither header for a `Stream` body. Its `sendTimeout` is 10 minutes, because Dio applies `sendTimeout` to the full body. It reports upload progress.
- Before the upload, check the file size against `15 * 1024 * 1024` on the phone. Show "This video is too large to share." Do not retry a 413.
- `uploadVideo` and `uploadVideoCover` map a 413 and a `sendTimeout` to a `VideoUploadException` with video texts. `friendlyError` shows its message. The existing texts mention photos.
- A failed upload does not retry by itself. The button shows "Retry" when a step already completed, and "Share" when nothing was uploaded yet. The screen keeps `mediaId` after the video upload and a `coverDone` flag after the cover upload. Retry runs only the steps that did not complete: video, then cover, then `createPost`.

### 6. Phone: playback

- `PostMedia` gets `kind` (default `image` when absent), `durationMs` and `videoUrl`. `Post` gets `isVideo`. `PostThumb` gets `kind` for the profile grids.
- Add `video_player` and `flutter_cache_manager` to `pubspec.yaml` (`flutter_cache_manager` is now only a transitive dependency, and the `depend_on_referenced_packages` lint fails `make tc` on a direct import). `video_player` is a new native plugin: run `make clean && make setup`.
- `PostCarousel`: for a video, show the cover (`thumb_url`) with `paneAspectRatio`, `BoxFit.contain` on black, a play icon and the duration. Tap opens the video screen.
- New route `/video` with `VideoViewerScreen`:
  - Get the file through one helper, `videoFile(post)` in `mobile/lib/util/video_cache.dart`. The share action uses the same helper.
  - The helper uses its own `CacheManager(Config('familygramVideo', maxNrOfCacheObjects: 20, stalePeriod: Duration(days: 90)))`. The default cache holds 200 objects for all images, so feed scrolling would remove a played video. 20 videos use about 200 MB of disk at most.
  - Cache key: the path of `videoUrl` without the query (the R2 key). Sibling posts in two families share one R2 key, so they share one cached file.
  - `getFileFromCache(key)` first, and use that file at any age. Do not use `getSingleFile`: it downloads again after the `max-age` of 900 s.
  - On a cache miss, call `api.getPost(postId)` for a fresh `video_url` (signed URLs expire after 3600 s, and the feed does not refresh on resume). Then `downloadFile(freshUrl, key: key)`.
  - Play it with `video_player` (`VideoPlayerController.file`). Show a progress indicator during the download.
  - Controls: play and pause, a seek bar, and the share button when `canDownload` is true.
  - iOS: while `ScreenProtector.isRecording()` is true, or after the `onScreenRecord(true)` listener fires, pause the video and show "Playback pauses while the screen is recorded." The secure layer hides the picture, but a recording still takes the sound.
- Profile grids: show the cover with a small video icon.
- `share.dart`: for a video, get the file with `videoFile(post)`, and share it with the `.mp4` extension. This works also when the video was never played.

### 7. Phone: trim screen

`mobile/lib/screens/video_trim.dart`, built with `video_player` and Flutter widgets. No trim package.

- Opens only when `probe` returns more than 20 s.
- A `video_player` preview that loops the selected part.
- A strip of 10 frames from `frames` across the full video.
- A 20 s window on the strip. The user drags it to move the start. The window cannot be longer than 20 s, and it can be shorter at the end of the video.
- Start and end shown as time (`0:12–0:32`).
- "Use this part" returns `startMs` and `durationMs` to the upload screen, which then calls `compress`.

### 8. Older app versions

Because `image_url` is the cover for a video item (§3), an installed 1.6.0 app shows the cover in the feed, post detail, the photo viewer and the profile grids. Its share button shares the cover image. It cannot play the video. No rollout gate is necessary, but family members should update to see videos.

### 9. Screenshot block

- Picture: `video_player` draws into a Flutter texture inside the Flutter view, so the iOS secure layer covers it. Android `FLAG_SECURE` covers it.
- Sound: a screen recording also takes app sound.
  - iOS: the player pauses while the screen is recorded (§6). iOS also reports AirPlay screen mirroring as capture, so the player pauses during mirroring too. This is accepted.
  - Android: in `FamilygramApplication.onCreate`, on API 29 and later, call `AudioManager.setAllowedCapturePolicy(AudioAttributes.ALLOW_CAPTURE_BY_NONE)`. The manifest attribute `allowAudioPlaybackCapture="false"` still allows capture by system apps such as the Samsung recorder.
- iOS: `video_player` also adds an `AVPlayerLayer` to the Flutter view's layer. The screenshot test (step 9) confirms that the secure layer covers it.

### 10. Rollout

These steps need the owner. Run them in this order:

1. `make worker-migrate-prod` (migration 0011). The old Worker ignores the new columns.
2. `make worker-deploy`. The new Worker reads `kind`, so it fails with "no such column" if step 1 did not run.
3. Ship the app.

Rollback: after the first video post exists, an older Worker signs the MP4 as `image_url`, and every app shows a broken image. Delete the video posts before a Worker rollback.

### 11. Documentation

Update `docs/ARCHITECTURE.md`: the R2 layout (`posts/<user>/<id>.mp4`), the data model (`kind`, `duration_ms`), and the line that plans Cloudflare Stream for video.

## Risks

- A phone with no H.265 encoder cannot post videos (§4 Rules). All family phones are current models.
- The iOS writer path has more code than an export preset. Fallback if it fails in testing: `AVAssetExportSession` with `AVAssetExportPresetHEVC1920x1080`. It gives no bitrate control, so a 60 fps source can go over 15 MB.
- Unusual sources: variable frame rate, 90 and 270 degree rotation flags, 4K 60 fps, no audio. The test plan covers each.
- Compression of a 4K source takes time and battery. The upload screen shows progress.
- The raw-stream upload avoids a 15 MB multipart parse in the Worker. The CPU cost of that parse on the free plan is not measured. The photo route accepts 12 MB forms today.

## Test plan

1. Run `make tc`. The backend has no test suite, so step 2 checks the new routes by hand.
2. Local Worker: upload a 16 MB file: 413. Upload with `Content-Type: text/html`: 415. Upload a video without a cover, then create a post: 400. Upload a video and a photo in one post: 400. Set a cover on another user's pending video: 404.
3. iPhone: pick a 10 s portrait video from the library. Share it. The feed shows the cover at the right shape. Tap plays it with sound.
4. iPhone: pick a 45 s library video. The trim screen opens. Trim to 20 s and share. The posted video is 20 s or less.
5. Download each test output from R2 and run `ffprobe -show_streams` and `mp4dump`. Expect `hevc` with tag `hvc1` (no `hev1`), 30 fps or less, short side 1080 or less, about 4 Mbit/s, AAC audio when the source has audio, 15 MB or less. Width and height match the stored values.
6. Samsung Galaxy phone: pick a portrait video that the phone recorded, and share it. Play it on the iPhone. Play the iPhone video on the Samsung phone.
7. Play a video, close it, scroll the full feed and both profile grids, wait 20 minutes, turn on flight mode, and play it again. It plays from the cache.
7a. Local Worker with `DEFAULT_TTL_SEC` set to 60: open the feed, wait 2 minutes, tap a video that is not in the cache. It plays.
7b. Share a video that was never played. The shared file is an `.mp4` of the video.
8. A member with the download permission shares a video. The file is an `.mp4` and plays in Photos or Gallery.
9. iPhone: take a screenshot while a video plays: black. Start a screen recording: the video pauses, and the recording is black with no app sound. Samsung Galaxy phone (Android 10 or later): start the Samsung screen recorder with "Media sounds" on, and play a video: the recording is black and has no app sound.
10. Old app (1.6.0, TestFlight): the feed, post detail and the photo viewer show the cover. Share saves the cover image.
11. Sources on both phones: portrait, landscape, 4K 60 fps, HDR iPhone clip, Samsung H.265 clip, a clip under 20 s, a clip without audio, a trim window at the end of a file.
12. Trim: the output is the selected length within one frame, and audio stays in sync.
13. Release build on Android: compression works. Run `./gradlew app:dependencies | grep media3` and expect one Media3 version.
14. iPhone: start compression of a 4K clip and send the app to the background. The app shows the retry error and the picked video stays.
