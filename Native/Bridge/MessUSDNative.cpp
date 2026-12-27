#include "MessUSDNative.h"
#include <pxr/base/plug/registry.h>
#include <pxr/base/tf/errorMark.h>
#include <pxr/usd/sdf/attributeSpec.h>
#include <pxr/usd/sdf/changeBlock.h>
#include <pxr/usd/sdf/layer.h>
#include <pxr/usd/sdf/zipFile.h>
#include <pxr/usd/sdf/primSpec.h>
#include <pxr/usd/usd/stage.h>
#include <pxr/usd/usd/stagePopulationMask.h>
#include <pxr/usd/usd/variantSets.h>
#include <pxr/usd/usdSkel/skeleton.h>
#include <pxr/usd/usd/primRange.h>
#include <pxr/usd/usd/relationship.h>
#include <pxr/usd/usdGeom/camera.h>
#include <pxr/usd/usdGeom/metrics.h>
#include <pxr/usd/usdGeom/imageable.h>
#include <pxr/usd/usdGeom/mesh.h>
#include <pxr/usd/usdSkel/animation.h>
#include <pxr/usd/usdSkel/bakeSkinning.h>
#include <pxr/usd/usdSkel/cache.h>
#include <pxr/usd/usdSkel/bindingAPI.h>
#include <pxr/usd/usdSkel/root.h>
#include <pxr/usd/usdSkel/skeletonQuery.h>
#include <tbb/task_arena.h>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <mutex>
#include <string>
#include <stdexcept>
#include <sys/stat.h>

PXR_NAMESPACE_USING_DIRECTIVE

static MUSDResult failure(const std::string &message) {
    MUSDResult result = {};
    result.error = strdup(message.c_str());
    return result;
}

// The reference baker writes only completed deformations. Inspect its separate
// authoring layer, rather than mistaking undeformed source points for a bake.
static bool hasBakedValue(const SdfLayerHandle &layer, const SdfPath &path, double time) {
    auto attribute = layer->GetAttributeAtPath(path);
    if (!attribute) return false;
    const auto samples = layer->ListTimeSamplesForPath(path);
    return samples.empty() ? attribute->HasDefaultValue() : samples.count(time) != 0;
}

static bool isPoseAttribute(const UsdAttribute &attribute) {
    const auto &name = attribute.GetName().GetString();
    if (name == "visibility" || name == "xformOpOrder" ||
        name.compare(0, 8, "xformOp:") == 0 ||
        name.compare(0, 14, "primvars:skel:") == 0) return true;
    const auto prim = attribute.GetPrim();
    if (prim.IsA<UsdGeomMesh>()) return name == "points" || name == "normals";
    if (prim.IsA<UsdSkelAnimation>())
        return name == "joints" || name == "translations" || name == "rotations" || name == "scales";
    return false;
}

static bool isMocapSlot(const UsdPrim &prim, const UsdPrim &root) {
    return root && prim.IsA<UsdSkelRoot>() && prim.GetParent() == root &&
        prim.GetName().GetString().rfind(MUSD_MOCAP_SLOT_PREFIX, 0) == 0;
}

// Creator encodes a zero root scale in invisible slots for renderers that do
// not consume visibility. The extraction pose must have invertible skinning.
static void normalizeHiddenSlotScale(const UsdSkelAnimation &animation, double time, VtValue &value) {
    VtTokenArray joints;
    if (!animation.GetJointsAttr().Get(&joints, UsdTimeCode(time)) || !value.IsHolding<VtVec3hArray>()) return;
    auto scales = value.UncheckedGet<VtVec3hArray>();
    if (scales.size() != joints.size()) return;
    for (size_t i = 0; i < joints.size(); ++i) {
        if (joints[i].GetString().find('/') == std::string::npos && scales[i] == GfVec3h(0))
            scales[i] = GfVec3h(1);
    }
    value = VtValue(scales);
}

static size_t stagedBytes(const char *path, size_t limit, size_t staged = 0) {
    struct stat info = {};
    if (stat(path, &info) != 0 || info.st_size <= 0)
        throw std::runtime_error("Could not inspect the prepared geometry.");
    const auto bytes = static_cast<size_t>(info.st_size);
    if (bytes > limit - staged)
        throw std::runtime_error("Prepared geometry requires " + std::to_string(staged + bytes) +
                                 " bytes. Import limit is " + std::to_string(limit) + " bytes.");
    return bytes;
}

static std::string bakePose(const SdfLayerRefPtr &source, const char *geometryPath,
                            size_t maximumGeometryBytes, size_t staged) {
    bool hasRig = false;
    source->Traverse(SdfPath::AbsoluteRootPath(), [&source, &hasRig](const SdfPath &path) {
        if (auto prim = source->GetPrimAtPath(path)) {
            if (prim->GetTypeName() == TfToken("SkelRoot")) hasRig = true;
        }
    });
    if (!hasRig) return {};
    auto poseSource = SdfLayer::CreateAnonymous();
    poseSource->TransferContent(source);
    auto bakedValues = SdfLayer::CreateAnonymous();
    auto stage = UsdStage::Open(poseSource, bakedValues);
    if (!stage) throw std::runtime_error("OpenUSD could not prepare the pose stage.");
    const double time = stage->GetStartTimeCode();
    if (!std::isfinite(time)) throw std::runtime_error("The source pose time is invalid.");
    const auto defaultPrim = stage->GetDefaultPrim();
    UsdPrim mocapRoot;
    if (defaultPrim && defaultPrim.GetPath() == SdfPath("/" MUSD_MOCAP_ROOT_NAME)) {
        const auto version = defaultPrim.GetCustomDataByKey(TfToken(MUSD_MOCAP_VERSION_KEY));
        if (version.IsHolding<int>()) {
            const int sceneVersion = version.UncheckedGet<int>();
            if (sceneVersion == 1 || sceneVersion == MUSD_MOCAP_VERSION) mocapRoot = defaultPrim;
        }
    }
    // Capture the hidden slots before changing visibility in the scratch layer.
    std::vector<SdfPath> hiddenSlots;
    for (const auto &prim : stage->Traverse()) {
        if (!isMocapSlot(prim, mocapRoot)) continue;
        TfToken visibility;
        if (UsdGeomImageable(prim).GetVisibilityAttr().Get(&visibility, UsdTimeCode(time)) &&
            visibility == UsdGeomTokens->invisible) hiddenSlots.push_back(prim.GetPath());
    }

    // Freeze only transform and skinning inputs. Custom sampled metadata can
    // legally contain value blocks where a detection is absent.
    stage->SetEditTarget(poseSource);
    for (const auto &prim : stage->Traverse()) {
        for (const auto &attribute : prim.GetAttributes()) {
            if (!isPoseAttribute(attribute) || attribute.GetNumTimeSamples() == 0) continue;
            VtValue value;
            if (!attribute.Get(&value, UsdTimeCode(time)))
                throw std::runtime_error("A source pose value could not be evaluated: " + attribute.GetPath().GetString());
            if (attribute.GetName() == TfToken("scales") && prim.IsA<UsdSkelAnimation>()) {
                for (const auto &slot : hiddenSlots) {
                    if (prim.GetPath().HasPrefix(slot)) {
                        normalizeHiddenSlotScale(UsdSkelAnimation(prim), time, value);
                        break;
                    }
                }
            }
            if (attribute.GetName() == UsdGeomTokens->visibility && isMocapSlot(prim, mocapRoot))
                value = VtValue(UsdGeomTokens->inherited);
            if (!attribute.Clear() || !attribute.Set(value))
                throw std::runtime_error("A source pose value could not be frozen: " + attribute.GetPath().GetString());
        }
    }
    stage->SetEditTarget(bakedValues);
    TfErrorMark bakeErrors;
    UsdSkelCache cache;
    UsdSkelBakeSkinningParms parms;
    parms.saveLayers = false;
    parms.deformationFlags = UsdSkelBakeSkinningParms::DeformWithSkinning;
    parms.updateExtents = false;
    parms.updateExtentHints = false;
    for (const auto &prim : stage->Traverse()) {
        if (!prim.IsA<UsdSkelRoot>() || prim.IsInstance() || prim.IsInstanceProxy()) continue;
        const UsdSkelRoot root(prim);
        cache.Populate(root, UsdPrimDefaultPredicate);
        std::vector<UsdSkelBinding> bindings;
        if (!cache.ComputeSkelBindings(root, &bindings, UsdPrimDefaultPredicate)) continue;
        for (const auto &binding : bindings) {
            const auto skeleton = cache.GetSkelQuery(binding.GetSkeleton());
            if (!skeleton) continue;
            const auto animation = skeleton.GetAnimQuery();
            bool authoredAnimation = false;
            for (auto ancestor = binding.GetSkeleton().GetPrim(); ancestor; ancestor = ancestor.GetParent()) {
                SdfPathVector targets;
                auto relationship = ancestor.GetRelationship(TfToken("skel:animationSource"));
                if (relationship && relationship.GetTargets(&targets) && !targets.empty()) {
                    authoredAnimation = true;
                    break;
                }
            }
            if (authoredAnimation && !animation) continue;
            if (animation) {
                VtMatrix4dArray transforms;
                // SkeletonQuery intentionally falls back to rest transforms
                // on malformed animation. Require the animation itself to work.
                if (!animation.ComputeJointLocalTransforms(&transforms, UsdTimeCode(time))) continue;
            }
            VtArray<UsdSkelSkinningQuery> targets;
            for (const auto &query : binding.GetSkinningTargets()) {
                if (!query.GetPrim().IsA<UsdGeomMesh>() || query.GetPrim().IsInstance() || query.GetPrim().IsInstanceProxy() || query.HasBlendShapes()) continue;
                // Bound pose baking before allocating deformed arrays.
                VtVec3fArray points;
                if (!UsdGeomMesh(query.GetPrim()).GetPointsAttr().Get(&points, UsdTimeCode(time))) continue;
                if (points.size() > 200'000) throw std::runtime_error("The model exceeds the supported import capacity.");
                targets.push_back(query);
            }
            if (!targets.empty()) parms.bindings.emplace_back(binding.GetSkeleton(), targets);
        }
    }
    if (parms.bindings.empty()) {
        bakeErrors.Clear();
        return {};
    }
    parms.layers.assign(1, bakedValues);
    parms.layerIndices.assign(parms.bindings.size(), 0);
    const bool completed = UsdSkelBakeSkinning(cache, parms, GfInterval(time, time));
    // Invalid bindings remain unsupported per mesh. They must not poison valid
    // static siblings or the original-stage validation export.
    bakeErrors.Clear();
    if (!completed) return {};
    std::string paths;
    std::vector<SdfPath> meshPaths;
    for (const auto &binding : parms.bindings) {
        for (const auto &query : binding.GetSkinningTargets()) {
            const auto path = query.GetPrim().GetPath();
            if (query.IsRigidlyDeformed()) {
                if (!hasBakedValue(bakedValues, path.AppendProperty(TfToken("xformOp:transform")), time)) continue;
            } else {
                if (!hasBakedValue(bakedValues, path.AppendProperty(TfToken("points")), time)) continue;
                if (UsdGeomMesh(query.GetPrim()).GetNormalsAttr().HasValue() &&
                    !hasBakedValue(bakedValues, path.AppendProperty(TfToken("normals")), time)) continue;
            }
            meshPaths.push_back(path);
            paths += path.GetString() + "\n";
        }
    }
    if (meshPaths.empty()) return {};
    auto frozen = UsdStage::Open(stage->Flatten());
    if (!frozen) throw std::runtime_error("OpenUSD could not freeze the pose stage.");
    for (const auto &path : meshPaths) {
        auto prim = frozen->GetPrimAtPath(path);
        for (const auto &attribute : prim.GetAttributes()) {
            // Freeze completed deformation to defaults: Model I/O reads mesh
            // points at default time, unlike its sampled transform component.
            if (!bakedValues->GetAttributeAtPath(attribute.GetPath())) continue;
            VtValue value;
            if (!attribute.Get(&value, UsdTimeCode(time))) throw std::runtime_error("A baked pose value is missing.");
            attribute.Clear();
            attribute.Set(value);
        }
    }
    // Prevent Model I/O applying the rig a second time. Validation still uses
    // the original source layer, including bindings and animation diagnostics.
    for (auto prim : frozen->Traverse()) {
        for (const auto &property : prim.GetProperties()) {
            const auto name = property.GetName().GetString();
            if (name.compare(0, 5, "skel:") == 0 || name.compare(0, 14, "primvars:skel:") == 0)
                prim.RemoveProperty(property.GetName());
        }
        if (prim.IsA<UsdSkelRoot>()) prim.SetTypeName(TfToken("Xform"));
    }
    // The crate writer waits for pending writes when its buffers fill. Keep
    // those writes on the caller to avoid a wait on a lower-QoS worker.
    tbb::task_arena writeArena(1, 1);
    const bool exported = writeArena.execute([&] { return frozen->GetRootLayer()->Export(geometryPath); });
    if (!exported) throw std::runtime_error("OpenUSD could not write the prepared geometry.");
    stagedBytes(geometryPath, maximumGeometryBytes, staged);
    return paths;
}

static void registerSchemas(const char *resourcePath) {
    static std::once_flag resources;
    std::call_once(resources, [resourcePath] {
        PlugRegistry::GetInstance().RegisterPlugins(std::string(resourcePath) + "/plugInfo.json");
    });
}

static bool writeBinaryLayer(const char *text, const std::string &destination) {
    auto layer = SdfLayer::CreateAnonymous("model.usda");
    return layer && layer->ImportFromString(text) && layer->Export(destination);
}

MUSDResult MUSDWriteBinaryLayer(const char *text, const char *resourcePath, const char *destination) {
    if (!text || !resourcePath || !destination) return failure("Missing USD layer encoding arguments.");
    try {
        registerSchemas(resourcePath);
        TfErrorMark errors;
        if (!writeBinaryLayer(text, destination) || !errors.IsClean()) {
            errors.Clear();
            return failure("OpenUSD could not encode the authored layer.");
        }
        return {};
    } catch (const std::exception &error) {
        return failure(error.what());
    } catch (...) {
        return failure("The native USD layer encoder failed.");
    }
}

MUSDResult MUSDPackLayer(const char *text, const char *resourcePath, const char *workspace, const char *imageFormats) {
    if (!text || !resourcePath || !workspace || !imageFormats) return failure("Missing USDZ packaging arguments.");
    try {
        registerSchemas(resourcePath);
        TfErrorMark errors;
        const std::string root = std::string(workspace) + "/";
        if (!writeBinaryLayer(text, root + "model.usdc")) {
            errors.Clear();
            return failure("OpenUSD could not encode the authored layer.");
        }
        auto archive = SdfZipFileWriter::CreateNew(root + "candidate.usdz");
        if (!archive || archive.AddFile(root + "model.usdc", "model.usdc").empty())
            return failure("Could not store the USDZ root layer.");
        for (size_t i = 0; imageFormats[i]; ++i) {
            const char format = imageFormats[i];
            if (format != 'p' && format != 'j') return failure("Unknown embedded image format.");
            const std::string name = "textures/image" + std::to_string(i) + (format == 'p' ? ".png" : ".jpg");
            if (archive.AddFile(root + name, name).empty()) return failure("Could not store a USDZ texture.");
        }
        if (!archive.Save() || !errors.IsClean()) {
            errors.Clear();
            return failure("OpenUSD could not finish the USDZ package.");
        }
        return {};
    } catch (const std::exception &error) {
        return failure(error.what());
    } catch (...) {
        return failure("The native USDZ writer failed.");
    }
}

static MUSDMocapStatus checkMocapSampling(const UsdPrim &root) {
    if (!root || root.GetPath() != SdfPath("/" MUSD_MOCAP_ROOT_NAME) || root.GetTypeName() != TfToken("Xform"))
        return MUSDMocapAccepted;
    const auto schema = root.GetCustomDataByKey(TfToken(MUSD_MOCAP_VERSION_KEY));
    if (schema.IsEmpty()) return MUSDMocapAccepted;
    if (!schema.IsHolding<int>()) return MUSDMocapUnsupportedVersion;
    const int version = schema.UncheckedGet<int>();
    if (version == 1) return MUSDMocapRequiresReexport;
    if (version != MUSD_MOCAP_VERSION) return MUSDMocapUnsupportedVersion;
    const auto sampling = root.GetCustomDataByKey(TfToken(MUSD_MOCAP_SAMPLING_KEY));
    if (sampling.IsEmpty()) return MUSDMocapRequiresReexport;
    return sampling.IsHolding<int>() && sampling.UncheckedGet<int>() == MUSD_MOCAP_SAMPLING_VERSION
        ? MUSDMocapAccepted : MUSDMocapUnsupportedVersion;
}

static MUSDPlaybackKind playbackKind(const UsdStageRefPtr &stage) {
    auto root = stage->GetPrimAtPath(SdfPath("/" MUSD_MOCAP_ROOT_NAME));
    if (root && root.GetTypeName() == TfToken("Xform")) return MUSDCaptureScene;
    for (const auto &prim : stage->Traverse()) {
        if (!prim.IsA<UsdSkelSkeleton>()) continue;
        UsdSkelAnimation animation(UsdSkelBindingAPI(prim).GetInheritedAnimationSource());
        if (animation && (animation.GetRotationsAttr().GetNumTimeSamples() ||
                          animation.GetTranslationsAttr().GetNumTimeSamples() ||
                          animation.GetScalesAttr().GetNumTimeSamples())) return MUSDSkeletalAnimation;
    }
    return MUSDStaticModel;
}

static void projectProperty(const UsdPrim &source, const UsdPrim &dest, const TfToken &name) {
    const auto attr = source.GetAttribute(name);
    if (attr && attr.IsAuthored() && !attr.FlattenTo(dest))
        throw std::runtime_error("Unable to read capture property " + attr.GetPath().GetString());
}

MUSDResult MUSDReadMocapCamera(const char *filePath, const char *resourcePath, MUSDMocapCamera *output) {
    try {
        if (!filePath || !resourcePath || !output) return failure("Invalid source camera arguments.");
        registerSchemas(resourcePath);
        TfErrorMark errors;
        const SdfPath path("/" MUSD_MOCAP_ROOT_NAME "/SourceCamera");
        auto hasCompositionEdits = [](const SdfPrimSpecHandle &spec) {
        return spec->HasInheritPaths() || spec->HasSpecializes() || spec->HasPayloads() ||
               spec->HasVariantSetNames() || !spec->GetVariantSelections().empty();
    };
    UsdStagePopulationMask mask;
        mask.Add(path);
        const auto stage = UsdStage::OpenMasked(filePath, mask);
        if (!stage) return failure("OpenUSD could not open the source camera stage.");
        const UsdGeomCamera camera(stage->GetPrimAtPath(path));
        if (!camera) return failure("Missing Camera at /MocapScene/SourceCamera.");
        const auto time = UsdTimeCode(stage->GetStartTimeCode());
        const auto unit = UsdGeomGetStageMetersPerUnit(stage);
        if (UsdGeomGetStageUpAxis(stage) != UsdGeomTokens->y || !std::isfinite(unit) || unit <= 0)
            return failure("Expected a Y-up Creator camera stage with positive metersPerUnit.");
        const auto lens = camera.GetCamera(time);
        const auto clipping = lens.GetClippingRange();
        const auto horizontal = lens.GetHorizontalAperture(), vertical = lens.GetVerticalAperture();
        if (lens.GetProjection() != GfCamera::Perspective || lens.GetHorizontalApertureOffset() != 0 ||
            lens.GetVerticalApertureOffset() != 0 || !(horizontal > 0 && vertical > 0 && lens.GetFocalLength() > 0))
            return failure("Expected a centered perspective Creator source camera.");
        GfVec2i resolution;
        const auto resolutionAttr = camera.GetPrim().GetAttribute(TfToken("mocap:sourceResolution"));
        if (!resolutionAttr || !resolutionAttr.Get(&resolution, time) || resolution[0] <= 0 || resolution[1] <= 0)
            return failure("SourceCamera requires a positive mocap:sourceResolution.");
        MUSDMocapCamera value = {};
        value.width = resolution[0];
        value.height = resolution[1];
        value.verticalFovDegrees = lens.GetFieldOfView(GfCamera::FOVVertical);
        value.aspectRatio = horizontal / vertical;
        value.nearMeters = clipping.GetMin() * unit;
        value.farMeters = clipping.GetMax() * unit;
        if (!(value.verticalFovDegrees > 0 && value.verticalFovDegrees < 180 && value.aspectRatio > 0 &&
              std::isfinite(value.aspectRatio) && value.nearMeters > 0 && value.farMeters > value.nearMeters &&
              std::isfinite(value.farMeters)))
            return failure("Invalid source camera lens or clipping range.");
        const auto matrix = camera.ComputeLocalToWorldTransform(time);
        if (!(std::abs(matrix.GetDeterminant()) > 1e-12)) return failure("Singular source camera transform.");
        // USD rows become simd columns. Convert only translation into meters.
        for (int row = 0; row < 4; ++row) for (int column = 0; column < 4; ++column) {
            const float component = matrix[row][column] * (row == 3 && column < 3 ? unit : 1);
            if (!std::isfinite(component)) return failure("Nonfinite source camera transform.");
            value.worldTransform[4 * row + column] = component;
        }
        if (!errors.IsClean()) return failure("OpenUSD could not read the source camera.");
        *output = value;
        return {};
    } catch (const std::exception &error) {
        return failure(error.what());
    } catch (...) {
        return failure("OpenUSD source camera read failed.");
    }
}

MUSDResult MUSDInspectPlayback(const char *filePath, const char *resourcePath, size_t maximumBytes,
                               int includeCaptureMetadata, MUSDPlaybackKind *kind) {
    try {
        if (!filePath || !resourcePath || !kind || !maximumBytes) return failure("Invalid playback inspection arguments.");
        registerSchemas(resourcePath);
        TfErrorMark errors;
        auto stage = UsdStage::Open(filePath);
        if (!stage) return failure("OpenUSD could not open the playback stage.");
        *kind = playbackKind(stage);
        if (!errors.IsClean()) return failure("OpenUSD could not inspect the playback bindings.");
        if (!includeCaptureMetadata || *kind != MUSDCaptureScene) return {};

        // Resolve just these properties, including composition offsets and value
        // blocks. A full stage flatten would expand every performer's joint arrays.
        auto output = UsdStage::CreateInMemory();
        for (const auto &name : {"startTimeCode", "endTimeCode", "timeCodesPerSecond"}) {
            TfToken key(name);
            VtValue value;
            if (stage->HasAuthoredMetadata(key) && stage->GetMetadata(key, &value))
                output->SetMetadata(key, value);
        }
        auto root = stage->GetPrimAtPath(SdfPath("/" MUSD_MOCAP_ROOT_NAME));
        auto destRoot = output->DefinePrim(root.GetPath(), root.GetTypeName());
        const TfToken key(MUSD_MOCAP_VERSION_KEY);
        const auto version = root.GetCustomDataByKey(key);
        if (!version.IsEmpty()) destRoot.SetCustomDataByKey(key, version);
        const std::string prefix = version.IsHolding<int>() && version.UncheckedGet<int>() == 1 ? "comotion:" : "mocap:";
        for (const auto &child : root.GetChildren()) {
            if (isMocapSlot(child, root)) {
                auto dest = output->DefinePrim(child.GetPath(), child.GetTypeName());
                for (const auto &name : {"bodySlot", "confidence", "hasDetection"})
                    projectProperty(child, dest, TfToken(prefix + name));
                projectProperty(child, dest, TfToken("mocap:trackID"));
            } else if (child.GetName() == TfToken("SourceAudio") && child.GetTypeName() == TfToken("SpatialAudio")) {
                auto dest = output->DefinePrim(child.GetPath(), child.GetTypeName());
                projectProperty(child, dest, TfToken("filePath"));
            }
        }
        std::string text;
        if (!output->GetRootLayer()->ExportToString(&text) || !errors.IsClean())
            return failure("OpenUSD could not read capture metadata.");
        if (text.size() > maximumBytes) return failure("Capture metadata exceeds the import capacity.");
        MUSDResult result = {};
        result.data = static_cast<uint8_t *>(malloc(text.size()));
        if (!result.data) return failure("Unable to allocate capture metadata.");
        memcpy(result.data, text.data(), text.size());
        result.size = text.size();
        return result;
    } catch (const std::exception &error) {
        return failure(error.what());
    } catch (...) {
        return failure("The native playback inspection failed.");
    }
}

// Only Creator's direct, unmodified references can share a bind mesh. Reject
// stronger mesh/rig edits, variants, material overrides and other composition
// arcs before masking anything. The ordinary importer handles those archives.
static size_t maskSharedCast(const UsdStageRefPtr &stage) {
    const auto root = stage->GetDefaultPrim();
    if (!root || root.GetPath() != SdfPath("/" MUSD_MOCAP_ROOT_NAME) || root.GetTypeName() != TfToken("Xform") ||
        checkMocapSampling(root) != MUSDMocapAccepted ||
        root.GetCustomDataByKey(TfToken(MUSD_MOCAP_VERSION_KEY)).IsEmpty() ||
        !stage->GetRootLayer()->GetSubLayerPaths().empty()) return 0;
    for (auto prim : stage->GetPseudoRoot().GetChildren()) if (prim != root) return 0;
    const auto layer = stage->GetRootLayer();
    auto hasCompositionEdits = [](const SdfPrimSpecHandle &spec) {
        return spec->HasInheritPaths() || spec->HasSpecializes() || spec->HasPayloads() ||
               spec->HasVariantSetNames() || !spec->GetVariantSelections().empty();
    };
    UsdStagePopulationMask mask;
    SdfPrimSpecHandle human;
    size_t slots = 0;
    bool hasFirst = false;
    for (auto slot : root.GetChildren()) {
        if (!isMocapSlot(slot, root)) {
            if (slot.GetName() != TfToken("SourceCamera") && slot.GetName() != TfToken("SourceAudio")) return 0;
            mask.Add(slot.GetPath());
            continue;
        }
        // Detector-rank exports use start-pose centering. Preserve that contract.
        const auto track = slot.GetAttribute(TfToken("mocap:trackID"));
        if (!track || !track.HasAuthoredValueOpinion() ||
            !UsdGeomImageable(slot).GetVisibilityAttr().GetNumTimeSamples()) return 0;
        const auto specs = slot.GetPrimStack();
        if (specs.size() != 2 || specs[0]->GetLayer() != layer ||
            specs[1]->GetPath() != SdfPath("/Human") || (human && human != specs[1]) ||
            slot.IsInstance() || !slot.GetVariantSets().GetNames().empty()) return 0;
        human = specs[1];
        const auto spec = specs[0];
        const auto refs = spec->GetReferenceList().GetAppliedItems();
        if (hasCompositionEdits(spec) || refs.size() != 1 || refs[0].GetAssetPath() != "Human.usdc" ||
            refs[0].GetPrimPath() != SdfPath("/Human") || !refs[0].GetLayerOffset().IsIdentity() ||
            spec->GetNameChildren().size() != 1) return 0;
        for (const auto &property : spec->GetProperties()) {
            const auto name = property->GetName();
            if (name != "mocap:bodySlot" && name != "mocap:trackID" &&
                name != "mocap:hasDetection" && name != "mocap:confidence" && name != "visibility") return 0;
        }
        const auto rigPath = slot.GetPath().AppendChild(TfToken("Rig"));
        const auto rig = layer->GetPrimAtPath(rigPath);
        const auto motionPath = rigPath.AppendChild(TfToken("Motion"));
        const auto motion = layer->GetPrimAtPath(motionPath);
        if (!rig || rig->GetSpecifier() != SdfSpecifierOver || rig->GetNameChildren().size() != 1 || rig->HasReferences() || hasCompositionEdits(rig) ||
            !motion || !motion->GetNameChildren().empty() || motion->HasReferences() || hasCompositionEdits(motion) ||
            !stage->GetPrimAtPath(rigPath).IsA<UsdSkelSkeleton>() ||
            !stage->GetPrimAtPath(motionPath).IsA<UsdSkelAnimation>()) return 0;
        for (const auto &property : rig->GetProperties())
            if (property->GetName() != "skel:animationSource") return 0;
        SdfPathVector targets;
        auto binding = stage->GetPrimAtPath(rigPath).GetRelationship(TfToken("skel:animationSource"));
        if (!binding || !binding.GetTargets(&targets) || targets.size() != 1 || targets[0] != motionPath) return 0;
        if (slot.GetName() == TfToken("Mesh_01")) {
            hasFirst = true;
            mask.Add(slot.GetPath());
            bool hasMesh = false;
            for (const auto &prim : UsdPrimRange(slot)) {
                if (!prim.IsA<UsdGeomMesh>()) continue;
                hasMesh = true;
                auto api = UsdSkelBindingAPI(prim);
                SdfPathVector paths;
                if (prim.GetPath().HasPrefix(rigPath) || !api.GetSkeletonRel().GetTargets(&paths) || paths.size() != 1 || paths[0] != rigPath ||
                    api.GetBlendShapeTargetsRel().HasAuthoredTargets()) return 0;
            }
            if (!hasMesh) return 0;
        } else {
            mask.Add(rigPath);
        }
        ++slots;
    }
    if (!hasFirst || slots < 2) return 0;
    stage->SetPopulationMask(mask);
    return slots;
}

static MUSDResult prepare(const char *filePath, const char *resourcePath, const char *geometryPath,
                          size_t maximumBytes, size_t maximumGeometryBytes, MUSDMocapStatus *mocapStatus = nullptr,
                          const char *castPath = nullptr, size_t *castSize = nullptr) {
    try {
        if (!filePath || !resourcePath || maximumBytes == 0) return failure("Invalid native reader arguments.");
        registerSchemas(resourcePath);
        TfErrorMark errors;
        auto stage = UsdStage::Open(filePath);
        if (!stage) {
            errors.Clear();
            return failure("OpenUSD could not open the USDZ stage.");
        }
        if (mocapStatus) {
            *mocapStatus = checkMocapSampling(stage->GetDefaultPrim());
            if (*mocapStatus != MUSDMocapAccepted) return {};
        }
        if (castPath) *castSize = maskSharedCast(stage);
        auto layer = stage->Flatten();
        size_t staged = 0;
        if (castPath && *castSize) {
            tbb::task_arena arena(1, 1);
            if (!layer || !arena.execute([&] { return layer->Export(castPath); }))
                return failure("Could not write shared capture rigs.");
            staged = stagedBytes(castPath, maximumGeometryBytes);
        }
        std::string bakedPaths;
        if (layer && geometryPath) bakedPaths = bakePose(layer, geometryPath, maximumGeometryBytes, staged);
        if (layer) {
            // Model I/O reads skinning and joint animation from the source
            // archive or projected cast. The private validation layer only needs
            // the animation prim and bindings. Public flattening retains samples.
            SdfChangeBlock changes;
            layer->Traverse(SdfPath::AbsoluteRootPath(), [&layer, geometryPath](const SdfPath &path) {
                if (!path.IsPrimPath()) return;
                auto prim = layer->GetPrimAtPath(path);
                if (!prim) return;
                if (geometryPath && prim->GetTypeName() == TfToken("SkelAnimation")) {
                    for (const auto &attribute : prim->GetAttributes()) {
                        const auto &name = attribute->GetName();
                        if (name == "translations" || name == "rotations" || name == "scales")
                            layer->EraseField(attribute->GetPath(), SdfFieldKeys->TimeSamples);
                    }
                    return;
                }
                if (prim->GetTypeName() != TfToken("Mesh")) return;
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
        if (!bakedPaths.empty()) result.bakedMeshPaths = strdup(bakedPaths.c_str());
        return result;
    } catch (const std::exception &error) {
        return failure(error.what());
    } catch (...) {
        return failure("The native USD reader failed.");
    }
}

MUSDResult MUSDPrepareAnimated(const char *filePath, const char *resourcePath, const char *geometryPath,
                               size_t maximumBytes, size_t maximumGeometryBytes, MUSDMocapStatus *status,
                               const char *castPath, size_t *castSize) {
    if (!geometryPath || !maximumGeometryBytes || !castPath || !castSize) return failure("Invalid capture staging arguments.");
    return prepare(filePath, resourcePath, geometryPath, maximumBytes, maximumGeometryBytes, status, castPath, castSize);
}

MUSDResult MUSDFlatten(const char *filePath, const char *resourcePath, size_t maximumBytes) {
    return prepare(filePath, resourcePath, nullptr, maximumBytes, 0);
}

MUSDResult MUSDPrepare(const char *filePath, const char *resourcePath, const char *geometryPath,
                       size_t maximumBytes, size_t maximumGeometryBytes) {
    if (!geometryPath || maximumGeometryBytes == 0) return failure("Invalid geometry staging arguments.");
    return prepare(filePath, resourcePath, geometryPath, maximumBytes, maximumGeometryBytes);
}

MUSDResult MUSDPrepareCheckingMocap(const char *filePath, const char *resourcePath, const char *geometryPath,
                                    size_t maximumBytes, size_t maximumGeometryBytes, MUSDMocapStatus *status) {
    if (!status) return failure("Missing mocap status.");
    *status = MUSDMocapAccepted;
    if (!geometryPath || maximumGeometryBytes == 0) return failure("Invalid geometry staging arguments.");
    return prepare(filePath, resourcePath, geometryPath, maximumBytes, maximumGeometryBytes, status);
}

void MUSDRelease(MUSDResult result) {
    free(result.data);
    free(result.error);
    free(result.bakedMeshPaths);
}

const char *MUSDVersion(void) { return "OpenUSD 26.08"; }
