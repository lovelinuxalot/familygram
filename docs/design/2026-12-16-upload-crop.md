# Crop photos before posting

Status: draft, 2026-12-16. Spec review rounds 1 and 2 done.

## Goal

A user can crop each photo on the New post screen (`mobile/lib/screens/upload.dart`) before they share the post. After the post is shared, crop is not possible.

## Scope

In scope:

- Crop from the thumbnail strip on the New post screen.
- Crop shapes: original, 1:1, 4:5, 16:9 and free crop, on iOS and Android.
- The preview shape uses the same rule as the feed.

Out of scope:

- Crop, replace or edit after the post is shared.
- Our own crop screen, filters or other edit tools.
- Backend or database changes. The app already sends the processed bytes, width and height.

## Design

### 1. Feed display change (separate earlier commit)

The uncommitted change in `mobile/lib/widgets/post_carousel.dart` is a prerequisite. Commit it first as its own `fix:` commit. It changes all posts, old and new, in both consumers: the feed (`post_tile.dart:65`) and post detail (`post_detail.dart:155`).

- The tallest photo sets the pane shape, clamped to 0.75–1.91 (width / height). The lower bound 0.75 keeps standard 3:4 phone photos edge to edge.
- Each photo shows in full (`BoxFit.contain`) on black.
- Accepted effect: old posts with photos taller than 3:4 (for example 9:16) now show black side bars instead of a crop.

### 2. Dependency

- Add `image_cropper` with `flutter pub add image_cropper`. The resolver picks 12.2.1 with the installed Flutter 3.41.9.
- It opens the native crop screen: TOCropViewController on iOS, uCrop on Android.
- Android: add the `com.yalantis.ucrop.UCropActivity` entry to `AndroidManifest.xml`, as the package README says.
- iOS: no `Info.plist` change.
- This is a native plugin. After the change, run `make clean && make setup && make dev`.

### 3. Crop control on the thumbnail strip

The user asked for "an edit button on top of the image thumbnail". The strip (`upload.dart`, `_carouselPreview`) already knows the index `i` of each thumbnail. So the preview `PageController` does not change.

- Tap on a 64 × 64 thumbnail opens the crop screen for that photo. The full tile is the tap target.
- Show a small `Icons.crop` badge at the bottom left of each thumbnail, so the user sees that crop exists. The × button stays at the top right.
- Semantics label on the tile: "Crop photo N".
- Tap does nothing while `_processing` or `_uploading` is true.
- Move the preview `PageController` from `build()` to a `State` field, and dispose it in `dispose()`. After a crop, call `jumpToPage(j)` so the large preview shows the cropped photo.

### 4. Crop flow: `_cropAt(int i)`

1. If `_processing` or `_uploading` is true, stop.
2. Capture `final old = _items[i]`. Set `_processing = true`.
3. Call `ImageCropper().cropImage(...)` with:
   - `sourcePath: old.source.path`
   - `compressQuality: 100`, so the crop adds no extra lossy step before `_processImage`.
   - `AndroidUiSettings(initAspectRatio: CropAspectRatioPreset.original, lockAspectRatio: false, aspectRatioPresets: [...])`. The plugin ignores the presets when `initAspectRatio` is not set.
   - `IOSUiSettings(aspectRatioPresets: [...])`.
4. If the result is `null` (the user cancelled), set `_processing = false` and stop.
5. Read the cropped file bytes. Run the existing `_processImage`.
6. If `!mounted`, stop. Find `final j = _items.indexOf(old)`. If `j < 0`, set `_processing = false` and stop.
7. Replace `_items[j]` with a new `_PickedItem`. Keep `old.source`. Use the new `full`, `thumb`, `width` and `height`. Set `_processing = false`. Call `jumpToPage(j)` on the preview controller.
8. On error: if `mounted`, set `_error = friendlyError(e)` and `_processing = false`, like `_ingest`.

Crop shapes:

- The plugin has no 4:5 preset. `ratio5x4` is landscape. Define one class that implements `CropAspectRatioPresetData` with name `4:5` and data `(4, 5)`.
- Use one list on both platforms: `[original, square, <4:5 class>, ratio16x9]`. TOCropViewController 3.1.2 does not flip a preset that comes from this list.

Rules:

- Crop always starts from the original picked file (`source`). A second crop does not build on the first crop.
- The new item has `mediaId == null`. If an earlier Share attempt failed after this photo uploaded, the next Share uploads the cropped version. The old upload stays as a `pending_media` row and an R2 object. `sweepPendingMedia` (`backend/src/index.ts`) deletes it on the user's next upload after 24 hours.

### 5. Disable other actions during processing

Share, the thumbnail ×, "Start over" and "Add more" use `_processing || _uploading` as the disable condition. Now, Share, × and "Start over" check only `_uploading`. Without this change, a Share or a remove during a crop can upload the wrong photo or break the `mediaId!` step in `_submit`.

### 6. Same shape rule in preview and feed

- Move the shape rule to one top-level function in `post_carousel.dart`: `double paneAspectRatio(Iterable<double> ratios)`. It returns 1.0 for an empty input.
- Use it in `PostCarousel` and in `_carouselPreview()`.

## Known limits

- Android: `UCropActivity` is a separate activity. The screenshot block for it comes from `2026-12-16-screenshot-block.md`, which lands after this spec.

## Test plan

To read photo sizes in steps 3, 4, 6 and 9, run this against local D1:

```sh
cd backend && npx wrangler d1 execute familygram --local -c wrangler.local.jsonc \
  --command "SELECT post_id, idx, width, height FROM post_media ORDER BY rowid DESC LIMIT 5"
```

1. Run `make tc`.
2. Feed: open existing posts with 3:4, 9:16 and landscape photos. Check the feed and post detail. 3:4 photos fill the width. 9:16 photos show in full with side bars.
3. iOS simulator, portrait photo: select 4:5 and share. In D1, width / height is about 0.8.
4. iOS simulator: pick 3 photos. Crop photo 2. Open the crop screen on photo 3 and cancel. Share. The feed shows photo 2 cropped and photos 1 and 3 unchanged. The large preview moved to photo 2 after the crop.
5. iOS simulator: crop photo 1 two times. The second crop screen shows the full original photo.
6. Android emulator: the crop screen shows original, 1:1, 4:5 and 16:9, and allows free crop. Tap 4:5 two times and check that the crop box stays 4:5. Repeat step 3 and step 4.
7. Android real device: take a portrait photo with the camera and crop it. The feed shows it upright, not rotated.
8. During crop processing, Share, × and "Start over" are disabled.
9. Failed Share with a partial upload:
   1. Pick 2 photos. Start the share, and stop `make worker` after photo 1 uploads. The button shows "Retry".
   2. Crop photo 1.
   3. Start `make worker`. Tap Retry.
   4. In D1, `post_media` width and height for idx 0 match the crop. A `pending_media` row for the old upload stays.
