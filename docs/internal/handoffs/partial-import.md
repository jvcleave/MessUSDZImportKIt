# Codex Handoff: Explicit partial USDZ import

- Updated: 2026-10-14 (America/New_York)
- Owning repository: `/Users/jvcleave/Documents/WORK_IN_PROGRESS/GITHUB/PRIVATE/MessUSDZImportKit`
- Branch and HEAD: main; resolve the implementation commit with `git rev-parse HEAD`

## Objective

Import supported pieces of USDZ files and report unresolved or skipped content explicitly.

## Definition of Done

Results distinguish complete and partial imports, preserve double-sided flags, retain geometry with unresolved materials, skip unsupported geometry with typed path-specific issues, and fail when nothing usable remains. The example and CLI show completeness/issues. Focused mixed-content tests, the six-file corpus and signed example archive pass relevant checks.

## Current Bounded Milestone

Completed: partial import in the standalone package and example. Stop here; no MessScene integration.

## Non-Goals

Pose baking, skeletal animation, approximate/default materials, rendering previews, Sketchfab and binary releases.

## Repository State

The user authorized committing the package/example implementation and pushing `main` on 2026-10-14. The commit includes both completed milestones. Native XCFrameworks remain ignored generated artifacts; README setup commands rebuild them from pinned sources. Existing native build output is reusable.

## Decisions and Constraints to Preserve

- User explicitly authorized partial import. Never silently omit or substitute content.
- A successfully preserved double-sided flag is supported data, not an import error.
- Geometry may reference an unresolved authored material; consumers must resolve it before rendering.
- Skinned geometry needs a baked pose or explicit skip; do not return unposed meshes as successful imports.
- Fatal file/stage corruption and global resource budgets still fail. No usable mesh geometry also fails, retaining issue diagnostics.
- Use existing Apple Development signing and `Scripts/archive-example.sh`; keep hardened runtime/library validation enabled.

## Relevant Files

- `Sources/MessUSDZImportKit/USDStageReader.swift` — authored validation and import plan.
- `Sources/MessUSDZImportKit/USDGeometryExtractor.swift` — isolated Model I/O traversal.
- `Sources/MessUSDZImportKit/USDZImporter.swift`, `USDZImportTypes.swift` — result and issues.
- `Examples/USDZImportExample/`, `Sources/USDZInspect/` — consumer presentation.

## Verification

- `swift test --scratch-path .../MessUSDZImportKit/swiftpm`: five focused tests pass. The existing strict unsupported fixture/check was replaced with mixed-content and zero-usable-geometry checks.
- Retained distinct risks: normalized source units/axis/material values, partial geometry with double-sided flags and unresolved clearcoat/corrupt textures, skinned/invalid meshes excluded from bounds, sampled transform animation reported, surviving hierarchy, no-geometry issue retention, corrupt archive and cancellation. No per-corpus fixture or redundant coverage added.
- Final corpus: telephone models complete (8/26 mesh parts); Angelica partial (5 mesh parts, 5 unresolved specular materials); Beetle partial (23 mesh parts, fully retained materials/textures, 4 sampled-transform warnings); robot/biplane fail with no usable geometry (12/15 skinned meshes skipped). See `docs/COMPATIBILITY.md`.
- `Scripts/archive-example.sh` with existing Apple Development identity/team: universal signed Release archive passed and `verify-app-bundle.py` passed. Native binaries unchanged.
- SwiftFormat lint and authored whitespace review passed. Scripts parse successfully.
- Authorized implementation checkpoint committed on `main` on 2026-10-14; resolve its current hash with `git rev-parse HEAD`. No implementation changes were made during the commit sweep; existing passing tests/archive results remain applicable.
- Launched the updated signed example with Angelica for user review. Automated native UI inspection remains unavailable through the disconnected Xcode connector.

## Remaining Issues

Partial result/issue contracts, core recovery paths, UI/CLI issue presentation and documentation are complete. Skinned meshes still require pose baking; no substitute material is returned for unresolved materials. MessScene has not been moved onto this package.

## Next Exact Action

Await the next user milestone. If expanding skeleton support, decide pose baking versus skinning before changing extraction. For MessScene integration, inspect its current importer and dirty tree first. Do not rerun passing checks without a relevant change.
