# Hatter on desktops with Qt Quick

`desktop/` runs Hatter apps on Linux, macOS and Windows. The desktop is one more
platform, like Android, the browser and the terminal. The code of an app is the
same on all of them.

## Why Qt Quick

- The widgets of Hatter are a phone UI: rounded boxes, pills, round pictures,
  transparent colours and overlapping stacks. Qt Quick draws all of that. Qt
  Widgets would need style sheets and painting code for most of it.
- We get one toolkit for all three systems, with input methods, accessibility,
  high-DPI screens and dark mode.
- Qt Quick draws on the GPU. We need that for long lists and video.

We considered these alternatives:

- GTK 4. It has a C API, but it's weak on macOS and Windows.
- SDL or Skia. We would have to write text input, input methods, the clipboard
  and accessibility ourselves.
- A webview. The browser platform in `browser/` already does that.

QML is only the glue. The text and input items of Qt Quick are only public
through QML, so we make each widget from a small QML component. We never write
the UI of an app in QML.

## Layout

Hatter calls the host to create a node, set a property, add a child and so on
(`UIBridgeCallbacks`). The host has a `QQuickItem` for each node
(`desktop/host/node.cpp`).

We measure and place the children of a node with the rules of Android (measure
specs, weights that share the space that is left, stacks over each other). iOS
uses the same code (`include/HatterLayout.h`).

We don't use Qt Quick Layouts:

- They have nothing like a stack (`FrameLayout` on Android).
- We need a wrapper for the padding and background of each node anyway.
- They share space by size hints, but Android measures the children in turn.

We draw a lazy column with a `ListView` (`qml/HatterList.qml`, `rows.cpp`). It
asks the app for the rows on the screen and reuses them later. After a render,
we look for the last item on the screen that still exists. This way, the list
doesn't move if the app adds or removes items before it. With `lcAtEnd`, the
list stays at the end.

## Threads

The GUI thread owns the UI, like on Android.

- Taps, text changes and renders call Haskell on the GUI thread. Haskell then
  changes the nodes on the same thread, so we don't need a queue.
- If another Haskell thread asks for a render, the redraw bridge posts it to the
  GUI thread.
- The other bridges also answer on the GUI thread. We play and record the sound
  of calls on a separate thread.

## Process and build

- The host is a C++ library, `libhatter-qt-host`. We build it with CMake and Qt
  6.7 or later. It doesn't link against the app. The app passes the entry points
  of Hatter to it (`HatterQtApp` in `hatter_qt.h`).
- The program is the Haskell executable of the app. It uses the package
  `hatter-desktop`, which has a C `main` (`desktop/cbits/qt_main.c`). That
  starts the Haskell runtime, the app and the event loop of Qt. The app's `Main`
  is the same as on Android, so our demo apps run without changes.
- Apps call `Hatter.Desktop.setResources` to show icons. We read these from
  Android vector drawables.
- We compile the QML ahead of time (`qt_add_qml_module`). Otherwise, Qt keeps a
  cache of compiled QML that goes by the time of the files. Nix gives all files
  the same time, so Qt would use old QML.
- On Windows, the host is a DLL. The program only calls it in C, because Qt and
  GHC have different C++ runtimes there.
- If there is no GL driver, we draw with the software renderer of Qt Quick. This
  happens for programs from Nix on other Linux systems.

| | Linux | macOS | Windows |
|---|---|---|---|
| GHC 9.14.1 | Nix | Nix or ghcup | ghcup |
| Qt | Nix | Nix or Qt 6.10 | Qt 6.10, built with LLVM-MinGW |
| Package | none yet | app bundle, with `macdeployqt` | folder, with `windeployqt` |

The jobs in `.github/workflows/ci.yaml` show how to make the packages.

## Bridges

| Bridge | Desktop |
|---|---|
| UI | Qt Quick items in the Material style |
| Dark mode, 24-hour clock, clipboard | `QStyleHints`, `QLocale`, `QClipboard` |
| Back | Escape or the back button of the mouse, if no popup is open |
| Files | `QFileDialog` to pick and save, `QDesktopServices` to open |
| Taking a picture | Popup with the camera |
| Redraw | Render on the GUI thread, posted from any thread |
| Animation | Timer on the GUI thread, at the refresh rate of the screen |
| Dialog, BottomSheet | Material popups, with the order of the buttons on Android |
| Notification | `org.freedesktop.Notifications` on Linux, the notification centre on macOS (only from an app bundle), toasts on Windows |
| FilesDir | `QStandardPaths::AppDataLocation` |
| DatabaseKey | File that only the user can read, not yet the keychain of the system |
| DeviceInfo | `QSysInfo`, the first size of the window, and the name of the GL driver |
| Picture | `QImage` |
| Http | `QNetworkAccessManager`, with a timeout of 30 seconds as on Android |
| CallAudio | `QAudioSource` and `QAudioSink`, on the default devices |
| CallVideo | `QCamera` and `QVideoSink`, at about 640 by 480 |
| Permission | Camera, microphone and storage are granted, all others are denied |
| Location, Bluetooth, sign-in and others | None, so `cbits/absent.c` tells the app |
