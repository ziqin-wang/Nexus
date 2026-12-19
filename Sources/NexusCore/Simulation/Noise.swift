import Foundation

/// Deterministic smooth noise for simulated signals. Same inputs, same output.
public enum Noise {
    static func hash(_ x: UInt64) -> UInt64 {
        var z = x &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform 0…1 for an integer lattice point.
    public static func lattice(_ seed: UInt64, _ i: Int64) -> Double {
        Double(hash(seed ^ UInt64(bitPattern: i) &* 0x2545_F491_4F6C_DD1D) >> 11) / Double(1 << 53)
    }

    /// Cosine-interpolated value noise in 0…1.
    public static func smooth(_ seed: UInt64, _ t: Double) -> Double {
        let i = Int64(floor(t))
        let f = t - Double(i)
        let a = lattice(seed, i), b = lattice(seed, i + 1)
        let w = (1 - cos(f * .pi)) / 2
        return a * (1 - w) + b * w
    }

    /// Two octaves of smooth noise, 0…1.
    public static func fractal(_ seed: UInt64, _ t: Double) -> Double {
        (smooth(seed, t) * 0.7 + smooth(seed &+ 17, t * 3.1) * 0.3)
    }

    public static func seed(_ s: String) -> UInt64 {
        var h: UInt64 = 1_469_598_103_934_665_603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1_099_511_628_211 }
        return h
    }
}
