#ifndef MESS_USD_NATIVE_H
#define MESS_USD_NATIVE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t *data;
    size_t size;
    char *error;
    char *bakedMeshPaths;
} MUSDResult;

typedef struct {
    float worldTransform[16];
    float verticalFovDegrees;
    float aspectRatio;
    float nearMeters;
    float farMeters;
    int32_t width;
    int32_t height;
} MUSDMocapCamera;

/// Reads the centered perspective SourceCamera and its ancestors at the stage start time.
__attribute__((visibility("default"))) MUSDResult MUSDReadMocapCamera(const char *filePath, const char *resourcePath, MUSDMocapCamera *output);

/// Composes bounded validation text through bundled OpenUSD. Default Mesh point,
/// normal and topology arrays are omitted; geometry is read separately from the source.
/// Free every result with MUSDRelease.
__attribute__((visibility("default"))) MUSDResult MUSDFlatten(const char *filePath, const char *resourcePath, size_t maximumBytes);
/// Optionally writes a frozen, skinned geometry stage to a host-owned .usdc path.
/// bakedMeshPaths lists only meshes whose deformation was verified, one per line.
__attribute__((visibility("default"))) MUSDResult MUSDPrepare(const char *filePath, const char *resourcePath, const char *geometryPath, size_t maximumBytes, size_t maximumGeometryBytes);
/// Wire values shared by the native admission check and Swift scene authors/readers.
#define MUSD_MOCAP_ROOT_NAME "MocapScene"
#define MUSD_MOCAP_SLOT_PREFIX "Mesh_"
#define MUSD_MOCAP_VERSION_KEY "mocapSceneVersion"
#define MUSD_MOCAP_VERSION 2
#define MUSD_MOCAP_SAMPLING_KEY "mocapPoseSamplingVersion"
#define MUSD_MOCAP_SAMPLING_VERSION 1

typedef enum {
    MUSDMocapAccepted,
    MUSDMocapRequiresReexport,
    MUSDMocapUnsupportedVersion
} MUSDMocapStatus;
typedef enum {
    MUSDStaticModel,
    MUSDSkeletalAnimation,
    MUSDCaptureScene
} MUSDPlaybackKind;

/// Inspect composed playback bindings. Optionally project only the capture clock,
/// slot properties and SourceAudio filePath into canonical USDA.
__attribute__((visibility("default"))) MUSDResult MUSDInspectPlayback(const char *filePath, const char *resourcePath, size_t maximumBytes, int includeCaptureMetadata, MUSDPlaybackKind *kind);
/// Checks the composed Creator scene metadata before flattening or baking.
/// For a rejected scene the result is empty and status identifies the reason.
__attribute__((visibility("default"))) MUSDResult MUSDPrepareCheckingMocap(const char *filePath, const char *resourcePath, const char *geometryPath, size_t maximumBytes, size_t maximumGeometryBytes, MUSDMocapStatus *status);
/// When slots share one Human, retain one mesh and every rig in castPath. Zero slots uses the normal path.
__attribute__((visibility("default"))) MUSDResult MUSDPrepareAnimated(const char *filePath, const char *resourcePath, const char *geometryPath,
                       size_t maximumBytes, size_t maximumGeometryBytes, MUSDMocapStatus *status,
                       const char *castPath, size_t *castSize);
/// Writes an authored USDA layer as USDC. The caller owns the staged destination.
__attribute__((visibility("default"))) MUSDResult MUSDWriteBinaryLayer(const char *text, const char *resourcePath, const char *destination);
/// Packages a generated USDA layer and staged indexed PNG/JPEG images in a private workspace.
__attribute__((visibility("default"))) MUSDResult MUSDPackLayer(const char *text, const char *resourcePath, const char *workspace, const char *imageFormats);
__attribute__((visibility("default"))) void MUSDRelease(MUSDResult result);
__attribute__((visibility("default"))) const char *MUSDVersion(void);
#ifdef __cplusplus
}
#endif
#endif
