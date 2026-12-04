import CoreGraphics

/// The two choices on the start screen.
public enum StartRegion: Sendable, Equatable { case device, sony }

/// Where the two halves of the start screen sit for a given size: stacked when the screen is taller
/// than wide, side by side otherwise. Pure, so rotation and Split View are decided in one place.
public struct StartLayout: Sendable, Equatable {
    public enum Axis: Sendable, Equatable { case stacked, sideBySide }

    /// The black band between the two halves.
    public static let seam: CGFloat = 10
    /// Black margin around the colour field.
    public static let inset: CGFloat = 22
    public static let cornerRadius: CGFloat = 36

    public let size: CGSize
    public let axis: Axis

    public init(size: CGSize) {
        self.size = size
        axis = size.height > size.width ? .stacked : .sideBySide
    }

    /// The device half is on top (stacked) or leading (side by side). Neither frame includes the seam.
    public func frame(of region: StartRegion) -> CGRect {
        let half = Self.seam / 2
        switch (axis, region) {
        case (.stacked, .device): return CGRect(x: 0, y: 0, width: size.width, height: max(0, size.height / 2 - half))
        case (.stacked, .sony): return CGRect(x: 0, y: size.height / 2 + half, width: size.width, height: max(0, size.height / 2 - half))
        case (.sideBySide, .device): return CGRect(x: 0, y: 0, width: max(0, size.width / 2 - half), height: size.height)
        case (.sideBySide, .sony): return CGRect(x: size.width / 2 + half, y: 0, width: max(0, size.width / 2 - half), height: size.height)
        }
    }

    /// nil on the seam or off the screen.
    public func region(at point: CGPoint) -> StartRegion? {
        if frame(of: .device).contains(point) { return .device }
        if frame(of: .sony).contains(point) { return .sony }
        return nil
    }
}
