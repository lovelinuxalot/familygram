# Block screenshots and screen recording on iOS and Android

Status: draft, 2026-12-16. Spec review rounds 1 and 2 done.

## Goal

A user cannot take a screenshot or a screen recording of the app on iOS or Android. This is the owner's explicit preference. It replaces the decision in commit `24efcbd`, which blocked Android only.

## Current state

- Android: `MainActivity.kt` sets `FLAG_SECURE` on the main window only. Other activities do not have it: the uCrop crop screen (from `2026-12-16-upload-crop.md`) and the `flutter_web_auth_2` callback screen.
- iOS: no protection.

## Order

Implement `2026-12-16-upload-crop.md` first. Then implement this spec. Test steps that use the crop screen need the crop change.

## Scope

In scope:

- Android: `FLAG_SECURE` on every activity of the app, in every start path.
- iOS: screenshots and screen recordings show black where the app is.
- iOS: the app-switcher snapshot shows a plain colour, not the feed.

Not covered (these are system screens or other processes):

- The keyboard and the QuickType bar.
- The web login page (Custom Tab on Android, `ASWebAuthenticationSession` on iOS).
- The Face ID prompt, the system photo picker and the system share sheet.
- iOS only: the native crop screen. It opens on top of the Flutter view, and the package protects only the Flutter view. It shows the user's own photo before it is shared, the same as the system photo picker. (Android covers the crop screen through §1.)
- A second camera that photographs the screen.

Out of scope:

- Detection or reports to an admin when someone takes a screenshot.
- A switch to turn the block off. It is always on.

## Design

### 1. Android: an `Application` subclass

- Add `FamilygramApplication.kt` next to `MainActivity.kt`. It extends `android.app.Application`.
- In `onCreate`, register one `ActivityLifecycleCallbacks`. In `onActivityCreated`, set `FLAG_SECURE` on the activity's window.
- In `AndroidManifest.xml`, change `android:name="${applicationName}"` to `android:name=".FamilygramApplication"`.
- Remove the `FLAG_SECURE` code from `MainActivity.kt`. The callback runs inside `super.onCreate`, before the window shows, so one place covers all activities.

The `Application` runs before every activity, also when Android restores only the top activity after process death, or when the browser starts the login callback activity in a new process.

### 2. iOS: `screen_protector` package

iOS has no public API to block a screenshot. The method that works in practice puts a view inside the secure canvas of a hidden secure text field. iOS leaves that canvas out of screenshots and recordings.

Use the `screen_protector` package for this. Do not write our own layer code.

- Add it with `flutter pub add screen_protector:1.5.3`. Pin the exact version, because this spec depends on its internals.
- It uses the `ScreenProtectorKit` 1.5.1 pod. That pod calls `ScreenPreventerKit`, a closed binary framework. Its symbols show the secure text field method (`setSecureTextEntry:`, `_UITextFieldCanvasView`, `_UITextLayoutCanvasView`) applied to the Flutter view, with a re-apply path (`forceReapply`, `refreshWindowIfNeeded`).
- This is a native plugin. After the change, run `make clean && make setup && make dev`.

Reasons for the package:

- The method has many traps: the layer order, the private class names of the secure layer, the window geometry on rotation and iPad, and the time when the window exists. The package maintainers already handle these and update them for new iOS versions.
- The package finds the Flutter view of the active scene (`FlutterRootViewResolver.swift`), so it works with our `FlutterSceneDelegate`.
- Its iOS pod target is 12.0. Our target is 15.0.

Option not chosen: `no_screenshot`. Version 2.0.1 needs Flutter 3.44 or later. This machine has Flutter 3.41.9.

### 3. iOS: calls at startup and on resume

In `mobile/lib/main.dart`, on iOS only (`Platform.isIOS`):

- Call `ScreenProtector.preventScreenshotOn()` after the first frame. The secure layer also blanks screen recordings. The Dart API of 1.5.3 has no `preventScreenRecordOn`, although the native side has it.
- Call it again in the existing `didChangeAppLifecycleState` on `resumed`. The package applies protection only when the scene is active and has a key window. A first frame while the scene is not active can skip it.

Rules:

- Do not call the package on Android. Android uses §1 only, so each platform has one method.
- Wrap the calls in `try`/`catch`, log with `flog`, and continue. The catch gets only plugin errors. The package returns `true` also when it cannot apply protection, so only device tests (steps 4 and 5) prove the block.
- Add one short code comment that names the risk and points to this spec.

### 4. iOS: app-switcher cover in `SceneDelegate`

The package covers the app-switcher snapshot only from `applicationWillResignActive`. With scenes, iOS does not send that call, and the Flutter 3.41.9 engine does not forward it to plugins. So do not use the package's `protectDataLeakage*` calls.

In `mobile/ios/Runner/SceneDelegate.swift`:

- Override `sceneWillResignActive(_:)`. Call `super` first. Add a plain `UIView` with `.systemBackground` over the full window, on top. It follows the iOS light or dark mode, close to the app theme.
- iOS also sends `sceneWillResignActive` for the Face ID prompt, Control Center and call banners. The cover then shows for a short time. This is accepted.
- Override `sceneDidBecomeActive(_:)`. Call `super` first. Remove the cover view.
- `super` is necessary, because `FlutterSceneDelegate` forwards scene events to the plugins.

## Risks

- The iOS method uses undocumented iOS internals. A future iOS update can break it. Then screenshots work again until the package gets a fix. Test each new major iOS version before release (test step 6).
- If the first device test (step 4) fails, iOS is not blocked. Then tell the owner. Do not write our own layer code without a new decision.
- iOS still saves the user's screenshot. It shows black where the app is.

## Test plan

1. Run `make tc`.
2. Android emulator: take a screenshot in the feed and in the crop screen. Each is black or blocked.
3. Android: open the recent apps view from the feed and from the crop screen. The app is blank.
4. iOS real device: take a screenshot in the feed, in the full-screen photo view and in post detail. The screenshot shows black where the app is.
5. iOS real device:
   1. Start a screen recording from Control Center, then open the app. The recording shows black.
   2. Open the app switcher and take a screenshot. The app card shows the plain colour, not the feed.
6. iOS real device: check touches, scroll, the keyboard, the photo picker, the share sheet and the Face ID prompt. Repeat steps 4 to 6 for each new major iOS version.
7. iOS: rotate the iPhone to landscape in the full-screen photo view. Touches and layout still work. On an iPad simulator, use Split View. Touches and layout still work.
8. iOS simulator on iOS 15 and on the newest iOS: the app starts and works.
9. Android: sign in with Google. The login callback returns to the app.
10. Android process death: open the crop screen and press Home. Run `adb shell am kill cc.lovelinuxalot.familygram`. Open the app from recents and take a screenshot. The screenshot is black.

Do step 4 first, on a real iPhone, before the other steps.
