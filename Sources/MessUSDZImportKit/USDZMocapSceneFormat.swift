import MessUSDNative

/// Creator MOCAP SCENE metadata. A tracked SkelRoot represents the same capture
/// track for the entire recording, regardless of detection order. At a recorded
/// frame without that track, visibility and root scale hide the rig and its pose
/// holds. Detector-only slots omit the track ID and follow detection rank.
public enum USDZMocapSceneFormat
{
    public static let rootName = MUSD_MOCAP_ROOT_NAME
    public static let rootPath = "/" + rootName
    public static let slotPrefix = MUSD_MOCAP_SLOT_PREFIX
    public static let sceneVersionKey = MUSD_MOCAP_VERSION_KEY
    public static let sceneVersion = Int(MUSD_MOCAP_VERSION)
    public static let poseSamplingVersionKey = MUSD_MOCAP_SAMPLING_KEY
    public static let poseSamplingVersion = Int(MUSD_MOCAP_SAMPLING_VERSION)

    public static let trackIDAttribute = "mocap:trackID"
    public static let bodySlotAttribute = "mocap:bodySlot"
    public static let presenceAttribute = "mocap:hasDetection"
    public static let confidenceAttribute = "mocap:confidence"

    static func isSlotPath(_ path: String) -> Bool
    {
        guard let separator = path.lastIndex(of: "/") else { return false }
        return path[..<separator] == rootPath && path[path.index(after: separator)...].hasPrefix(slotPrefix)
    }
}
