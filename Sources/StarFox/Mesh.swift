import Foundation
import Metal
import simd

struct MeshVertex {
    var p: simd_float4 // xyz usados, w ignorado (alinhamento idêntico ao MSL)
    var n: simd_float4
    var c: simd_float4
    var uv: simd_float4 = .zero // xy = TEXCOORD_0; explicit 64-byte Swift/MSL stride
}

struct MeshRange {
    var firstIndex: Int
    var indexCount: Int
    var textured: Bool = false
}

/// Constrói vértices com normais por face (visual flat-shaded, estilo N64 moderno).
final class MeshBuilder {
    private(set) var verts: [MeshVertex] = []
    private(set) var indices: [UInt32] = []

    @discardableResult
    func tri(_ a: simd_float3, _ b: simd_float3, _ c: simd_float3, color: simd_float4) -> Int {
        var n = simd_cross(b - a, c - a)
        n = simd_length_squared(n) > 1e-10 ? simd_normalize(n) : simd_float3(0, 1, 0)
        let base = UInt32(verts.count)
        verts.append(MeshVertex(p: simd_float4(a, 0), n: simd_float4(n, 0), c: color))
        verts.append(MeshVertex(p: simd_float4(b, 0), n: simd_float4(n, 0), c: color))
        verts.append(MeshVertex(p: simd_float4(c, 0), n: simd_float4(n, 0), c: color))
        indices.append(contentsOf: [base, base + 1, base + 2])
        return 3
    }

    func quad(_ a: simd_float3, _ b: simd_float3, _ c: simd_float3, _ d: simd_float3, color: simd_float4) {
        tri(a, b, c, color: color)
        tri(a, c, d, color: color)
    }

    /// Quad com normais por vértice (shading suave — terreno).
    func quadN(_ a: simd_float3, _ na: simd_float3, _ b: simd_float3, _ nb: simd_float3,
               _ c: simd_float3, _ nc: simd_float3, _ d: simd_float3, _ nd: simd_float3, color: simd_float4) {
        let base = UInt32(verts.count)
        verts.append(MeshVertex(p: simd_float4(a, 0), n: simd_float4(na, 0), c: color))
        verts.append(MeshVertex(p: simd_float4(b, 0), n: simd_float4(nb, 0), c: color))
        verts.append(MeshVertex(p: simd_float4(c, 0), n: simd_float4(nc, 0), c: color))
        verts.append(MeshVertex(p: simd_float4(d, 0), n: simd_float4(nd, 0), c: color))
        indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
    }

    /// Caixa eixo-alinhada centrada em `center` com meias-dimensões `half`.
    func box(center: simd_float3, half: simd_float3, color: simd_float4) {
        let x = half.x, y = half.y, z = half.z
        let c = center
        let p000 = c + simd_float3(-x, -y, -z), p001 = c + simd_float3(-x, -y, z)
        let p010 = c + simd_float3(-x, y, -z), p011 = c + simd_float3(-x, y, z)
        let p100 = c + simd_float3(x, -y, -z), p101 = c + simd_float3(x, -y, z)
        let p110 = c + simd_float3(x, y, -z), p111 = c + simd_float3(x, y, z)
        quad(p001, p101, p111, p011, color: color) // +z
        quad(p100, p000, p010, p110, color: color) // -z
        quad(p101, p100, p110, p111, color: color) // +x
        quad(p000, p001, p011, p010, color: color) // -x
        quad(p011, p111, p110, p010, color: color) // +y
        quad(p000, p100, p101, p001, color: color) // -y
    }

    /// Pirâmide de base retangular no plano XZ (centro da base em `baseCenter`), ápice em +Y * height.
    func pyramid(baseCenter: simd_float3, half: simd_float2, height: Float, color: simd_float4) {
        let b = baseCenter
        let a = b + simd_float3(-half.x, 0, -half.y)
        let bb = b + simd_float3(half.x, 0, -half.y)
        let c = b + simd_float3(half.x, 0, half.y)
        let d = b + simd_float3(-half.x, 0, half.y)
        let apex = b + simd_float3(0, height, 0)
        tri(d, c, bb, color: color) // base (virada p/ baixo? base no plano, normal -Y)
        tri(a, d, bb, color: color)
        tri(a, bb, apex, color: color)
        tri(bb, c, apex, color: color)
        tri(c, d, apex, color: color)
        tri(d, a, apex, color: color)
    }

    /// Octaedro alongado (projéteis, minas).
    func octahedron(center: simd_float3, radius: Float, elongZ: Float = 1.0, color: simd_float4) {
        let px = center + simd_float3(radius, 0, 0)
        let nx = center - simd_float3(radius, 0, 0)
        let py = center + simd_float3(0, radius, 0)
        let ny = center - simd_float3(0, radius, 0)
        let pz = center + simd_float3(0, 0, radius * elongZ)
        let nz = center - simd_float3(0, 0, radius * elongZ)
        tri(py, pz, px, color: color); tri(py, px, nz, color: color)
        tri(py, nz, nx, color: color); tri(py, nx, pz, color: color)
        tri(ny, px, pz, color: color); tri(ny, nz, px, color: color)
        tri(ny, nx, nz, color: color); tri(ny, pz, nx, color: color)
    }

    /// Fuselagem por seções transversais: simd_float4(z, halfW, halfH, yCenter).
    /// Emite topo/base/laterais entre seções adjacentes e fecha as pontas.
    func loft(sections: [simd_float4], color: simd_float4, xOff: Float = 0) {
        guard sections.count >= 2 else { return }
        let xo = simd_float3(xOff, 0, 0)
        for i in 0..<(sections.count - 1) {
            let a = sections[i], b = sections[i + 1]
            let z1 = a.x, w1 = a.y, h1 = a.z, y1 = a.w
            let z2 = b.x, w2 = b.y, h2 = b.z, y2 = b.w
            quad(xo + simd_float3(-w1, y1 + h1, z1), xo + simd_float3(w1, y1 + h1, z1), xo + simd_float3(w2, y2 + h2, z2), xo + simd_float3(-w2, y2 + h2, z2), color: color)
            quad(xo + simd_float3(w1, y1 - h1, z1), xo + simd_float3(-w1, y1 - h1, z1), xo + simd_float3(-w2, y2 - h2, z2), xo + simd_float3(w2, y2 - h2, z2), color: color)
            quad(xo + simd_float3(w1, y1 - h1, z1), xo + simd_float3(w1, y1 + h1, z1), xo + simd_float3(w2, y2 + h2, z2), xo + simd_float3(w2, y2 - h2, z2), color: color)
            quad(xo + simd_float3(-w1, y1 + h1, z1), xo + simd_float3(-w1, y1 - h1, z1), xo + simd_float3(-w2, y2 - h2, z2), xo + simd_float3(-w2, y2 + h2, z2), color: color)
        }
        let f0 = sections.first!, f1 = sections.last!
        quad(xo + simd_float3(-f0.y, f0.w - f0.z, f0.x), xo + simd_float3(f0.y, f0.w - f0.z, f0.x), xo + simd_float3(f0.y, f0.w + f0.z, f0.x), xo + simd_float3(-f0.y, f0.w + f0.z, f0.x), color: color)
        quad(xo + simd_float3(f1.y, f1.w - f1.z, f1.x), xo + simd_float3(-f1.y, f1.w - f1.z, f1.x), xo + simd_float3(-f1.y, f1.w + f1.z, f1.x), xo + simd_float3(f1.y, f1.w + f1.z, f1.x), color: color)
    }

    /// Quad com normal apontando para fora do centróide dado (ordem dos vértices auto-corrigida).
    func quadOutward(_ a: simd_float3, _ b: simd_float3, _ c: simd_float3, _ d: simd_float3,
                     centroid: simd_float3, color: simd_float4) {
        let n = simd_cross(b - a, c - a)
        let fc = (a + b + c + d) * 0.25
        if simd_dot(n, fc - centroid) < 0 {
            quad(d, c, b, a, color: color)
        } else {
            quad(a, b, c, d, color: color)
        }
    }

    /// Asa varrida com espessura. root/tip = bordo de ataque (leading edge); corda ao longo de -Z.
    func wing(root: simd_float3, tip: simd_float3, chordRoot: Float, chordTip: Float, thick: Float, color: simd_float4) {
        let t = simd_float3(0, thick, 0)
        let rb = root + simd_float3(0, 0, -chordRoot)
        let tb = tip + simd_float3(0, 0, -chordTip)
        let centroid = (root + tip + rb + tb) * 0.25
        quadOutward(root + t, tip + t, tb + t, rb + t, centroid: centroid, color: color)   // topo
        quadOutward(rb, tb, tip, root, centroid: centroid, color: color * 0.72)           // base
        quadOutward(rb, rb + t, tb + t, tb, centroid: centroid, color: color * 0.85)      // trailing edge
        quadOutward(tip, tip + t, root + t, root, centroid: centroid, color: color * 0.92) // leading edge
        quadOutward(tb, tb + t, tip + t, tip, centroid: centroid, color: color * 0.8)     // ponta
    }

    /// Prisma de n lados ao longo de Z (canos, motores, antenas).
    func prismZ(center: simd_float3, radius: Float, length: Float, sides: Int, color: simd_float4, radiusBack: Float? = nil) {
        let rb = radiusBack ?? radius
        let zf = center.z + length / 2, zb = center.z - length / 2
        for i in 0..<sides {
            let a0 = Float(i) / Float(sides) * 2 * .pi
            let a1 = Float(i + 1) / Float(sides) * 2 * .pi
            let p00 = simd_float3(center.x + cos(a0) * radius, center.y + sin(a0) * radius, zf)
            let p01 = simd_float3(center.x + cos(a1) * radius, center.y + sin(a1) * radius, zf)
            let p10 = simd_float3(center.x + cos(a0) * rb, center.y + sin(a0) * rb, zb)
            let p11 = simd_float3(center.x + cos(a1) * rb, center.y + sin(a1) * rb, zb)
            quad(p00, p01, p11, p10, color: color)
        }
    }

    /// Toro no plano XY (furo ao longo de Z) — argola colecionável.
    func torus(R: Float, r: Float, seg: Int, tubeSeg: Int, color: simd_float4) {
        for i in 0..<seg {
            let a0 = Float(i) / Float(seg) * 2 * .pi
            let a1 = Float(i + 1) / Float(seg) * 2 * .pi
            for j in 0..<tubeSeg {
                let b0 = Float(j) / Float(tubeSeg) * 2 * .pi
                let b1 = Float(j + 1) / Float(tubeSeg) * 2 * .pi
                func p(_ a: Float, _ b: Float) -> simd_float3 {
                    simd_float3((R + r * cos(b)) * cos(a), (R + r * cos(b)) * sin(a), r * sin(b))
                }
                quad(p(a0, b0), p(a1, b0), p(a1, b1), p(a0, b1), color: color)
            }
        }
    }

    /// Icosaedro deformado deterministicamente (rochas, esferas orgânicas).
    func icoRock(center: simd_float3, radius: Float, deform: Float, seed: UInt32, color: simd_float4, colorB: simd_float4? = nil) {
        let t: Float = (1 + sqrt(5)) / 2
        var v: [simd_float3] = [
            [-1, t, 0], [1, t, 0], [-1, -t, 0], [1, -t, 0],
            [0, -1, t], [0, 1, t], [0, -1, -t], [0, 1, -t],
            [t, 0, -1], [t, 0, 1], [-t, 0, -1], [-t, 0, 1],
        ].map { simd_normalize($0) }
        var s = seed
        func rnd() -> Float {
            s = s &* 1664525 &+ 1013904223
            return Float(s >> 8) / Float(1 << 24)
        }
        for i in v.indices {
            let d = 1 + (rnd() * 2 - 1) * deform
            v[i] = center + v[i] * radius * d
        }
        let faces: [[Int]] = [
            [0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11],
            [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
            [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9],
            [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1],
        ]
        for f in faces {
            let col: simd_float4
            if let colorB {
                let k = Float((f[0] * 7 + f[1] * 13 + f[2] * 29) % 5) / 4.0
                col = simd_mix(color, colorB, simd_float4(repeating: k))
            } else { col = color }
            tri(v[f[0]], v[f[1]], v[f[2]], color: col)
        }
    }
}

/// Empacota todas as meshes do jogo em UM vertex buffer e UM index buffer globais.
@available(macOS 26.0, *)
final class GeometryStore {
    private(set) var vertexBuffer: MTLBuffer!
    private(set) var indexBuffer: MTLBuffer!
    private(set) var ranges: [String: MeshRange] = [:]

    private var verts: [MeshVertex] = []
    private var indices: [UInt32] = []

    @discardableResult
    func addMesh(_ name: String, _ build: (MeshBuilder) -> Void) -> MeshRange {
        let b = MeshBuilder()
        build(b)
        return addMesh(name, vertices: b.verts, indices: b.indices)
    }

    @discardableResult
    func addMesh(_ name: String, vertices: [MeshVertex], indices meshIndices: [UInt32], textured: Bool = false) -> MeshRange {
        let start = indices.count
        let base = UInt32(verts.count)
        verts.append(contentsOf: vertices)
        indices.append(contentsOf: meshIndices.map { $0 + base })
        let r = MeshRange(firstIndex: start, indexCount: meshIndices.count, textured: textured)
        ranges[name] = r
        return r
    }

    func range(_ name: String) -> MeshRange { ranges[name]! }

    func upload(device: MTLDevice) {
        vertexBuffer = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<MeshVertex>.stride, options: .storageModeShared)
        indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt32>.stride, options: .storageModeShared)
        vertexBuffer.label = "GlobalVB"
        indexBuffer.label = "GlobalIB"
    }
}
