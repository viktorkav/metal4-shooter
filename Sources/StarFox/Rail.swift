import simd

/// O trilho pelo cenário: função fechada P(s) com curvas suaves em X/Y, avanço em +Z.
enum Rail {
    static let length: Float = 2600
    static let bossArenaS: Float = 2400   // onde a câmera para p/ a luta
    static let bossS: Float = 2472        // âncora do chefe

    static func position(_ s: Float) -> simd_float3 {
        let x = 22 * sin(s * 0.011) + 14 * sin(s * 0.0043 + 1.7)
        let y = 16 + 4 * sin(s * 0.007 + 0.5) + 2 * sin(s * 0.013)
        return simd_float3(x, y, s)
    }

    /// Base ortonormal do trilho em s: right = +X lateral, up, fwd = tangente.
    static func frame(_ s: Float) -> (pos: simd_float3, right: simd_float3, up: simd_float3, fwd: simd_float3) {
        let p = position(s)
        let fwd = simd_normalize(position(s + 4) - p)
        let right = simd_normalize(simd_cross(simd_float3(0, 1, 0), fwd))
        let up = simd_cross(fwd, right)
        return (p, right, up, fwd)
    }
}
