# Change log for hatter

## Unreleased

### Added

- `createPerKey`: actions for the items of a list. We create them when the
  list shows an item, not for all items in every render.

- `userOnUi` in `UserState` runs an action on the UI thread. Dialogs,
  permissions and other functions of the platform only work there.

- Three more platforms, each its own package or host: the browser
  (`browser/`, Hatter in WebAssembly), the terminal (`hatter-terminal`),
  and desktops with Qt Quick (`hatter-desktop`) on Linux, macOS and Windows.
  See the Readme.
- `Hatter.Marshal`, for the platforms' own packages: text to and from the
  bridges in UTF-8, paths in the file system's encoding.
- `newAppContextWith` in `Hatter.Entry` is for platforms that draw the
  widgets themselves, such as the terminal. They get the view of each render
  and use the same entry points as the others.

- `Hatter.Notification`: notifications that an app can show, change and
  cancel from any thread. The kinds are messages, ringing calls and
  missed calls. On Android, iOS, Qt and in the terminal.
  `onNotificationOpened` in `MobileContext` gets taps on a notification,
  and `onCallButton` gets the buttons of a call.

- `setKeepScreenOn` for Android and iOS, `setShowOverLockScreen` for
  Android, and `setIconNumber` and `hidePushes` for iOS.

- `setOngoingCall`, `setServiceStatus`, `setRunInBackground` and
  `stopBackground` for Android. These need `HatterService`.

- `Hatter.Push`: messages to an app that isn't running. On Android, they
  come through UnifiedPush. On iOS, they come from Apple through a
  relay. `onPush` in `MobileContext` gets the events. On iOS, an extension
  of the app can decrypt pushes. Use `shareWithExtension` to give it the
  keys.

- `Hatter.CallAudio` and `Hatter.CallVideo`: the microphone and camera of
  a call in frames, and the sound and video of the other side. An `Image`
  with an `ImageStream` shows the video. On Android, iOS, Qt and in the
  browser.

- `Hatter.Picture`: shrink a picture file or read its pixels. On Android,
  iOS, Qt and in the terminal.

- `Hatter.DatabaseKey`: a key for the database of an app. It comes from
  the keystore on Android, from the Keychain on iOS, and from a file on Qt
  and in the terminal.

- `pickFile`, `pickFiles`, `pickPicture` and `capturePicture` ask the
  user for files and pictures. `onFilePicked` and `onPicturePicked` in
  `MobileContext` get them. A file comes with the purpose from its request,
  even if Android restarted the app since then. `saveFile` lets the user save
  a file.
  `openFile` and `openUri` open a file or an address in another app. On
  phones and in browsers, the file has a name of your choice there.

- `HatterService` keeps an Android app running in the background. It shows
  the current call or the text of `setServiceStatus` in a notification, and
  keeps microphone and camera access during calls. It can also start with
  the phone. An app only declares it in the manifest.

- Some of these need entries in the manifest of an Android app. The Readme
  has a table of them. An app needs no Java code. It can use
  `HatterActivity` itself instead of a `MainActivity`.

- `copyToClipboard`, `isDarkMode`, `is24HourClock` and `imageSize`.

- `onBack` in `MobileContext` handles the Back button. `onRendered` gets
  the duration of each render.

- `LazyColumn`: a list for many items. It only has views for the items on
  the screen. `lcAtEnd` starts it at the end and follows that, for chats.
  `lcOnScroll` reports the position. `lcJump` scrolls to an item or to the
  end.

- `Tappable` and `LongPressable` give any widget an action.

- New fields in `WidgetStyle`: `wsHeight`, `wsMaxWidth`, `wsMargin`,
  `wsMaxLines`, `wsBorderColor`, `wsAlignSelf` and `wsWeight` (a share of
  the space left in a `Column` or `Row`).

- `fontWeight` and `fontFamily` in `FontConfig`.

- `InputMultiline`, `InputPassword` and `InputAddress` for text fields. The
  keyboard doesn't correct an address.

- New fields in `DeviceInfo`: `diSystem` (name of the OS),
  `diLayoutDensity` (layout units per dp) and `diGraphics` (renderer of
  the window).

- `traced` in `Hatter.Lifecycle` marks a part of your code in the system
  trace of Android.

- With `threadedRts`, `mkAndroidLib` and `mkIOSLib` also run Haskell
  threads between callbacks. Apps can set the options of the Haskell
  runtime: with `rtsOpts` in `mkAndroidLib`, and with `HatterRtsOptions`
  in `Info.plist` on iOS.

- `extraArchives` in `mkIOSLib` links more C libraries. `sign = false` in
  `mkApk` leaves the APK unsigned.

- `Switch` (`switch on action`), the platform's own on/off switch:
  Android's `Switch`, Material's on Qt and in the browser, `UISwitch`,
  a watch `Toggle`, and `[● ]` in the terminal. It fires its action
  only as the user flips it, by a tap or a drag, and moves only when the
  app changes `swOn`. On Qt, Material's accent is now the system's, as on
  Android, not pink.

- `Labelled`, what screen readers say for a widget with no text of its
  own, such as a button showing only an icon: Android's content
  description, `aria-label` in the browser, `Accessible.name` on Qt,
  and `accessibilityLabel` on iOS and watchOS. The terminal leaves it
  out. On Qt, what takes taps is a button screen readers can press.

- `Covered` hides a widget from screen readers while something covers it, such
  as an open menu. On Android, iOS and in browsers.

- `Hidden` hides a widget, such as a page of the app. We keep the native views,
  because a new list starts at the top.

- `wsPaddingY`, padding at the top and bottom where it differs from
  `wsPadding`'s, and `wsCorners`, each corner's radius, so message
  bubbles can join in a run. Corners round the background, and also
  what's on it where all four are the same (`rounded`), as for round
  pictures. On Android, iOS, Qt, the browser and the terminal (padding
  and round pictures only, as cells have no corners).

- `systemStyle`, the colours and text styles of the system theme, for
  views an app draws itself: an accent, background, surface, text and
  error colour among others, and fonts for titles, headings, body text,
  secondary text, labels and captions. Without a system theme, they are Material 3's
  baseline for light or dark mode, which `baselineStyle` also gives.

- `bcEmphasis` in `ButtonConfig`: `Primary` for the main action on a
  screen, `Secondary` for most buttons (the default of `button`),
  `Plain` for only a label, and `Destructive` for deleting or ending
  something. `bcEnabled` is false for a disabled button. Code that builds
  a `ButtonConfig` itself needs the new fields.

- `ImageIcon` draws an icon in a colour of the app.

- `Badge` (`badge count`) for a count that needs attention, such as
  unread messages. Android, Qt and the browser draw Material's badge, a
  pill capped at 999+, in grey with `bdQuiet` (for a muted chat, say).
  iOS draws a similar pill. The terminal shows `(3)`.

- `tiLabel` in `TextInputConfig`, the name of a field. It shows in the
  field while that's empty, and in the border otherwise. Terminals
  show it on the line above. iOS and watchOS only have a placeholder. On
  Android, all fields are now Material's outlined text fields. They take
  the radius of `wsCorners`. Code that builds a `TextInputConfig` itself
  needs the new field.

- `tiAutoFocus` now also focuses a field when it turns on later. On Android,
  it shows the keyboard.

- On Android, `getDeviceInfo` returns the new screen size after a rotation.

- `Swipeable`, an action for a swipe to the right, such as replying to a
  message. On Android, iOS and in browsers with a touch screen.

- `fontSlant` in `FontConfig`, `FontItalic` for italic text, on
  Android, iOS, Qt, the browser and the terminal (`fontOfSize` stays
  upright).

- `Hatter.LayoutCases` has examples of the layout rules for the tests of
  platforms. The label of a box says where it belongs.

- `diName` in `DeviceInfo`, the name the user gave the device:
  Android's device name setting, the name that iOS gives apps, and the
  host name on Qt and in the terminal. It is the model where a platform
  sets none.

- `wsWidth`: a fixed-width style property (platform-native units,
  like `wsPadding`) applied through all platform bridges and
  animatable via keyframes, so sibling rows can align into table
  columns (#245).

- Scan results now carry the advertisement's service data and
  manufacturer data (issue #238): `BleScanResult` gained
  `bsrAdvertisement :: Either BleAdvertisementWithErrors
  BleAdvertisement` (the Left carries every defect found alongside
  the salvaged partial advertisement, since AD structures are
  independent), parsed by the new `Hatter.BleAdvertisement`
  module (re-exported from `Hatter.Ble`) with `serviceDataForUuid`
  for keyed lookup; service data is keyed by the binary `UUID` from
  `uuid-types` (constants build with the total `fromWords`), so
  platform case differences are unrepresentable. Malformed advertisements report
  every defect with its byte offset instead of being silently
  dropped, and the scan dispatch logs them while still delivering
  the result. UUID rendering uses the `uuid-types` package (new
  dependency, also in the cross builds). Android passes `ScanRecord.getBytes()` through
  the bridge; iOS re-encodes CoreBluetooth's parsed dictionary into
  the same AD structure format. This unblocks identifying devices
  that only advertise service data (e.g. KBeacons' 0x2080) or
  manufacturer data (iBeacon) without connecting to them.

- `Hatter.Ble` GATT operations, completing the core of issue #108 and
  unblocking the kbeacon OTA tool: `discoverBleServices`,
  `readBleCharacteristic`, `writeBleCharacteristic` (with or without
  response), `subscribeBleCharacteristic` /
  `unsubscribeBleCharacteristic` with streaming notification
  callbacks, and `requestBleMtu`.  One GATT operation may be in
  flight at a time; a second one fails immediately with
  `BleGattBusy`, and every operation completes exactly once with
  `Either BleGattError`.  New types: `BleServiceUuid`,
  `BleCharacteristicUuid`, `BleCharacteristicValue`, `BleMtu`,
  `NormalizedBleUuid`, `BleCharacteristicKey`,
  `BleDiscoveredCharacteristic`, `BleCharacteristicProperty`,
  `BleWriteMode`, `BleGattOperation`, `BleGattError`.  The UUID,
  address and value newtypes derive `IsString`, so constants can be
  written as string literals.
- `startFilteredBleScan`: scan for devices that match one of some
  filters: by service, or by the start of their service data or
  manufacturer data (issue #237). iOS can only filter by service. For
  other filters, we check the advertisements of all devices ourselves.
- The emulator BLE integration test now covers the full GATT surface
  against the virtual peripheral: discovery listing the test service,
  MTU negotiation, characteristic read, subscribe, a write echoed
  back as a notification (asserted on both ends of the radio), and a
  service-UUID-filtered scan.

- `Hatter.Ble` connection API (issue #108, first slice):
  `connectBleDevice`, `disconnectBleDevice`, and the
  `BleConnectionEvent` sum type (`BleConnectionEstablished`,
  `BleConnectionClosed`, `BleConnectionFailed`) with streaming
  connection-state callbacks.  Implemented on Android
  (`BluetoothGatt`) and iOS (`CBCentralManager`); the desktop stub
  fails connections visibly.  GATT service discovery,
  characteristic read/write/subscribe, and scan filtering remain
  open in #108.
- `BleDeviceAddress` newtype: `bsrDeviceAddress` and
  `connectBleDevice` use it instead of a bare `Text` (breaking for
  existing `BleScanResult` consumers).
- The Android emulator CI job now simulates real BLE traffic: the
  emulator boots with a netsim virtual radio and a bumble-based
  virtual peripheral (`test/android/ble_peripheral.py`) advertises
  into it.  The BLE test asserts hatter's scan callback receives the
  advertisement and that hatter code can connect to and disconnect
  from the peripheral.  See docs/ble-emulator-simulation.md.

### Changed

- We no longer render an app while it's hidden, for example in the
  background. We render as soon as the user opens it again. Actions of
  `userOnUi` still run.

- Android apps draw under the system's bars. Android 15 forces this for apps
  that target it. We keep all views clear of the bars. The bars show the
  background of the app, and boxes and lists at an edge of the screen
  continue there.

- BREAKING: Android 16 doesn't call `onBackPressed`. Use `onBack` instead of
  overriding it in a subclass of `HatterActivity`.

- Android builds use the SDK of Android 16 and target it.

- BREAKING: `HatterActivity` is an `AppCompatActivity`. An Android app
  needs a Material 3 theme such as
  `Theme.Material3.DayNight.NoActionBar`, or it crashes at start.

- BREAKING: `nix/lib.nix` needs GHC 9.14 in nixpkgs.

- BREAKING: `mkAndroidLib`, `mkIOSLib` and `mkWatchOSLib` need
  `crossDeps`, and `cross-deps.nix` and `ios-deps.nix` need `hatterSrc`.
  The build directory of the app no longer has a copy of the Hatter
  sources. An `rm -r` of those in `extraModuleCopy` fails.

- BREAKING: `mkSimulatorApp`, `mkAndroidLib` and `nix/android.nix` no
  longer take `maxNodes` and `dynamicNodePool`. An app can have any number
  of nodes.

- BREAKING: an iOS app with its own `project.yml` must link more
  frameworks and compile C++ as `gnu++20`. Include `ios/hatter.yml` to get
  the settings that Hatter needs. The Readme has an example.

- BREAKING: `FontConfig`, `WidgetStyle` and `MobileContext` no longer
  export their constructors. Start from `fontOfSize`, `defaultStyle`,
  or `defaultMobileContext` / `loggingMobileContext`, and set fields by
  record update: then a field added later breaks no app, where each
  one did before (a record built by name only warned of the missing
  field and crashed when it was used).

- Missing fields in record construction are compile errors now
  (`-Werror=missing-fields`): the default-on warning was overlooked
  during the #243 migration and surfaced as a runtime crash in the
  test suite, and the same flag immediately caught three long-standing
  incomplete `UserState` constructions in the tests. A missing field
  is always a latent runtime crash, so the build refuses it outright.

- On Android, a `Row` has its children at the top, as on the other
  platforms. Before, it moved texts down to the same baseline.

- BREAKING: `Hatter.UIBridge`'s `PropId` is two types, `StrProp` for
  `setStrProp` and `NumProp` for `setNumProp`, as their codes overlap:
  a number given a text property's ID set another property. `code` gets
  the number of each constructor. It replaces `nodeTypeToInt`,
  `propIdToInt` and `eventTypeToInt`.

- Hatter only logs the changes to views if you ask for it before the app
  starts. On Android, `adb shell setprop log.tag.UIBridge D` does that. The
  other platforms look for `HATTER_LOG_CHANGES` in the environment. On
  Android, the log only has the length of texts because the system keeps it.

- BREAKING: the permission, secure storage, dialog, bottom sheet, auth
  session, sign-in, camera and HTTP states are `Requests` from
  `Hatter.Requests`. They had their own maps, counters and context
  pointers. `AppContext` has one `acUserState` for all of them.

- BREAKING: `RenderedNode` in `Hatter.Render` is a record for a native
  view. Before, it had one constructor for each kind of widget. `unwrap`
  in `Hatter.Node` replaces `normalizeAnimated` and
  `wrapLayoutItemAnimated`.

- BREAKING: functions of the platform have types for their arguments:
  `CallAudioConfig` for `startCallAudio`, `CameraSource` for
  `startCallCamera`, `Shrink` for `shrinkPicture`, `MimeType` for files,
  and `PushApp` and `PushToken` for pushes.

- BREAKING: `newAppContext`, `currentWidget`, `haskellRenderUI` and the
  other functions for platforms are in `Hatter.Entry`.

- The app renders again after the answer to a dialog, a bottom sheet, a
  permission, a sign-in, an HTTP request, secure storage or the camera,
  and after all buttons of a call. Apps no longer have to call
  `userRequestRedraw` for these. `maView` must not send such requests,
  because every answer calls it again.

- An outer `Styled` no longer overwrites the last keyframe of an
  animation.

- BREAKING: `AppContext` has the fields `acView` and `acError` in place of
  `acViewFunction` and `acDismissRef`.

- On Android, an aligned text in a `Row` no longer takes the whole row.

- BREAKING: an animation frame sets the style between two keyframes,
  `lerpStyle`, as rendering sets a style, so every field animates, also
  weight, maximum width and alignment, and a field only one keyframe
  has changes halfway. `Hatter.Animation` no longer exports
  `interpolateStyle`, `interpolateDouble` or `setCorners`.

- BREAKING: text color moved from `WidgetStyle` into the text-bearing
  configs (`tcTextColor` / `bcTextColor` / `tiTextColor`, next to the
  font override), following the `tcFontConfig` precedent. A text
  color can no longer be attached to a container node, where it
  silently changed nothing (#242); the new `coloredText` smart
  constructor covers the common case. Keyframe animation of text
  color went with the field (nothing used it; animate the background
  color instead).

### Fixed

- If the user went back and opened an app again at once, it could believe
  that it was hidden. Android 8 to 11 can stop the old activity after the
  new one has started. We ignore that now.

- A view stays when a widget such as `Tappable` comes around its widget,
  or when a `Styled` or an `Animated` comes or goes. Before, we created
  another view, so a text field lost the cursor and the keyboard.

- On iOS, a map shows the place that the app asks for. Before, it ignored the
  latitude and the longitude.

- We stop an animation when the view is gone.

- On Android, the log has our messages about unknown IDs and codes. Before,
  we wrote them to stderr, which Android drops.

- If two children of a container had the same key, one of them stayed on
  the screen after both were gone. Children without a key use their
  position as key.

- On watchOS, apps hear that HTTP, the camera, location and Bluetooth
  aren't available. Before, they got the answers of our tests, such as a
  successful request.

- Text goes to and comes from the platforms in UTF-8, whatever the
  locale: in the C locale, showing an emoji threw "cannot encode
  character" and typed ones came in as replacement characters. Paths
  go in the file system's encoding.

- A background colour dropped from a widget's style brings back the
  default background. It was transparent before, which hid buttons
  drawn by the platform.

## Version 0.3.0 2026.04.19

### Breaking changes

- `Column` and `Row` constructors now take `LayoutSettings` instead of
  `[Widget]`.  Use the `column`, `row`, `scrollColumn`, `scrollRow`
  smart constructors for the old behaviour.
- `ScrollView` constructor removed.  Scrolling is now a property of
  `Column`/`Row` via the `lsScrollable` field in `LayoutSettings`,
  or use `scrollColumn`/`scrollRow`.
- Container children are now wrapped in `LayoutItem` (with optional
  `WidgetKey`) for key-based diffing.
- `Easing`-based tween animations replaced with CSS-like keyframe
  animations.  Use `linearAnimation`, `easeIn`, `easeOut`,
  `easeInOut`, `andThen`, and `lerpStyle` for the new API.
- Removed configurable `soName` from `mkAndroidLib`.

### Added

- `Hatter.Widget.Stack` — z-order overlay container (maps to
  FrameLayout on Android, UIView overlay on iOS, ZStack on watchOS).
  Includes `wsTouchPassthrough` style field for controlling touch
  interception on overlay layers.
- Smart constructors: `column`, `row`, `scrollColumn`, `scrollRow`,
  `stack`, `item`, `keyedItem`.
- `LayoutSettings`, `LayoutItem`, `WidgetKey` types for keyed
  container children with key-based child matching in `diffContainer`.
- Keyframe animation API: `linearAnimation`, `easeIn`, `easeOut`,
  `easeInOut`, `andThen`, `lerpStyle` for composable CSS-like
  animation sequences.
- `requestRedraw` API (`Hatter.Render`) for triggering UI re-renders
  from background threads.  Uses C pthread timer on Android
  (non-threaded RTS safe) and platform-native dispatch elsewhere.
- `tiAutoFocus` field on `TextInputConfig` — auto-focus on render
  (deferred on Android via `View.post` for attachment safety).
- `Hatter.DeviceInfo` — query device model, OS version, and screen
  dimensions on all platforms.
- Re-render UI automatically after `TextInput` value changes.
- `hatter_hs_init` with `RtsConfig` for reliable RTS initialisation
  on iOS/watchOS (fixes `hs_init` hang).
- RTS heap limit (`-xr`) on iOS/watchOS real devices to avoid 1TB
  `mmap` rejection.
- Build hatter as a normal cross-compiled Haskell package via
  `collect-deps.nix` / `cross-deps.nix`.
- Share pre-compiled hatter objects across all Android ABI builds.
- `-split-sections` + `--gc-sections` for smaller Android `.so` files.
- Node ID reclamation via free stack on all platforms.

### Fixed

- First-render animation bug: tweens now register from zero origin
  on initial render, not only on re-render.
- Animated widget toggle-back bug: animation config preserved when
  toggling an `Animated` wrapper off then back on.
- Key-based child diffing prevents cascading native view destruction
  when inserting/removing children mid-list.
- Index-based default keys replace content-based `inferKey`, avoiding
  hash collisions for identical widgets.
- `Styled` wrapper now reapplies style when the child widget changes
  type (e.g. `Text` to `Button`).
- Android `destroy_node` detaches view from parent before freeing JNI
  refs (fixes orphaned native views).
- ScrollView SIGABRT on Android when mixing `TextInput` with other
  widgets — children now wrapped in inner `LinearLayout`.
- Android `TextWatcher` re-entry crash prevented by guarding against
  redundant `setText` calls.
- In-place diff for `Text`/`Button` widgets preserves native IME
  connection on Android.
- armv7a OOM from duplicated `registerForeignExports` `.init_array`
  entries.
- iOS/watchOS cross-build: drop `deriving stock` on `WidgetKey`.
- iOS `hs_init` hang resolved via `hatter_hs_init` with explicit
  `RtsConfig` and null-terminated argv.
- Swift type inference errors on Xcode 16.4.
- `os_log` `CVarArg` conformance on iOS — use `String(describing:)`
  for pointer values.
- GNU `libffi` built from source for static iOS/watchOS bundling.

## Version 0.2.0

### Breaking changes

- Platform-specific types are no longer re-exported from `Hatter`.
  Import them from their own modules instead:
  `Hatter.Permission`, `Hatter.SecureStorage`, `Hatter.Ble`,
  `Hatter.Dialog`, `Hatter.Location`, `Hatter.AuthSession`,
  `Hatter.Camera`, `Hatter.BottomSheet`, `Hatter.Http`,
  `Hatter.NetworkStatus`, `Hatter.Locale`, `Hatter.I18n`,
  `Hatter.FilesDir`.
- `AppContext`, `derefAppContext`, `freeAppContext`, and `newAppContext`
  moved to `Hatter.AppContext` (no longer re-exported from `Hatter`).
- `newMobileContext` and `freeMobileContext` are no longer re-exported
  from `Hatter` (available from `Hatter.Lifecycle`).
- FFI dispatch functions (`haskellOnPermissionResult`,
  `haskellOnBleScanResult`, etc.) are no longer in the Haskell export
  list.  They remain available as C symbols via `foreign export ccall`.
- Removed `haskellGreet` (dead hello-world smoke test, unused by any
  app code).

### Added

- `Hatter.PlatformSignIn` — native platform sign-in (Sign in with Apple
  on iOS/watchOS, Google identity via AccountManager on Android/Wear OS).
- `Hatter` module now has a haddock header with overview, usage example,
  and a directory of platform subsystem modules.
- Export list organised under haddock section headers: App setup, Widget,
  Actions, Animation, Lifecycle, Error handling, Internal.
- Full `Hatter.Widget` re-exports in the main module: `WidgetStyle`,
  `defaultStyle`, `Color`, `colorFromText`, `colorToHex`, `ImageConfig`,
  `ImageSource`, `ResourceName`, `ScaleType`, `TextAlignment`,
  `TextInputConfig`, `InputType`, `WebViewConfig`, `MapViewConfig`,
  `button`, `text`.

## Version 0.1.0

Initial release of hatter (renamed from haskell-mobile).
