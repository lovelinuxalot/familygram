# Admin debug info

Status: implemented, 2026-12-29. Spec review: 2 rounds. Round 1 changed the server flag to a device flag. Photo sections §7 to §8a: 2 more rounds, implemented; implementation review 1 round, minor findings only. Implementation review: 1 round, minor findings only.

## Goal

An admin can turn on "debug info" in the admin panel. When it is on, the app shows technical data on screen. The first data is the video size and bitrate, to analyze video quality before the 30 s video change.

Today the only debug switch is the `DEBUG_LOGGING` Worker secret. It needs `wrangler secret put`, and its output goes only to `wrangler tail` and to Console.app on a Mac. Nothing shows in the app.

## Decisions (owner, 2026-12-29)

| Topic | Decision |
|---|---|
| Who sees debug info | Only admins. |
| Order | This change first. The video quality change (keyframe interval, bitrate, 30 s, size cap) comes after it. |
| Where the flag is stored | On the device, in secure storage. It does not follow the account to other devices (decided by Claude after spec review, owner can override). |
| `DEBUG_LOGGING` | No change. The new switch does not change Worker logs or `flog` output (decided by Claude, owner can override). |

## Why a device flag

All debug data in this change comes from local files and `VideoTools.probe`. The server has nothing to add. A server flag would need a migration, a new column in the `requireUser` query for each request, and a new route. If the Worker ran before the migration, each authenticated request would fail with 500. The device flag has none of these risks.

## Scope

In scope:

- `debugInfoProvider` in `mobile/lib/state/debug_info.dart`.
- A switch in the admin panel app bar.
- Video data on the upload screen (source and output) and in the video viewer.
- A short section in `docs/LOGGING.md`.

Out of scope: Worker changes, the video-track bitrate without audio, and the video quality change. Photo data was added later (§7, §8).

## Design

### 1. State: `mobile/lib/state/debug_info.dart`

`DebugInfoController extends StateNotifier<bool>`:

- The constructor reads the key `debug_info` from `secureStorageProvider`. The value `'1'` sets `state = true`. A read error keeps `false`. The read writes `state` only if `set()` has not run yet, so a late read cannot undo a tap.
- `set(bool on)` sets the state and writes `'1'` or deletes the key. A storage error is ignored, and the state still changes for this session.

`debugInfoProvider` is a `StateNotifierProvider<DebugInfoController, bool>`. Logout does not clear the flag, because the `isAdmin` gate already controls who sees the data.

The screens show debug info only when `me.isAdmin && ref.watch(debugInfoProvider)`. If an admin loses the admin role, the data goes away on the next `/me`. The app gets a new `/me` at app start, after a family revoke, and after some admin-panel actions.

### 2. Admin panel (`mobile/lib/screens/admin_panel.dart`)

An `IconButton` in the app bar `actions`. It shows `Icons.bug_report` when on and `Icons.bug_report_outlined` when off. The tooltip is "Debug info: on" or "Debug info: off". A tap calls `set(!on)`.

### 3. Formatter (`mobile/lib/util/video_tools.dart`)

`String videoStats({required int bytes, required int durationMs, required int width, required int height})`

It returns, for example, `1080×1920 · 20.0 s · 10.4 MB · 4.2 Mbit/s`. MB is 1,000,000 bytes, so it matches the numbers that `ffprobe` gives. The bitrate is `bytes * 8 / seconds`. This includes the audio (about 0.13 Mbit/s) and the MP4 container. A duration of 0 shows `? Mbit/s`.

### 4. Upload screen (`mobile/lib/screens/upload.dart`)

When debug info is on, two lines of grey 12 px text show under the video preview:

- `Source: <videoStats>`. The size comes from `File(x.path).length()`. The dimensions and duration come from the `VideoTools.probe` result that `_prepareVideo` already has.
- `Output: <videoStats>` of the compressed file.

`_prepareVideo` always reads the two sizes and stores them, with the source probe, in `_PickedVideo`. So `build` reads no files, and the lines show when the admin turns the flag on after the video is picked.

### 5. Video viewer (`mobile/lib/screens/video_viewer.dart`)

When debug info is on, one line of white 12 px text shows on a `Colors.black54` box at the top of the video. It is the `videoStats` of the cached file. The size comes from `File.length()` in `_load`. The duration (`c.value.duration`) and the dimensions (`c.value.size`) come from the controller, so all values come from the file on screen.

### 6. `docs/LOGGING.md`

Change the opening sentence, which says there is a single switch. Add a short section "In-app debug info (admins)". It says what the switch shows, that it is per device, and that it does not change `DEBUG_LOGGING` or `flog`.

## Photo debug info (added 2026-12-29)

The owner asked for photo data in the same way. The same switch and the same gate (`showDebugInfoProvider`) apply.

### 7. New post screen, photos (`mobile/lib/screens/upload.dart`)

`_PickedItem` gets `pickedBytes`: the byte count of the file that the picker gives, read in `_ingest` from the bytes it already has. A re-crop keeps the `pickedBytes` of the original pick.

When debug info is on, one line of grey 12 px text shows under the photo carousel, for the photo on screen:

`Photo <n>: picked <size> · upload <w>×<h> <size> · feed <size>`

- `picked` is the picker's output, not the original library file (`maxWidth: 4096, imageQuality: 95`): JPEG q95 for most photos, PNG for PNG sources and for images with alpha, GIF for GIF on iOS. It can be larger than the original HEIC. The line shows no resolution for it.
- `upload` is the full WebP (2000 px short edge, quality 82) with its dimensions from `_PickedItem`. The post detail screen and the photo viewer show this file.
- `feed` is the WebP with a 1200 px short edge. The feed and the profile grids show it.

The line uses a second `AnimatedBuilder` on `_previewCtrl`, with the same clamp as the `n/N` counter. It shows also for a single photo. `build` reads no files: the sizes come from the byte arrays in memory.

### 8. Photo viewer (`mobile/lib/screens/image_viewer.dart`)

`ImageViewerScreen` becomes a `ConsumerStatefulWidget`. When debug info is on and the viewer has a `post`, one line shows at the top, in the same style as the video viewer: `<w>×<h> · <size>` for the photo on screen.

- `<w>×<h>` comes from `post.media[i]`. Missing values show `?`.
- `<size>` is the length of the full file in the cache that `CachedNetworkImage` uses (`DefaultCacheManager`, key `cacheKey ?? url`; `MediaImage` sets no cache manager and no disk size limit).
  1. Read `(await DefaultCacheManager().getFileFromCache(key))?.file`. This has no expiry check. The Worker sends `max-age=900`, and the signed URL expires after 1 hour, so a new download of an old entry can fail while the photo still shows from the cache.
  2. Only if that is null, call `getSingleFile(url, key: cacheKey)`. The feed caches only the feed tier, so the full file is often not in the cache when the viewer opens. The cache manager joins this call with the download that `MediaImage` started while both run.
- The viewer reads a size only while `showDebugInfoProvider` is true. `build` starts the read for the page on screen when that page has no size and no read in progress. The read checks `mounted` before `setState`. Only non-null sizes go into the map, so `build` reads no files. A page without a size shows `…`. A failed read keeps `…` and does not change how the image loads.
- The single-photo legacy shape has no `post`, so it shows no line.

The size text uses `formatBytes` (`mobile/lib/util/bytes.dart`).

### 8a. `docs/LOGGING.md`

Add the photo line of the New post screen and the photo viewer line to the "In-app debug info (admins)" list. Say that `picked` is the picker's output and not the original file.

## Test

No unit test. The repo has no Flutter test setup (`mobile/test/` and `flutter_test` do not exist), and the formatter is one division.

1. `make tc` passes.
2. Simulator, as an admin:
   1. Turn the switch on in the admin panel.
   2. Pick a video. The upload screen shows the source and output lines.
   3. Post it and open it. The viewer shows the line.
   4. Download the posted file from local R2 and run `ffprobe`. The size and the bitrate on screen match `ffprobe` to the first decimal.
   5. Turn the switch off. The lines go away.
3. Photos, as an admin with debug info on: pick two photos. The line under the carousel changes when you swipe. Crop one photo: its `upload` values change, and its `picked` value stays. Write down the `upload <w>×<h> <size>` of each photo. Post. In the feed, tap the post to open the viewer. For each photo, the viewer line is the same as the `upload` values that you wrote down. Check this also for a single-photo post. While you do this, run `wrangler tail` on the local Worker: expect one `GET /media/posts/...` for each full file when the viewer first opens.
   Then wait more than 1 hour without a pull to refresh, and open the same photo again. The size shows.
4. Demoted admin: turn the switch on as admin A. Remove the admin role of A with a second admin. Restart the app on the device of A. The upload screen, the video viewer and the photo viewer show no lines.

## Rollout

Ship the app. The Worker does not change.
