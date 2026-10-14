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
} MUSDResult;

/// Composes bounded validation text through bundled OpenUSD. Default Mesh point,
/// normal and topology arrays are omitted; geometry is read separately from the source.
/// Free every result with MUSDRelease.
__attribute__((visibility("default"))) MUSDResult MUSDFlatten(const char *filePath, const char *resourcePath, size_t maximumBytes);
__attribute__((visibility("default"))) void MUSDRelease(MUSDResult result);
__attribute__((visibility("default"))) const char *MUSDVersion(void);
#ifdef __cplusplus
}
#endif
#endif
