# MessUSDZImportKit

- Prefer small, focused Swift files over large monolithic files.
- When implementing a new feature, plan the file structure before writing the
  implementation.
- This standalone package owns local USDZ extraction into CPU values. Geometry extraction defaults to a static pose. It must not depend on MessScene, MESS, SwiftUI or Metal.
- Native USD composition uses the bundled OpenUSD bridge. Do not invoke system USD tools or load their private libraries.
- Model I/O objects stay inside the geometry worker. Public import results are immutable Sendable values.
- The host owns file staging and security-scoped access; explicit import reads use USDZFileAccess.
- Partial imports must report every skipped piece or unresolved feature with a typed issue and source path. Never silently omit or substitute geometry/materials. Fail when no usable geometry remains; preserve issue diagnostics on failure.
- The example owns UI, temporary files, sandbox entitlements and app signing.
- Native binaries and schema resources are generated with Scripts/fetch-native-sources.py, build-native.py and package-native.py. Keep versions/checksums pinned and include dependency licenses.
- Track the arm64 XCFrameworks in Native/Artifacts so an authenticated checkout builds without native setup. Rebuild matching binaries when bridge sources/headers change; verify them with Scripts/verify-native-artifacts.py before publishing.
- Keep compiler output under MESS_BUILD_CACHE_ROOT or ~/Library/Developer/Xcode/DerivedData/MESS-LocalBuilds/MessUSDZImportKit; pass --scratch-path to SwiftPM.
- Use focused package tests and one example-app macOS build. No unrelated repository builds or changes.
- Commits, pushes, binary releases and App Store submissions require user authorization.
