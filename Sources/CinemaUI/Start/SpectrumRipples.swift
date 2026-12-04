import CoreGraphics
import simd

/// The touches the colour field is still rippling from: a ring of the ten most recent, each a point
/// (0…1 across and down) and the time it landed.
public struct SpectrumRipples: Sendable, Equatable {
    public static let capacity = 10
    /// A ring has faded out after this many seconds.
    public static let lifetime: Double = 4.5
    /// While a finger drags, a new ring at most this often.
    public static let dragInterval: Double = 0.11
    static let unused: Float = -100

    private var slots = [SIMD3<Float>](repeating: SIMD3(0, 0, SpectrumRipples.unused), count: SpectrumRipples.capacity)
    private var next = 0
    private var lastDrop = -Double.infinity

    public init() {}

    public mutating func touchDown(at unit: CGPoint, time: Double) { drop(unit, time) }

    public mutating func touchMoved(to unit: CGPoint, time: Double) {
        if time - lastDrop >= Self.dragInterval { drop(unit, time) }
    }

    private mutating func drop(_ p: CGPoint, _ time: Double) {
        slots[next] = SIMD3(Float(p.x), Float(p.y), Float(time))
        next = (next + 1) % Self.capacity
        lastDrop = time
    }

    /// Always `capacity` entries (x, y, start time); a slot with nothing live in it starts at -100.
    public func uniforms(now: Double) -> [SIMD3<Float>] {
        slots.map { s in
            s.z == Self.unused || now - Double(s.z) > Self.lifetime ? SIMD3(0, 0, Self.unused) : s
        }
    }
}
