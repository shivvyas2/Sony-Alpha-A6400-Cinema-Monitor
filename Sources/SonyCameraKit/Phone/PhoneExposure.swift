import Foundation

/// Shutter, ISO and compensation tables for a phone or tablet camera, in the same string form the
/// Sony backends use, so the existing readouts and sheets can drive it.
public enum PhoneExposure {
    /// Slowest first.
    public static let shutterTable: [String] = ["1", "1/2", "1/4", "1/8", "1/15", "1/30", "1/50", "1/60", "1/100", "1/125",
                                                "1/250", "1/500", "1/1000", "1/2000", "1/4000", "1/8000"]
    public static let isoTable: [String] = ["25", "32", "50", "64", "100", "125", "200", "400", "800", "1600", "3200", "6400", "12800"]

    /// "1/250" → 0.004, "1" → 1. nil for anything else.
    public static func seconds(_ shutter: String) -> Double? {
        let parts = shutter.split(separator: "/")
        switch parts.count {
        case 1: return Double(parts[0]).flatMap { $0 > 0 ? $0 : nil }
        case 2:
            guard let n = Double(parts[0]), let d = Double(parts[1]), n > 0, d > 0 else { return nil }
            return n / d
        default: return nil
        }
    }

    /// Table speeds the device can actually set. Never empty: a range that misses every table value
    /// gets the single nearest one.
    public static func shutterCandidates(minSeconds: Double, maxSeconds: Double) -> [String] {
        let inRange = shutterTable.filter { s in
            guard let v = seconds(s) else { return false }
            return v >= minSeconds * 0.999 && v <= maxSeconds * 1.001
        }
        if !inRange.isEmpty { return inRange }
        return nearestShutter(toSeconds: (minSeconds * maxSeconds).squareRoot(), in: shutterTable).map { [$0] } ?? []
    }

    public static func isoCandidates(min: Float, max: Float) -> [String] {
        let inRange = isoTable.filter { s in
            guard let v = Float(s) else { return false }
            return v >= min && v <= max
        }
        if !inRange.isEmpty { return inRange }
        return nearestISO(to: (min * max).squareRoot(), in: isoTable).map { [$0] } ?? []
    }

    /// Closest in stops, not in seconds: 1/180 is nearer 1/250 than 1/125.
    public static func nearestShutter(toSeconds target: Double, in candidates: [String]) -> String? {
        guard target > 0 else { return candidates.first }
        return candidates.compactMap { c in seconds(c).map { (c, abs(log2($0 / target))) } }.min { $0.1 < $1.1 }?.0
    }

    public static func nearestISO(to target: Float, in candidates: [String]) -> String? {
        guard target > 0 else { return candidates.first }
        return candidates.compactMap { c in Float(c).map { (c, abs(log2($0 / target))) } }.min { $0.1 < $1.1 }?.0
    }

    /// 1.78 → "1.8".
    public static func fNumberLabel(_ aperture: Float) -> String { String(format: "%.1f", (Double(aperture) * 10).rounded() / 10) }

    /// The device's exposure bias as the camera-style compensation the HUD shows, in thirds of a stop.
    public static func compensation(bias: Float, minBias: Float, maxBias: Float) -> ExposureCompensation {
        ExposureCompensation(index: Int((bias * 3).rounded()), minIndex: Int((minBias * 3).rounded(.up)), maxIndex: Int((maxBias * 3).rounded(.down)), stepIndex: 1)
    }

    /// 0.5 → "0.5×", 1 → "1×", 2.4 → "2.4×".
    public static func zoomLabel(_ factor: Double) -> String {
        let r = (factor * 10).rounded() / 10
        return (r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)) + "×"
    }

    public static func bias(forIndex index: Int) -> Float { Float(index) / 3 }
}
