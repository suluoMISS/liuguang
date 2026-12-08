# backdrop

`backdrop` shows frames on the desktop background layer. Any program that renders frames can use it.

- A build script gets the module with `b.dependency("zui_kit", options).module("backdrop")`. The module is not a part of `zui_kit` (`src/root.zig`), because it links other system libraries.
- `src/backdrop/build.zig` `module` selects the root file from the target: `root.zig` (Wayland), `macos.zig` or `windows.zig`.
- The names of the window classes are `ZuiBackdrop` on macOS and on Windows.

## Wayland

On Linux `backdrop` uses the Wayland background layer (wlr layer-shell, layer `background`).

- `Surface.open(allocator, namespace, shown)` connects to the compositor, binds `wl_compositor` v4, `zwlr_layer_shell_v1`, `zwp_linux_dmabuf_v1` v3 and the first `wl_output`, and makes one background surface anchored to all four edges. The caller supplies `namespace`, the name of the layer surface. `open` returns when the first configure arrives.
- `Surface.import(image)` makes a `wl_buffer` from a dmabuf image (format, modifier, planes). The caller keeps the buffer and calls `Buffer.destroy` when its own image ends. `released(context)` runs when the compositor releases the buffer.
- `Surface.show(buffer)` attaches, damages and commits the buffer, and asks for a `wl_surface.frame` callback. When the compositor sends frame done, `shown` runs. The caller renders the next frame only after `shown`, so a covered or hidden background renders no frames. The buffer scale is the output scale when the buffer width is the surface width times that scale.
- `Surface.fd()` and `Surface.dispatch()` let the caller run the Wayland events in its own loop. `resized` is true after a configure with a new size; the caller clears it. `dispatch` returns false when the connection fails or the compositor closes the layer.
- `Surface.close()` destroys all objects and disconnects.

The compositor must offer `zwlr_layer_shell_v1` and `zwp_linux_dmabuf_v1` v3 or later. If not, `open` returns `error.NoLayerShell` or `error.NoDmabuf`. `open` returns `error.NoDisplay` when no compositor accepts the connection, `error.NoCompositor` when `wl_compositor` is absent, and `error.Protocol` for other protocol failures.

The build reads the protocol files with `pkg-config` (`wlr-protocols`, `wayland-protocols`) and makes the bindings with `wayland-scanner`. When `pkg-config` does not find a protocol directory, `module` returns the module without the import `wayland`.

## macOS

On macOS `@import("backdrop")` is `src/backdrop/macos.zig`. It uses the Objective-C runtime helper `objc` (`src/platform/objc.zig`). The caller hosts a native view; there is no frame import.

- `Surface.open(allocator, sink)` makes one borderless window with the frame of the first screen (`NSScreen.screens[0]`). The window level is `CGWindowLevelForKey(kCGDesktopWindowLevelKey)`, kept in `level`. The window is on all spaces, stationary in Mission Control and out of the window cycle. It ignores the mouse, does not hide with "Hide Others", has no shadow and is transparent. The process becomes an accessory application (no Dock icon). `open` returns `error.NoScreen` when no screen is available, for example without a window server session, and `error.Unavailable` when AppKit or CoreGraphics does not load.
- `width` and `height` are the size in points, `scale` is the backing scale factor.
- `Surface.host(view)` makes `view` (an `NSView`, for example a `WKWebView`) the content view. The view fills the window and follows its size.
- The caller runs the AppKit event loop on the main thread (`[NSApp run]` or its own event pump). `sink` gets `.resized` after a change of size or scale, and `.lost` when a screen change leaves no screen. On a screen change the window takes the frame of the new first screen.
- WebKit paces its own frames, so there is no `import`, `show` or `shown` on macOS.
- `Surface.close()` removes the screen observer, closes the window and frees the surface.
- Check: `zig build check-macos` at the kit root builds the program `backdrop-macos-check` from `src/backdrop/macos_check.zig`. The program runs on macOS. Exit 0: all checks pass in a window server session. Exit 1: a check fails. Exit 2: CoreGraphics does not load. Exit 3 with `open=NoScreen`: no window server session. Exit 4: `open` fails for a different reason.

## Windows

`module` uses `src/backdrop/windows.zig` when the target is Windows. It gives a native window on the desktop layer, behind the desktop icons and under every normal window. A caller can make a WebView2 controller a child of this window.

- `Surface.open(allocator, events)` finds the Explorer window `Progman` and sends it message `0x052C` (`wParam` `0xD`, `lParam` `1`). Explorer then makes the wallpaper `WorkerW` window. Explorer can make it after the message returns (Windows 11 24H2 and later). `open` then waits at most 3 s: a WinEvent hook on the Explorer process wakes the wait for each new window, and `open` dispatches the messages of the thread while it waits. A `WM_QUIT` in this time stays in the queue and `open` returns `error.Unavailable`. `open` uses one of two layouts:
  - Raised layout (Windows 11 24H2 and later): `SHELLDLL_DefView` and `WorkerW` are children of `Progman`. The surface window is a child of `Progman`, directly below `SHELLDLL_DefView` and above `WorkerW`.
  - Classic layout (Windows 10, Windows 11 before 24H2): a top-level `WorkerW` holds `SHELLDLL_DefView`. The surface window is a child of the next top-level `WorkerW`.
- The surface window is a layered window with full alpha, because `Progman` has no redirection surface in the raised layout. It fills the client area of its parent, which covers all monitors. `size` gives the width and height in pixels and the scale (window DPI / 96). `hwnd` is the window handle.
- `open` returns `error.NoShell` when no `Progman` window exists (for example Wine, or a shell that is not Explorer). It returns `error.NoDesktopLayer` when Explorer has no wallpaper `WorkerW` after 3 s.
- The caller calls `open` on the thread that runs the message loop, before it starts WebView2. The process is per-monitor-v2 DPI aware before `open`. The program manifest declares Windows 8 or later, because a layered child window needs it.
- `events.resized(context, size)` runs when the size or the scale changes. A size change comes from a WinEvent hook on the location changes of the parent, limited to the Explorer process. The hook is not limited to one Explorer thread: Wine refuses an out-of-context hook on one thread of another process (`set_hook` gives `STATUS_INVALID_PARAMETER`), and `open` then fails with `error.Unavailable`. A scale change comes from `WM_DPICHANGED`, `WM_DPICHANGED_AFTERPARENT` or `WM_DISPLAYCHANGE`. The surface window already has the new size. The events arrive while the caller dispatches messages.
- A hidden top-level window of the surface receives `TaskbarCreated`, which Explorer sends to all top-level windows when it starts again. When the surface window is destroyed by something other than `close` (for example Explorer stops), the surface tries to attach again at once. When `Progman` does not exist, it waits for `TaskbarCreated` and tries again. It attaches in the same way as `open`.
- `events.replaced(context)` runs after the surface attached again. `hwnd` is then a new window and `size` is its size. The old window and all its children (the WebView2 controller window) are gone. The caller closes its old WebView2 controller and makes a new controller as a child of the new `hwnd` with the bounds `{0, 0, size.width, size.height}`.
- `events.lost(context)` runs when attaching again fails for a reason other than a missing `Progman`. The caller stops. The caller can call `close` from `lost` and from `replaced`.
- `Surface.close()` removes the hook and both windows.
- Check: `zig build check-windows` at the kit root compiles the tests in `src/backdrop/windows_check.zig` (`backdrop-windows-check`). The tests make their own `Progman` and `WorkerW` windows and examine the two layouts, the wait, the size change, `close` and the attach after an Explorer restart.
