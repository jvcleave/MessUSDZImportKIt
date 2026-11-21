import simd

/// A centered USD camera sampled at the source start time.
public struct USDZCamera: Sendable
{
    public enum Projection: Sendable
    {
        case perspective(verticalFieldOfViewDegrees: Float)
        case orthographic(viewHeightMeters: Float)
    }

    public let path: String
    public let name: String
    /// Stage pose in Y-up meters, with the camera looking down its local -Z.
    public let worldTransform: simd_float4x4
    public let projection: Projection
    public let aspectRatio: Float
    public let nearClipMeters: Float
    public let farClipMeters: Float
}

struct USDZCameraLens: Sendable
{
    let name: String
    let projection: USDZCamera.Projection
    let aspectRatio: Float
    let nearClipMeters: Float
    let farClipMeters: Float
}
