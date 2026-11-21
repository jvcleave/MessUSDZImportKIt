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

/// Composes bounded validation text through bundled OpenUSD. Default Mesh point,
/// normal and topology arrays are omitted; geometry is read separately from the source.
/// Free every result with MUSDRelease.
__attribute__((visibility("default"))) MUSDResult MUSDFlatten(const char *filePath, const char *resourcePath, size_t maximumBytes);
/// Optionally writes a frozen, skinned geometry stage to a host-owned .usdc path.
/// bakedMeshPaths lists only meshes whose deformation was verified, one per line.
__attribute__((visibility("default"))) MUSDResult MUSDPrepare(const char *filePath, const char *resourcePath, const char *geometryPath, size_t maximumBytes, size_t maximumGeometryBytes);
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
