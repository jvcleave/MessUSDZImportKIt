# Double the USDZ skinning point cap

- Updated on 2026-11-16 (America/New_York)
- Owning repository `MessUSDZImportKit`
- Branch `main` at `dfd0042`

## Objective

Raise the native pose-baking admission limit to 200,000 authored points per skinned mesh.

## Definition of Done

The source and tracked arm64 bridge agree, artifact verification passes, and the Creator export with a 106,732-point skinned mesh clears native pose preparation. Run the focused skeletal import tests and the macOS example build.

## Current Bounded Milestone

Complete. The local package contains the raised limit and rebuilt arm64 bridge.

## Repository State

The package working tree was clean at startup. The source guard and README now specify 200,000 points. The pinned arm64 native build finished and the tracked bridge and its manifest hashes were updated. The generated oneTBB library uses the same revision and install name as the existing tracked runtime, so the tracked runtime was reused.

## Decisions and Constraints to Preserve

- The request refers to the OpenUSD pose-baker check. Swift evaluates its own limits on extracted geometry.
- Keep the generated framework and `Native/versions.json` synchronized with the bridge source. The package uses the tracked framework at runtime.

## Relevant Files

- `Native/Bridge/MessUSDNative.cpp` contains the guard in `bakePose`.
- `Scripts/fetch-native-sources.py`, `Scripts/build-native.py`, and `Scripts/package-native.py` produce the framework from the pinned sources.
- `~/Documents/MessCharacterCreator/EXPORTS/DBD399EF-F014-451C-B42B-2CE1D9A3B58E/usdz/6762D66A-82F6-4C7C-8791-4066E048F68D/model.usdz` reproduces the original failure.

## Verification

- The original OpenUSD bridge returned the reported capacity error on the Creator export with MessScene's 512 MiB stage and geometry budgets.
- `Scripts/build-native.py --arch arm64 --jobs 8` completed. Packaging and `Scripts/verify-native-artifacts.py` passed with the rebuilt bridge.
- The three focused tests for first-pose baking, authored skeletal motion, and cancellation passed. The `USDZImportExample` arm64 Debug build passed.
- The probe imported the original Creator export with MessScene's `.maps` limits, textures, and skeletal animation. It retained the 106,732-vertex bikini, 14 mesh parts, 14 images, and one skeletal rig with zero import issues.
- The example app embeds the rebuilt bridge, confirmed by its Mach-O UUID.

## Remaining Issues

None.

## Next Exact Action

Use the updated package in the next MessScene macOS build. The verification and native build logs are under `MessUSDZImportKit/native` in the centralized build cache.
