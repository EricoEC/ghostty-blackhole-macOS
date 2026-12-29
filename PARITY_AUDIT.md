# Windows parity audit

## Ported
- Geodesic black-hole shader and runtime preset builder
- Desktop capture, self-exclusion, full-screen always-on-top click-through renderer
- Normal, continuous consumption, random emergence, bloom, formula stream
- Movement, mouse following/inertia, ripple process, frame limiting
- Idle trigger, whitelist/media/force-blocklist configuration, multi-display targets
- Menu-bar control, auto-start, emergency `⌘⇧Esc`, ScreenCaptureKit permission flow

## macOS-specific differences
- ScreenCaptureKit requires Screen Recording permission; Windows WGC does not.
- OpenGL 4.1 is used because this project targets macOS; capture is IOSurface-backed.
- Windows-only Qt/Win32 shell, EXE picker, Windows media APIs and Windows updater are not copied.
- macOS uses a menu-bar-only app (`LSUIElement`), with the settings panel shown on demand.

## Known verification
Run `./build_macos.sh --install`, then `./package_dmg.sh`. Verify with `file build_mac/BlackHole.app/Contents/MacOS/*` and test each effect on a second display if available.
