# Codex Handoff: Native USDZ import and example

- Updated: 2026-10-14 (America/New_York)
- Owning repository: `/Users/jvcleave/Documents/WORK_IN_PROGRESS/GITHUB/PRIVATE/MessUSDZImportKit`
- Branch and HEAD: main; see the subsequent partial-import handoff and `git log`

## Objective

Build a reusable macOS USDZ importer using bundled native OpenUSD and a sandboxed example app showing import success and errors.

## Definition of Done

The package imports a representative local USDZ into package-owned Sendable values; malformed/unsupported content reports typed errors. The example opens local files, shows progress and result/error state. Its Release build carries all native dependencies and schema resources and does not invoke system USD tools.

## Current Bounded Milestone

Completed: native import package and local-file example. Stop here; MessScene consumer integration is a subsequent milestone.

## Non-Goals

Sketchfab, rendering previews, animated/skeletal USD, MessScene integration, commits, pushes, tags, App Store submission.

## Repository State

Cloned the user's empty private GitHub repository `jvcleave/MessUSDZImportKIt`. Original MessScene working tree contains unrelated edits and will be preserved.

## Decisions and Constraints to Preserve

- User selected native library, not a subprocess helper.
- Build a pinned OpenUSD from source; include dependent native code, schemas and license notices.
- Keep import CPU values independent of MessScene, Metal and UI. Preserve existing static import subset where practical.
- Centralized build output under `$MESS_BUILD_CACHE_ROOT` or `$HOME/Library/Developer/Xcode/DerivedData/MESS-LocalBuilds/MessUSDZImportKit`.
- Do not commit or push without authorization.
- `TextEngineTool` was the signing reference; its archive and runtime-bundle verification scripts match the older `MSDFTextEngineTool` versions. Reuse `SIGN_IDENTITY` and `DEVELOPMENT_TEAM` with `Scripts/archive-example.sh`. Keep library validation enabled.

## Relevant Files

- Existing source: `/Users/jvcleave/Documents/WORK_IN_PROGRESS/MAC_APPS/MESS/MessSceneApp/MessSceneApp/Packages/MessSceneKit/Sources/MessSceneMetal/Models/`.
- `Sources/MessUSDZImportKit/USDZImporter.swift` — public import operation.
- `Native/Bridge/MessUSDNative.cpp` — native OpenUSD boundary.
- `Scripts/build-native.py`, `Scripts/package-native.py` — native generation.
- `Examples/USDZImportExample/` — app and generated Xcode project.
- `docs/COMPATIBILITY.md` — six-file corpus outcomes.

## Verification

- Native frameworks built for arm64 and x86_64. Dependency inspection shows bundled oneTBB and public macOS system libraries only.
- Four focused package tests pass: nondefault units/up-axis and material extraction, unsupported-content stage/reason, corrupt archive and cancellation.
- Supplied six-file corpus: Beetle imports with 23 meshes, 4 materials and 20 textures. Other files report specular material workflow, double-sided geometry, skeletal content or clearcoat; see `docs/COMPATIBILITY.md`.
- Universal Release archive built and verified with Apple Development signing for the app and both frameworks. Hardened runtime, matching team IDs, sandbox entitlements, architectures, schema/license resources and dependency paths pass `Scripts/verify-app-bundle.py`.
- Example launched successfully and remained running. An initial ad-hoc archive failed hardened-runtime library validation; using matching-team development signing fixed launch without disabling library validation.
- Xcode connector disconnected, so automated UI inspection was unavailable. No App Store distribution export or submission was performed.
- Reviewed retained tests for distinct risks; no per-corpus-asset or redundant coverage added.

## Remaining Issues

Native package, typed import results/errors, pinned build scripts, schema/license resources, four focused tests, CLI inspector and sandboxed SwiftUI example are implemented. Corpus supplied by user: `/Users/jvcleave/Documents/WORK_IN_PROGRESS/MISC/USDZ`. Local binaries are generated and ignored; a fresh checkout requires the README setup commands.

## Subsequent Milestone

Explicit partial import was completed afterward; current behavior and verification are recorded in `docs/internal/handoffs/partial-import.md`.

## Next Exact Action

Await the user's next milestone. For MessScene integration, first inspect its current importer and working tree; for binary publishing, obtain explicit release authorization. Do not redo native builds or passing checks without a relevant change.
