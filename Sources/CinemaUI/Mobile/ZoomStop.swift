import Foundation

/// One stop on the zoom row: a lens, and how far into it.
struct ZoomStop: Equatable, Identifiable {
    var lens: String
    /// The lens's reach against the main one (0.5, 1, 3 …).
    var base: Double
    /// Zoom on that lens (1 = none).
    var zoom: Double
    var id: String { "\(lens)@\(zoom)" }
    var reach: Double { base * zoom }

    /// "Telephoto · 3×" → 3. nil for a lens with no reach in its name (the front camera).
    static func base(ofLens title: String) -> Double? {
        guard let tail = title.components(separatedBy: " · ").last, tail.hasSuffix("×"), title.contains(" · ") else { return nil }
        return Double(tail.dropLast())
    }

    /// The back lenses, widest first, with a 2× step on the main lens when no lens sits there.
    static func stops(lenses: [String]) -> [ZoomStop] {
        var out = lenses.compactMap { t in base(ofLens: t).map { ZoomStop(lens: t, base: $0, zoom: 1) } }.sorted { $0.base < $1.base }
        if let main = out.first(where: { abs($0.base - 1) < 0.01 }), !out.contains(where: { $0.base > 1.4 && $0.base < 2.6 }) {
            out.append(ZoomStop(lens: main.lens, base: 1, zoom: 2))
            out.sort { $0.reach < $1.reach }
        }
        return out
    }

    /// The stop the picture is at or just past.
    static func active(in stops: [ZoomStop], lens: String, zoom: Double) -> ZoomStop? {
        stops.filter { $0.lens == lens && $0.zoom <= zoom + 0.04 }.max { $0.zoom < $1.zoom }
    }
}
