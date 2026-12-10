# Krypton

Native Objective-C++ (`arm64-apple-ios14.4`) overhaul dylib and IPA packaging toolchain targeting Alight Motion `6.2.60` (build `869`, `LC_UUID: 83B26E67-DEFE-3DDB-9F91-482E576A3570`).

## Architecture (`tweak/src/`)

- **`KryptonConfig`** — Build provenance verification (`_dyld_get_image_header(0)`), safe Objective-C method swizzling (`KRSwizzleInstanceMethod`), `NSUserDefaults`-backed `KryptonSettings`, live `KryptonTelemetry` (rolling FPS, compositor frame time in ms, `phys_footprint` MB), and active view-controller lookup.
- **`KryptonEnginePerf`** — 120Hz ProMotion `CADisplayLink` promotion, `AMCompositor` Metal zero-copy `IOSurface`/`kCVPixelBufferMetalCompatibilityKey` attributes + `@autoreleasepool` frame drain + `mach_continuous_time()` telemetry, `CAMetalLayer` triple buffering, memory-pressure cache trimming, and `TimelineView` scroll hygiene.
- **`KryptonThemeAndUI`** — Pro Dark Studio theme across verified `AlightMotion` view controllers, collapsible **Krypton Pro Studio Bar + Telemetry Pill** in `ProjectEditVC` wired to real native selectors (`onTapUndo:`, `onTapRedo:`, `onTapPlay:`, `onTapMovePrev:`, `onTapMoveNext:`, `onTapZoomOut:`, `onTapZoomIn:`, `onTapAddKey:`, `onTapCurve:`), plus `KryptonSettingsVC` and `KryptonControlAuditor` (`Documents/KryptonAudit.json`).
- **`KryptonMacOSCompat`** — `AppDelegate` `pressesBegan:withEvent:` desktop keyboard shortcuts (`Space`, `Cmd+Z`, `Cmd+Shift+Z`, `Left`/`Right`, `=`/`-`, `K`, `Cmd+Shift+K`), trackpad/mouse scroll-wheel timeline zoom, and `UIPointerInteraction`.

## Building & Signing via GitHub Actions

`.github/workflows/build-krypton.yml` builds `tweak/build/KryptonOverhaul.dylib` on `macos-latest` using Xcode's iOS SDK (`clang++ -arch arm64 -miphoneos-version-min=14.4 -std=c++20`).

- Without signing secrets, CI signs `KryptonOverhaul.dylib` ad-hoc (`codesign --force --sign -`).
- To sign with an Apple certificate in CI, add repository secrets `APPLE_P12_BASE64`, `APPLE_P12_PASSWORD`, and `APPLE_SIGN_IDENTITY`.

## Repackaging an IPA with a Distinct Bundle Identifier

```powershell
python tools/repack_ipa.py `
  "C:\path\to\AlightMotion.app" `
  --dylib dist/dylib/KryptonOverhaul.dylib `
  --bundle-id com.krypton.alightmotion `
  --display-name "Krypton Motion" `
  --output dist/KryptonMotion_6.2.60_com.krypton.alightmotion.ipa
```

Then sign the output `.ipa` with Sideloadly, AltStore, SideStore, or `codesign` using your own provisioning profile.
