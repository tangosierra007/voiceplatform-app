# The iPhone app's Xcode project

Everything the app does is in `lib/` and `packages/vp_linphone`. This folder is
the shell around it. `tool/ios/build_check.sh` checks it all on a Mac.

## Signing

Signing is automatic. The Team ID isn't in this public repo: copy
`Flutter/Signing.local.example.xcconfig` to `Flutter/Signing.local.xcconfig`
(ignored by git) and fill it in. Unsigned and simulator builds work without it.

## Build with the flutter command first

- `flutter build ios` raises the generated plugin package to iOS 17. After a
  `flutter pub get`, building straight from Xcode fails on the minimum version
  until that has run once.
- `permission_handler` decides which permissions to compile in from the usage
  strings in `Runner/Info.plist`. It finds the file only when the build starts
  in the app's folder. A build started in Xcode compiles none of those in, and
  the microphone reads as refused. Before using Xcode, run
  `launchctl setenv PERMISSION_HANDLER_INFO_PLIST <full path to Runner/Info.plist>`,
  restart Xcode and clear its DerivedData.

A usage string is also a switch, then: add one only for a permission the app
asks for.

## Debug and release differ in two ways

- `RunnerDebug.entitlements` uses `?mode=developer` for the sign-in links, so a
  test phone (Settings, Developer, Associated Domains Development) reads the
  portal's file directly instead of through Apple's servers.
- `tool/ios/debug_info_plist.sh` adds the local network usage string to debug
  builds. The release has none.

## Stand-ins

Flutter builds every plugin that has an iOS side into the app. `stand_ins/` has
three empty packages that take the place of plugins the iPhone app must not
contain, through Flutter's own rule that an app's direct dependency which
`implements` a plugin wins:

| Package | Keeps out | Why |
| --- | --- | --- |
| `no_firebase_core_ios`, `no_firebase_messaging_ios` | Firebase | Push is PushKit and APNs. Firebase Messaging takes over the notification delegate and registers for push by itself. |
| `no_image_picker_ios` | The photo picker | `flutter_zxing` brings it. The app never opens the photo library, and Apple would ask for a usage string. |

They work only while the root `pubspec.yaml` lists them. Android's build doesn't
change.

## Icon

`tool/ios/render_icons.py` draws the set from Android's launcher mark.
