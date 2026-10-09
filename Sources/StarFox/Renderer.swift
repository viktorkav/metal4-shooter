import Foundation
import AppKit
import Metal
import QuartzCore
import simd

struct FrameUniforms {
    var viewProj: simd_float4x4
    var invViewProj: simd_float4x4
    var lightViewProj: simd_float4x4
    var cameraPos_time: simd_float4
    var lightDir_resX: simd_float4
    var fogColor_density: simd_float4
    var misc: simd_float4
}

struct DrawUniforms {
    var model: simd_float4x4
    var baseColor: simd_float4
    var params: simd_float4 // x = emissive, y = flash, z = noFog, w = alphaMult
    var params2: simd_float4 // x = detail, y = specular, z = specPow, w = rim
}

struct FrameParams {
    var viewProj = matrix_identity_float4x4
    var invViewProj = matrix_identity_float4x4
    var lightViewProj = matrix_identity_float4x4
    var cameraPos = simd_float3(0)
    var time: Float = 0
    var lightDir = simd_float3(-0.45, -0.65, 0.35)
    var fogColor = simd_float3(0.09, 0.12, 0.24)
    var fogDensity: Float = 0.0016
}

private struct DrawItem {
    var mesh: MeshRange
    var model: simd_float4x4
    var color: simd_float4
    var emissive: Float
    var flash: Float
    var noFog: Float
    var alpha: Float
    var detail: Float
    var specular: Float
    var specPow: Float
    var rim: Float
}

/// Renderer 100% no modelo de comandos do Metal 4:
/// MTL4CommandQueue + MTL4CommandBuffer + MTL4CommandAllocator + MTL4ArgumentTable + MTL4Compiler.
@available(macOS 26.0, *)
final class Renderer {
    private static let slotsInFlight = 3
    private static let maxDrawsPerFrame = 8192
    private static let drawStride = 256

    let device: MTLDevice
    let geometry = GeometryStore()

    private let layer: CAMetalLayer
    private let queue: MTL4CommandQueue
    private let commandBuffer: MTL4CommandBuffer
    private var allocators: [MTL4CommandAllocator] = []
    private let scenePSO: MTLRenderPipelineState
    private let additivePSO: MTLRenderPipelineState
    private let skyPSO: MTLRenderPipelineState
    private let depthWrite: MTLDepthStencilState
    private let depthNoWrite: MTLDepthStencilState
    private let depthAlways: MTLDepthStencilState
    private var argumentTables: [MTL4ArgumentTable] = []
    private let frameUniformBuffer: MTLBuffer
    private let drawUniformBuffer: MTLBuffer
    private var depthTexture: MTLTexture?
    private var sceneTexture: MTLTexture?     // HDR (rgba16Float), alvo da cena (resolve)
    private var sceneMS: MTLTexture?          // HDR multisample 4x (alvo real do passe de cena)
    private var depthMS: MTLTexture?          // depth multisample 4x
    private var bloomA: MTLTexture?
    private var bloomB: MTLTexture?
    private var linearSampler: MTLSamplerState?
    private let brightPSO: MTLRenderPipelineState
    private let blurHPSO: MTLRenderPipelineState
    private let blurVPSO: MTLRenderPipelineState
    private let compositePSO: MTLRenderPipelineState
    private let shadowPSO: MTLRenderPipelineState
    private var shadowTexture: MTLTexture?
    private let residencySet: MTLResidencySet
    private var viewSize = CGSize(width: 1280, height: 720)

    private let frameEvent: MTLSharedEvent
    private var frameNumber: UInt64 = 0

    private var frameParams = FrameParams()
    private var opaqueDraws: [DrawItem] = []
    private var additiveDraws: [DrawItem] = []

    // Modo snapshot (verificação headless): renderiza offscreen e salva PNG no frame alvo.
    private let snapshotPath: String?
    private let snapshotFrame: UInt64
    private var snapshotTexture: MTLTexture?
    private var snapshotBuffer: MTLBuffer?
    private var snapshotBPR = 0

    var aspect: Float { Float(viewSize.width / max(1, viewSize.height)) }

    init?(layer: CAMetalLayer, snapshotPath: String? = nil, snapshotFrame: Int = 90) {
        self.snapshotPath = snapshotPath
        self.snapshotFrame = UInt64(max(1, snapshotFrame))
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.device = device
        self.layer = layer
        layer.device = device

        guard let queue = device.makeMTL4CommandQueue(),
              let commandBuffer = device.makeCommandBuffer(),
              let frameEvent = device.makeSharedEvent() else { return nil }
        self.queue = queue
        self.commandBuffer = commandBuffer
        self.frameEvent = frameEvent

        for _ in 0..<Self.slotsInFlight {
            guard let alloc = device.makeCommandAllocator() else { return nil }
            allocators.append(alloc)
        }

        // Metal 4 não torna recursos residentes implicitamente: residency set obrigatório.
        let rsd = MTLResidencySetDescriptor()
        rsd.initialCapacity = 16
        guard let rs = try? device.makeResidencySet(descriptor: rsd) else { return nil }
        residencySet = rs


        guard let fub = device.makeBuffer(length: 256 * Self.slotsInFlight, options: .storageModeShared),
              let dub = device.makeBuffer(length: Self.drawStride * Self.maxDrawsPerFrame * Self.slotsInFlight, options: .storageModeShared) else { return nil }
        frameUniformBuffer = fub
        drawUniformBuffer = dub

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: shaderSource, options: nil)
        } catch {
            NSLog("Falha ao compilar shaders: \(error.localizedDescription)")
            return nil
        }
        guard let compiler = try? device.makeCompiler(descriptor: MTL4CompilerDescriptor()) else { return nil }

        func makePSO(vertex: String, fragment: String?, format: MTLPixelFormat, additive: Bool, samples: Int = 1) -> MTLRenderPipelineState? {
            let vfd = MTL4LibraryFunctionDescriptor()
            vfd.name = vertex
            vfd.library = library
            let rpd = MTL4RenderPipelineDescriptor()
            rpd.vertexFunctionDescriptor = vfd
            if let fragment {
                let ffd = MTL4LibraryFunctionDescriptor()
                ffd.name = fragment
                ffd.library = library
                rpd.fragmentFunctionDescriptor = ffd
            }
            guard let ca = rpd.colorAttachments[0] else { return nil }
            ca.pixelFormat = format
            rpd.rasterSampleCount = samples
            rpd.inputPrimitiveTopology = .triangle
            if additive {
                ca.blendingState = .enabled
                ca.sourceRGBBlendFactor = .one
                ca.destinationRGBBlendFactor = .one
                ca.rgbBlendOperation = .add
                ca.sourceAlphaBlendFactor = .one
                ca.destinationAlphaBlendFactor = .one
                ca.alphaBlendOperation = .add
            }
            return try? compiler.makeRenderPipelineState(descriptor: rpd, compilerTaskOptions: nil)
        }

        guard let scene = makePSO(vertex: "vs_scene", fragment: "fs_scene", format: .rgba16Float, additive: false, samples: 4),
              let add = makePSO(vertex: "vs_scene", fragment: "fs_scene", format: .rgba16Float, additive: true, samples: 4),
              let sky = makePSO(vertex: "vs_sky", fragment: "fs_sky", format: .rgba16Float, additive: false, samples: 4),
              let bright = makePSO(vertex: "vs_post", fragment: "fs_bright", format: .rgba16Float, additive: false),
              let blurH = makePSO(vertex: "vs_post", fragment: "fs_blurH", format: .rgba16Float, additive: false),
              let blurV = makePSO(vertex: "vs_post", fragment: "fs_blurV", format: .rgba16Float, additive: false),
              let composite = makePSO(vertex: "vs_post", fragment: "fs_composite", format: layer.pixelFormat, additive: false),
              let shadow = makePSO(vertex: "vs_shadow", fragment: nil, format: .invalid, additive: false) else {
            NSLog("Falha ao criar pipelines MTL4")
            return nil
        }
        scenePSO = scene
        additivePSO = add
        skyPSO = sky
        brightPSO = bright
        blurHPSO = blurH
        blurVPSO = blurV
        compositePSO = composite
        shadowPSO = shadow

        func depthState(_ compare: MTLCompareFunction, _ write: Bool) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: d)
        }
        guard let dw = depthState(.lessEqual, true),
              let dnw = depthState(.lessEqual, false),
              let da = depthState(.always, false) else { return nil }
        depthWrite = dw
        depthNoWrite = dnw
        depthAlways = da

        buildMeshes()
        geometry.upload(device: device)

        residencySet.addAllocations([geometry.vertexBuffer!, geometry.indexBuffer!, fub, dub])
        residencySet.commit()
        queue.addResidencySet(residencySet)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        linearSampler = device.makeSamplerState(descriptor: sd)

        for slot in 0..<Self.slotsInFlight {
            let atd = MTL4ArgumentTableDescriptor()
            atd.maxBufferBindCount = 8
            atd.maxTextureBindCount = 4
            atd.maxSamplerStateBindCount = 2
            atd.initializeBindings = true
            guard let table = try? device.makeArgumentTable(descriptor: atd) else { return nil }
            table.setAddress(geometry.vertexBuffer.gpuAddress, index: 0)
            table.setAddress(fub.gpuAddress + UInt64(slot * 256), index: 1)
            table.setAddress(dub.gpuAddress + UInt64(slot * Self.drawStride * Self.maxDrawsPerFrame), index: 2)
            table.setAddress(geometry.indexBuffer.gpuAddress, index: 3)
            if let smp = linearSampler { table.setSamplerState(smp.gpuResourceID, index: 0) }
            argumentTables.append(table)
        }
    }

    private func buildMeshes() {
        let g = geometry
        g.addMesh("terrain") { b in Game.buildTerrain(into: b) }
        // Nave do jogador: fuselagem loft multi-seção, asas varridas, naceles e canhões.
        g.addMesh("ship") { b in
            let hull = simd_float4(0.80, 0.82, 0.87, 1)
            let dark = simd_float4(0.22, 0.24, 0.30, 1)
            let accent = simd_float4(0.82, 0.22, 0.16, 1)
            let glass = simd_float4(0.10, 0.16, 0.28, 1)
            // Fuselagem (7 seções, nariz afunilado)
            b.loft(sections: [
                simd_float4(-1.9, 0.34, 0.24, -0.02),
                simd_float4(-1.4, 0.62, 0.40, 0.00),
                simd_float4(-0.4, 0.66, 0.42, 0.05),
                simd_float4(0.6, 0.55, 0.36, 0.08),
                simd_float4(1.5, 0.34, 0.24, 0.10),
                simd_float4(2.3, 0.12, 0.10, 0.10),
                simd_float4(2.9, 0.02, 0.02, 0.10),
            ], color: hull)
            // Canopy (vidro escuro sobre o dorso)
            b.loft(sections: [
                simd_float4(-0.3, 0.26, 0.20, 0.48),
                simd_float4(0.5, 0.22, 0.18, 0.52),
                simd_float4(1.1, 0.06, 0.06, 0.40),
            ], color: glass)
            // Asas varridas com espessura + pontas vermelhas
            b.wing(root: simd_float3(-0.55, 0.05, 0.7), tip: simd_float3(-3.5, 0.18, -1.3), chordRoot: 2.1, chordTip: 0.7, thick: 0.09, color: hull)
            b.wing(root: simd_float3(0.55, 0.05, 0.7), tip: simd_float3(3.5, 0.18, -1.3), chordRoot: 2.1, chordTip: 0.7, thick: 0.09, color: hull)
            b.box(center: [-3.35, 0.18, -1.5], half: [0.28, 0.12, 0.5], color: accent)
            b.box(center: [3.35, 0.18, -1.5], half: [0.28, 0.12, 0.5], color: accent)
            // Canhões nas asas
            b.prismZ(center: [-2.6, 0.18, -0.9], radius: 0.10, length: 1.6, sides: 8, color: dark)
            b.prismZ(center: [2.6, 0.18, -0.9], radius: 0.10, length: 1.6, sides: 8, color: dark)
            // Naceles dos motores (esq/dir) + anéis de exaustão
            b.loft(sections: [
                simd_float4(-2.1, 0.30, 0.26, 0.0),
                simd_float4(-1.0, 0.34, 0.28, 0.0),
                simd_float4(-0.2, 0.24, 0.20, 0.0),
            ], color: dark, xOff: -1.15)
            b.loft(sections: [
                simd_float4(-2.1, 0.30, 0.26, 0.0),
                simd_float4(-1.0, 0.34, 0.28, 0.0),
                simd_float4(-0.2, 0.24, 0.20, 0.0),
            ], color: dark, xOff: 1.15)
            b.prismZ(center: [-1.15, 0, -2.05], radius: 0.30, length: 0.25, sides: 10, color: accent)
            b.prismZ(center: [1.15, 0, -2.05], radius: 0.30, length: 0.25, sides: 10, color: accent)
            // Bloco do motor (traseira escura)
            b.box(center: [0, 0, -1.95], half: [0.33, 0.22, 0.18], color: dark)
            // Estabilizadores verticais (placas)
            for sx: Float in [-0.5, 0.5] {
                b.quad(simd_float3(sx, 0.35, -1.2), simd_float3(sx, 0.35, -2.3), simd_float3(sx, 1.0, -2.3), simd_float3(sx, 0.9, -1.5), color: accent)
                b.quad(simd_float3(sx + 0.06 * (sx > 0 ? 1 : -1), 0.9, -1.5), simd_float3(sx + 0.06 * (sx > 0 ? 1 : -1), 1.0, -2.3), simd_float3(sx + 0.06 * (sx > 0 ? 1 : -1), 0.35, -2.3), simd_float3(sx + 0.06 * (sx > 0 ? 1 : -1), 0.35, -1.2), color: accent)
            }
        }
        // Caça inimigo (dart angular com cockpit e asas varridas).
        g.addMesh("fighter") { b in
            let hull = simd_float4(0.30, 0.31, 0.36, 1)
            let dark = simd_float4(0.15, 0.15, 0.19, 1)
            let canopy = simd_float4(1.0, 0.55, 0.15, 1)
            b.loft(sections: [
                simd_float4(-1.6, 0.55, 0.30, 0.0),
                simd_float4(-0.6, 0.68, 0.34, 0.02),
                simd_float4(0.5, 0.42, 0.24, 0.05),
                simd_float4(1.6, 0.10, 0.08, 0.05),
                simd_float4(2.2, 0.02, 0.02, 0.05),
            ], color: hull)
            b.loft(sections: [
                simd_float4(-0.5, 0.22, 0.16, 0.36),
                simd_float4(0.3, 0.18, 0.14, 0.38),
                simd_float4(0.8, 0.05, 0.05, 0.30),
            ], color: canopy)
            b.wing(root: simd_float3(-0.55, 0.05, 0.4), tip: simd_float3(-2.4, 0.45, -1.5), chordRoot: 1.7, chordTip: 0.6, thick: 0.08, color: hull)
            b.wing(root: simd_float3(0.55, 0.05, 0.4), tip: simd_float3(2.4, 0.45, -1.5), chordRoot: 1.7, chordTip: 0.6, thick: 0.08, color: hull)
            b.prismZ(center: [0, 0, -1.75], radius: 0.28, length: 0.3, sides: 8, color: dark)
        }
        // Mina flutuante.
        g.addMesh("mine") { b in
            b.icoRock(center: [0, 0, 0], radius: 1.0, deform: 0.08, seed: 77,
                      color: simd_float4(0.22, 0.22, 0.26, 1), colorB: simd_float4(0.4, 0.2, 0.2, 1))
            for d in [simd_float3(1, 0, 0), [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]] as [simd_float3] {
                let tip = d * 1.8
                let s1 = simd_normalize(simd_cross(d, [0.3, 1, 0.2])) * 0.25
                let s2 = simd_normalize(simd_cross(d, s1)) * 0.25
                let c = d * 0.9
                b.tri(c + s1, c - s1, tip, color: simd_float4(0.5, 0.5, 0.55, 1))
                b.tri(c + s2, c - s2, tip, color: simd_float4(0.45, 0.45, 0.5, 1))
            }
        }
        // Rocha obstáculo.
        g.addMesh("rock") { b in
            b.icoRock(center: [0, 0, 0], radius: 1.0, deform: 0.42, seed: 1234,
                      color: simd_float4(0.42, 0.36, 0.3, 1), colorB: simd_float4(0.25, 0.22, 0.2, 1))
        }
        // Pilar hexagonal estilizado (de y=0 até y=1, escala via modelo).
        g.addMesh("pillar") { b in
            let col = simd_float4(0.5, 0.47, 0.44, 1)
            let top = simd_float4(0.62, 0.58, 0.5, 1)
            b.box(center: [0, 0.5, 0], half: [0.5, 0.5, 0.5], color: col)
            b.box(center: [0, 1.02, 0], half: [0.65, 0.06, 0.65], color: top)
        }
        // Arco (dois pilares + viga), unidades ~1, escala via modelo.
        g.addMesh("arch") { b in
            let col = simd_float4(0.48, 0.45, 0.42, 1)
            b.box(center: [-1.0, 0.5, 0], half: [0.12, 0.5, 0.18], color: col)
            b.box(center: [1.0, 0.5, 0], half: [0.12, 0.5, 0.18], color: col)
            b.box(center: [0, 1.05, 0], half: [1.25, 0.1, 0.22], color: simd_float4(0.55, 0.5, 0.45, 1))
        }
        // Projétil do jogador (octaedro alongado).
        g.addMesh("bolt") { b in
            b.octahedron(center: [0, 0, 0], radius: 0.22, elongZ: 6.0, color: simd_float4(0.5, 1.0, 0.6, 1))
        }
        // Tiro inimigo.
        g.addMesh("enemyBolt") { b in
            b.octahedron(center: [0, 0, 0], radius: 0.45, elongZ: 1.6, color: simd_float4(1.0, 0.35, 0.8, 1))
        }
        // Partícula (tetraedro).
        g.addMesh("particle") { b in
            b.tri([1, 1, 1], [-1, -1, 1], [-1, 1, -1], color: simd_float4(1, 1, 1, 1))
            b.tri([1, 1, 1], [1, -1, -1], [-1, -1, 1], color: simd_float4(1, 1, 1, 1))
            b.tri([1, 1, 1], [-1, 1, -1], [1, -1, -1], color: simd_float4(1, 1, 1, 1))
            b.tri([-1, -1, 1], [1, -1, -1], [-1, 1, -1], color: simd_float4(1, 1, 1, 1))
        }
        // Retícula de mira (plano XY, virada p/ câmera via billboard no modelo).
        g.addMesh("reticle") { b in
            let c = simd_float4(0.4, 1.0, 0.5, 1)
            let t: Float = 0.12, r0: Float = 1.0, r1: Float = 1.35
            b.quad([-t, r0, 0], [t, r0, 0], [t, r1, 0], [-t, r1, 0], color: c)
            b.quad([-t, -r1, 0], [t, -r1, 0], [t, -r0, 0], [-t, -r0, 0], color: c)
            b.quad([r0, -t, 0], [r1, -t, 0], [r1, t, 0], [r0, t, 0], color: c)
            b.quad([-r1, -t, 0], [-r0, -t, 0], [-r0, t, 0], [-r1, t, 0], color: c)
        }
        // Argola de +1 vida (dourada).
        g.addMesh("ring") { b in
            b.torus(R: 4.0, r: 0.55, seg: 26, tubeSeg: 8, color: simd_float4(1.0, 0.78, 0.22, 1))
        }
        // Brilho de motor (losango aditivo).
        g.addMesh("engineGlow") { b in
            b.octahedron(center: [0, 0, 0], radius: 0.35, elongZ: 2.2, color: simd_float4(0.5, 0.8, 1.0, 1))
        }
        // Núcleo do chefe (esfera emissiva).
        g.addMesh("bossCore") { b in
            b.icoRock(center: [0, 0, 0], radius: 1.0, deform: 0.05, seed: 9,
                      color: simd_float4(1.0, 0.25, 0.2, 1), colorB: simd_float4(1.0, 0.6, 0.3, 1))
        }
        // Corpo do chefe: cruzador de batalha multi-seção (frente em -Z, núcleo à vista).
        g.addMesh("boss") { b in
            let hull = simd_float4(0.46, 0.47, 0.53, 1)
            let dark = simd_float4(0.19, 0.19, 0.25, 1)
            let accent = simd_float4(0.72, 0.2, 0.14, 1)
            let steel = simd_float4(0.60, 0.62, 0.68, 1)
            // Casco principal (6 seções, proa em -Z)
            b.loft(sections: [
                simd_float4(-6.5, 2.2, 1.2, 0.0),
                simd_float4(-4.5, 5.5, 2.2, 0.2),
                simd_float4(-1.5, 6.5, 2.5, 0.3),
                simd_float4(2.0, 6.0, 2.4, 0.3),
                simd_float4(5.5, 4.5, 2.0, 0.1),
                simd_float4(7.5, 2.6, 1.4, -0.2),
            ], color: hull)
            // Focinho/canopy da proa
            b.loft(sections: [
                simd_float4(-6.2, 1.4, 0.9, 0.9),
                simd_float4(-4.8, 2.2, 1.1, 1.0),
                simd_float4(-3.0, 2.6, 1.2, 1.0),
            ], color: steel)
            // Torre de comando
            b.loft(sections: [
                simd_float4(2.5, 1.8, 0.9, 2.8),
                simd_float4(4.5, 1.5, 0.8, 2.7),
                simd_float4(5.5, 1.1, 0.6, 2.5),
            ], color: dark)
            b.box(center: [0, 4.4, 3.6], half: [1.3, 0.5, 0.9], color: steel)
            // Pods laterais (lofts deslocados) + tampa vermelha
            b.loft(sections: [
                simd_float4(-3.5, 1.8, 1.3, 0.0),
                simd_float4(0.5, 2.2, 1.5, 0.1),
                simd_float4(4.0, 1.6, 1.1, -0.2),
            ], color: hull, xOff: -8.0)
            b.loft(sections: [
                simd_float4(-3.5, 1.8, 1.3, 0.0),
                simd_float4(0.5, 2.2, 1.5, 0.1),
                simd_float4(4.0, 1.6, 1.1, -0.2),
            ], color: hull, xOff: 8.0)
            b.box(center: [-8.0, 1.9, 0.2], half: [1.6, 0.35, 2.0], color: accent)
            b.box(center: [8.0, 1.9, 0.2], half: [1.6, 0.35, 2.0], color: accent)
            // Canhões (4 torres viradas para a proa)
            for sx: Float in [-5.5, -2.5, 2.5, 5.5] {
                b.box(center: [sx, -1.5, -4.2], half: [0.7, 0.7, 1.0], color: dark)
                b.prismZ(center: [sx, -1.5, -5.8], radius: 0.28, length: 2.4, sides: 8, color: steel)
            }
            // Antenas
            b.prismZ(center: [1.2, 4.6, 3.8], radius: 0.06, length: 2.6, sides: 6, color: steel)
            b.prismZ(center: [-1.2, 4.4, 3.9], radius: 0.06, length: 2.0, sides: 6, color: steel)
            // Motores (3 exaustões na popa)
            b.prismZ(center: [-3.0, 0.2, 7.6], radius: 1.0, length: 0.6, sides: 10, color: dark)
            b.prismZ(center: [3.0, 0.2, 7.6], radius: 1.0, length: 0.6, sides: 10, color: dark)
            b.prismZ(center: [0, -1.6, 7.2], radius: 0.7, length: 0.6, sides: 10, color: dark)
        }
    }
    func resize(to size: CGSize) {
        guard size != viewSize, size.width > 0, size.height > 0 else { return }
        viewSize = size
        depthTexture = nil
        snapshotTexture = nil
        sceneTexture = nil
        sceneMS = nil
        depthMS = nil
        bloomA = nil
        bloomB = nil
    }

    private func makeRenderTarget(_ w: Int, _ h: Int, format: MTLPixelFormat) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let t = device.makeTexture(descriptor: d)
        if let t { residencySet.addAllocation(t); residencySet.commit() }
        return t
    }

    private func makeShadowMap() -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 2048, height: 2048, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let t = device.makeTexture(descriptor: d)
        if let t { residencySet.addAllocation(t); residencySet.commit() }
        return t
    }

    private func ensureRenderTargets() {
        let w = max(1, Int(viewSize.width)), h = max(1, Int(viewSize.height))
        if sceneTexture == nil { sceneTexture = makeRenderTarget(w, h, format: .rgba16Float) }
        if sceneMS == nil {
            let d = MTLTextureDescriptor()
            d.textureType = .type2DMultisample
            d.pixelFormat = .rgba16Float
            d.width = w; d.height = h; d.sampleCount = 4
            d.usage = .renderTarget
            d.storageMode = .private
            sceneMS = device.makeTexture(descriptor: d)
            if let t = sceneMS { residencySet.addAllocation(t); residencySet.commit() }
        }
        if depthMS == nil {
            let d = MTLTextureDescriptor()
            d.textureType = .type2DMultisample
            d.pixelFormat = .depth32Float
            d.width = w; d.height = h; d.sampleCount = 4
            d.usage = .renderTarget
            d.storageMode = .private
            depthMS = device.makeTexture(descriptor: d)
            if let t = depthMS { residencySet.addAllocation(t); residencySet.commit() }
        }
        if bloomA == nil { bloomA = makeRenderTarget(w / 2, h / 2, format: .rgba16Float) }
        if bloomB == nil { bloomB = makeRenderTarget(w / 2, h / 2, format: .rgba16Float) }
        if shadowTexture == nil { shadowTexture = makeShadowMap() }
    }

    private func makeDepthTexture() -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: max(1, Int(viewSize.width)),
            height: max(1, Int(viewSize.height)),
            mipmapped: false
        )
        d.usage = .renderTarget
        d.storageMode = .private
        if let old = depthTexture { residencySet.removeAllocation(old) }
        let t = device.makeTexture(descriptor: d)
        if let t { residencySet.addAllocation(t); residencySet.commit() }
        return t
    }

    private func makeSnapshotTexture() -> MTLTexture? {
        let w = max(1, Int(viewSize.width)), h = max(1, Int(viewSize.height))
        let bpr = (w * 4 + 63) & ~63
        guard let buf = device.makeBuffer(length: bpr * h, options: .storageModeShared) else { return nil }
        snapshotBuffer = buf
        snapshotBPR = bpr
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false
        )
        d.usage = .renderTarget
        d.storageMode = .shared // obrigatório casar com o buffer backing (validation)
        if let old = snapshotTexture { residencySet.removeAllocation(old) }
        let t = buf.makeTexture(descriptor: d, offset: 0, bytesPerRow: bpr)
        if let t { residencySet.addAllocation(t); residencySet.commit() }
        return t
    }

    // MARK: - API de frame

    func beginFrame(_ p: FrameParams) {
        frameParams = p
        opaqueDraws.removeAll(keepingCapacity: true)
        additiveDraws.removeAll(keepingCapacity: true)
    }

    func draw(_ mesh: MeshRange, model: simd_float4x4, color: simd_float4,
              emissive: Float = 0, flash: Float = 0, noFog: Bool = false,
              alpha: Float = 1, additive: Bool = false,
              detail: Float = 0, specular: Float = 0.35, specPow: Float = 24, rim: Float = 0.22) {
        let item = DrawItem(mesh: mesh, model: model, color: color,
                            emissive: emissive, flash: flash, noFog: noFog ? 1 : 0, alpha: alpha,
                            detail: detail, specular: specular, specPow: specPow, rim: rim)
        if additive { additiveDraws.append(item) } else { opaqueDraws.append(item) }
    }

    func endFrame() {
        let headless = snapshotPath != nil
        var drawable: (any CAMetalDrawable)?
        if headless {
            if snapshotTexture == nil { snapshotTexture = makeSnapshotTexture() }
            if snapshotTexture == nil { return }
        } else {
            guard let d = layer.nextDrawable() else { return }
            drawable = d
        }
        frameNumber &+= 1
        let slot = Int(frameNumber % UInt64(Self.slotsInFlight))
        if frameNumber > UInt64(Self.slotsInFlight) {
            _ = frameEvent.wait(untilSignaledValue: frameNumber - UInt64(Self.slotsInFlight), timeoutMS: 1000)
        }

        let total = opaqueDraws.count + additiveDraws.count
        guard total <= Self.maxDrawsPerFrame else {
            NSLog("Estouro de draws por frame: \(total)")
            return
        }

        // Uniforms de frame.
        var fu = FrameUniforms(
            viewProj: frameParams.viewProj,
            invViewProj: frameParams.invViewProj,
            lightViewProj: frameParams.lightViewProj,
            cameraPos_time: simd_float4(frameParams.cameraPos, frameParams.time),
            lightDir_resX: simd_float4(simd_normalize(frameParams.lightDir), Float(viewSize.width)),
            fogColor_density: simd_float4(frameParams.fogColor, frameParams.fogDensity),
            misc: simd_float4(Float(viewSize.height), 0, 0, 0)
        )
        memcpy(frameUniformBuffer.contents() + slot * 256, &fu, MemoryLayout<FrameUniforms>.size)

        // Uniforms por draw no ring buffer do slot.
        let drawBase = drawUniformBuffer.contents() + slot * Self.drawStride * Self.maxDrawsPerFrame
        let table = argumentTables[slot]
        let drawBaseAddr = drawUniformBuffer.gpuAddress + UInt64(slot * Self.drawStride * Self.maxDrawsPerFrame)

        let allocator = allocators[slot]
        allocator.reset()
        commandBuffer.beginCommandBuffer(allocator: allocator)

        if depthTexture == nil { depthTexture = makeDepthTexture() }
        ensureRenderTargets()
        guard let sceneTex = sceneTexture, let bA = bloomA, let bB = bloomB else {
            commandBuffer.endCommandBuffer()
            return
        }

        let fullVP = MTLViewport(originX: 0, originY: 0, width: Double(viewSize.width), height: Double(viewSize.height), znear: 0, zfar: 1)

        // PASSE 0: shadow map (somente profundidade, opacos) a partir da luz.
        if let shadowTex = shadowTexture {
            let sp = MTL4RenderPassDescriptor()
            let sdepth = MTLRenderPassDepthAttachmentDescriptor()
            sdepth.texture = shadowTex
            sdepth.loadAction = .clear
            sdepth.storeAction = .store
            sdepth.clearDepth = 1.0
            sp.depthAttachment = sdepth
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: sp) {
                enc.setViewport(MTLViewport(originX: 0, originY: 0, width: 2048, height: 2048, znear: 0, zfar: 1))
                enc.setCullMode(.none) // winding misto nas malhas manuais; acne controlada por bias/normal-offset
                enc.setFrontFacing(.counterClockwise)
                enc.setArgumentTable(table, stages: [.vertex, .fragment])
                enc.setRenderPipelineState(shadowPSO)
                enc.setDepthStencilState(depthWrite)
                encodeDraws(enc, items: opaqueDraws, table: table, drawBase: drawBase, drawBaseAddr: drawBaseAddr, startIndex: 0)
                enc.endEncoding()
            }
        }

        // PASSE 1: cena HDR (céu + opacos + aditivos) -> sceneTexture.
        let rpd = MTL4RenderPassDescriptor()
        if let ms = sceneMS {
            rpd.colorAttachments[0].texture = ms
            rpd.colorAttachments[0].resolveTexture = sceneTex
            rpd.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            rpd.colorAttachments[0].texture = sceneTex
            rpd.colorAttachments[0].storeAction = .store
        }
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0.01, green: 0.01, blue: 0.05, alpha: 1)
        let depth = MTLRenderPassDepthAttachmentDescriptor()
        depth.texture = depthMS ?? depthTexture
        depth.loadAction = .clear
        depth.storeAction = .dontCare
        depth.clearDepth = 1.0
        rpd.depthAttachment = depth

        if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) {
            enc.setViewport(fullVP)
            enc.setCullMode(.none)
            enc.setFrontFacing(.counterClockwise)
            enc.setArgumentTable(table, stages: [.vertex, .fragment])

            enc.setRenderPipelineState(skyPSO)
            enc.setDepthStencilState(depthAlways)
            enc.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)

            enc.setRenderPipelineState(scenePSO)
            enc.setDepthStencilState(depthWrite)
            if let shadowTex = shadowTexture { table.setTexture(shadowTex.gpuResourceID, index: 1) }
            encodeDraws(enc, items: opaqueDraws, table: table, drawBase: drawBase, drawBaseAddr: drawBaseAddr, startIndex: 0)

            enc.setRenderPipelineState(additivePSO)
            enc.setDepthStencilState(depthNoWrite)
            encodeDraws(enc, items: additiveDraws, table: table, drawBase: drawBase, drawBaseAddr: drawBaseAddr, startIndex: opaqueDraws.count)

            enc.endEncoding()
        }

        // PASSES 2-4: bloom (bright -> blurH -> blurV, 2 iterações) em meia resolução.
        let halfVP = MTLViewport(originX: 0, originY: 0, width: Double(bA.width), height: Double(bA.height), znear: 0, zfar: 1)
        func postPass(_ pso: MTLRenderPipelineState, src: MTLTexture, dst: MTLTexture) {
            let pp = MTL4RenderPassDescriptor()
            pp.colorAttachments[0].texture = dst
            pp.colorAttachments[0].loadAction = .dontCare
            pp.colorAttachments[0].storeAction = .store
            guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pp) else { return }
            enc.setViewport(halfVP)
            enc.setCullMode(.none)
            enc.setRenderPipelineState(pso)
            enc.setArgumentTable(table, stages: [.vertex, .fragment])
            table.setTexture(src.gpuResourceID, index: 0)
            enc.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        postPass(brightPSO, src: sceneTex, dst: bA)
        postPass(blurHPSO, src: bA, dst: bB)
        postPass(blurVPSO, src: bB, dst: bA)
        postPass(blurHPSO, src: bA, dst: bB)
        postPass(blurVPSO, src: bB, dst: bA)

        // PASSE 5: composite (cena + bloom, vinheta) -> drawable/snapshot.
        let cp = MTL4RenderPassDescriptor()
        cp.colorAttachments[0].texture = headless ? snapshotTexture : drawable?.texture
        cp.colorAttachments[0].loadAction = .dontCare
        cp.colorAttachments[0].storeAction = .store
        if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: cp) {
            enc.setViewport(fullVP)
            enc.setCullMode(.none)
            enc.setRenderPipelineState(compositePSO)
            enc.setArgumentTable(table, stages: [.vertex, .fragment])
            table.setTexture(sceneTex.gpuResourceID, index: 0)
            table.setTexture(bA.gpuResourceID, index: 1)
            enc.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        commandBuffer.endCommandBuffer()
        if let drawable { queue.waitForDrawable(drawable) }
        queue.commit([commandBuffer])
        queue.signalEvent(frameEvent, value: frameNumber)
        if let drawable {
            queue.signalDrawable(drawable)
            drawable.present()
        }
        if headless, frameNumber >= snapshotFrame, let tex = snapshotTexture {
            _ = frameEvent.wait(untilSignaledValue: frameNumber, timeoutMS: 2000)
            dumpSnapshot(tex)
        }
    }

    private func encodeDraws(_ enc: MTL4RenderCommandEncoder, items: [DrawItem], table: MTL4ArgumentTable,
                             drawBase: UnsafeMutableRawPointer, drawBaseAddr: UInt64, startIndex: Int) {
        for (i, item) in items.enumerated() {
            var du = DrawUniforms(
                model: item.model,
                baseColor: item.color,
                params: simd_float4(item.emissive, item.flash, item.noFog, item.alpha),
                params2: simd_float4(item.detail, item.specular, item.specPow, item.rim)
            )
            let idx = startIndex + i
            memcpy(drawBase + idx * Self.drawStride, &du, MemoryLayout<DrawUniforms>.size)
            table.setAddress(drawBaseAddr + UInt64(idx * Self.drawStride), index: 2)
            enc.drawPrimitives(primitiveType: .triangle,
                               vertexStart: item.mesh.firstIndex,
                               vertexCount: item.mesh.indexCount)
        }
    }

    private func dumpSnapshot(_ texture: MTLTexture) {
        guard let path = snapshotPath, let sbuf = snapshotBuffer else { return }
        let w = texture.width, h = texture.height
        let src = sbuf.contents().bindMemory(to: UInt8.self, capacity: snapshotBPR * h)
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            let row = src + y * snapshotBPR
            for x in 0..<w {
                let b = row[x * 4 + 0], g = row[x * 4 + 1], r = row[x * 4 + 2]
                let o = (y * w + x) * 3
                rgb[o] = r; rgb[o + 1] = g; rgb[o + 2] = b
            }
        }
        FileManager.default.createFile(atPath: path, contents: nil)
        if let fh = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) {
            fh.write(Data("P6 \(w) \(h) 255\n".utf8))
            fh.write(Data(rgb))
            try? fh.close()
            print("SNAPSHOT_OK \(path)")
            fflush(stdout)
        } else {
            print("SNAPSHOT_FAIL \(path)")
            fflush(stdout)
        }
        exit(0)
    }


}
