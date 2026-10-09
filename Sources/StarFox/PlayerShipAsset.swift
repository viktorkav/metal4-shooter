import Foundation
import simd

/// Calibration of the original Tripo GLB, verified in Blender.
/// Source and game are both +Y up, +Z forward. Blender displays them as +Z/-Y.
struct PlayerShipAsset {
    let vertices: [MeshVertex]
    let indices: [UInt32]
    let baseColorImage: Data

    // Center of the central hull (|source x| < 0.04), excluding pods and fins.
    private static let sourcePivot = SIMD3<Float>(0, 0.078125, 0.014892578125)
    private static let scale: Float = 6.3 / 0.99951171875

    private static func gamePosition(_ p: SIMD3<Float>) -> SIMD3<Float> {
        (p - sourcePivot) * scale
    }

    // Centers of the two rear nozzle lips, measured in the original GLB.
    static let engineAnchors: [SIMD3<Float>] = [-1, 1].map { side in
        gamePosition(SIMD3<Float>(Float(side) * 0.09326171875, 0.109619140625, -0.499755859375))
    }

    static func load() throws -> PlayerShipAsset {
        guard let url = Bundle.module.url(forResource: "player", withExtension: "glb", subdirectory: "Ships") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Missing bundled Ships/player.glb"])
        }
        let mesh = try GLBMeshLoader.load(data: Data(contentsOf: url))
        let vertices = mesh.positions.indices.map { i in
            MeshVertex(p: SIMD4(gamePosition(mesh.positions[i]), 0),
                       n: SIMD4(simd_normalize(mesh.normals[i]), 0),
                       c: mesh.baseColorFactor,
                       uv: SIMD4(mesh.texcoords[i].x, mesh.texcoords[i].y, 0, 0))
        }
        return PlayerShipAsset(vertices: vertices, indices: mesh.indices, baseColorImage: mesh.baseColorImage)
    }
}
