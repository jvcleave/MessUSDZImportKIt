#include "MessUSDNative.h"
#include <pxr/base/plug/registry.h>
#include <pxr/base/tf/errorMark.h>
#include <pxr/usd/sdf/attributeSpec.h>
#include <pxr/usd/sdf/changeBlock.h>
#include <pxr/usd/sdf/layer.h>
#include <pxr/usd/sdf/primSpec.h>
#include <pxr/usd/usd/stage.h>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <mutex>
#include <string>

PXR_NAMESPACE_USING_DIRECTIVE

static MUSDResult failure(const std::string &message) {
    MUSDResult result = {};
    result.error = strdup(message.c_str());
    return result;
}

MUSDResult MUSDFlatten(const char *filePath, const char *resourcePath, size_t maximumBytes) {
    try {
        if (!filePath || !resourcePath || maximumBytes == 0) return failure("Invalid native reader arguments.");
        static std::once_flag resources;
        std::call_once(resources, [resourcePath] {
            PlugRegistry::GetInstance().RegisterPlugins(std::string(resourcePath) + "/plugInfo.json");
        });
        TfErrorMark errors;
        auto stage = UsdStage::Open(filePath);
        if (!stage) {
            errors.Clear();
            return failure("OpenUSD could not open the USDZ stage.");
        }
        auto layer = stage->Flatten();
        if (layer) {
            // This layer is only for authored validation. Model I/O reads the
            // original file for geometry. Avoid serializing unused bulk defaults,
            // but retain time samples, UV values and attribute metadata so static
            // validation and unsupported-animation diagnostics remain authoritative.
            SdfChangeBlock changes;
            layer->Traverse(SdfPath::AbsoluteRootPath(), [&layer](const SdfPath &path) {
                if (!path.IsPrimPath()) return;
                auto prim = layer->GetPrimAtPath(path);
                if (!prim || prim->GetTypeName() != TfToken("Mesh")) return;
                for (const auto &attribute : prim->GetAttributes()) {
                    const auto &name = attribute->GetName();
                    if (name == "points" || name == "normals" ||
                        name == "faceVertexIndices" || name == "faceVertexCounts") {
                        attribute->ClearDefaultValue();
                    }
                }
            });
        }
        std::string text;
        if (!layer || !layer->ExportToString(&text) || !errors.IsClean()) {
            errors.Clear();
            return failure("OpenUSD could not compose the USDZ stage.");
        }
        if (text.size() > maximumBytes) return failure("The composed USD stage exceeds the import capacity.");
        MUSDResult result = {};
        result.data = static_cast<uint8_t *>(malloc(text.size()));
        if (!result.data) return failure("Unable to allocate the composed USD stage.");
        memcpy(result.data, text.data(), text.size());
        result.size = text.size();
        return result;
    } catch (const std::exception &error) {
        return failure(error.what());
    } catch (...) {
        return failure("The native USD reader failed.");
    }
}

void MUSDRelease(MUSDResult result) {
    free(result.data);
    free(result.error);
}

const char *MUSDVersion(void) { return "OpenUSD 26.08"; }
