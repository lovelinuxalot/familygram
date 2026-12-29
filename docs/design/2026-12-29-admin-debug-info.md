# Admin debug info

Status: implemented, 2026-12-29. Spec review: 2 rounds. Round 1 changed the server flag to a device flag. Implementation review: 1 round, minor findings only.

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

Out of scope: Worker changes, photo data, the video-track bitrate without audio, and the video quality change.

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

## Test

No unit test. The repo has no Flutter test setup (`mobile/test/` and `flutter_test` do not exist), and the formatter is one division.

1. `make tc` passes.
2. Simulator, as an admin:
   1. Turn the switch on in the admin panel.
   2. Pick a video. The upload screen shows the source and output lines.
   3. Post it and open it. The viewer shows the line.
   4. Download the posted file from local R2 and run `ffprobe`. The size and the bitrate on screen match `ffprobe` to the first decimal.
   5. Turn the switch off. The lines go away.
3. Demoted admin: turn the switch on as admin A. Remove the admin role of A with a second admin. Restart the app on the device of A. The upload screen and the viewer show no lines.

## Rollout

Ship the app. The Worker does not change.
