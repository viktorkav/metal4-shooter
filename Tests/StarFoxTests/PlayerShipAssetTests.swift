import XCTest
import simd
import ImageIO
@testable import StarFox

final class PlayerShipAssetTests: XCTestCase {
    func testBundledShipHasApprovedSizeAndHullPivot() throws {
        let ship = try PlayerShipAsset.load()
        let positions = ship.vertices.map { SIMD3($0.p.x, $0.p.y, $0.p.z) }
        let lo = positions.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
        let hi = positions.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
        XCTAssertEqual(hi.z - lo.z, 6.3, accuracy: 0.0001)
        XCTAssertEqual(hi.x - lo.x, 6.072252, accuracy: 0.0001)
        XCTAssertEqual(hi.y - lo.y, 1.954323, accuracy: 0.0001)
        // Central hull bounds, excluding the wings, engine pods and fins.
        let hull = positions.filter { abs($0.x) < 0.252 }
        let hullLo = hull.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
        let hullHi = hull.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
        XCTAssertEqual((hullLo.y + hullHi.y) / 2, 0, accuracy: 0.0001)
        XCTAssertEqual((hullLo.z + hullHi.z) / 2, 0, accuracy: 0.0001)
        // Nose is on +Z; its tip remains narrow after the coordinate conversion.
        let nose = positions.filter { $0.z > hi.z - 0.03 }
        XCTAssertFalse(nose.isEmpty)
        XCTAssertLessThan(nose.map { abs($0.x) }.max()!, 0.03)
        XCTAssertEqual(ship.indices.count, 30030)
    }

    func testTextureAndSmoothNormalsSurviveImport() throws {
        let ship = try PlayerShipAsset.load()
        let image = try XCTUnwrap(CGImageSourceCreateWithData(ship.baseColorImage as CFData, nil))
        let bitmap = try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil))
        XCTAssertEqual(bitmap.width, 2048)
        XCTAssertEqual(bitmap.height, 2048)
        XCTAssertTrue(ship.vertices.contains { $0.uv.x > 0.9 && $0.uv.y > 0.5 })
        for v in ship.vertices {
            XCTAssertEqual(simd_length(SIMD3(v.n.x, v.n.y, v.n.z)), 1, accuracy: 0.002)
            XCTAssertEqual(v.c.x, 0.8, accuracy: 0.0001)
        }
        XCTAssertEqual(MemoryLayout<MeshVertex>.stride, 64)
    }

    func testNozzlesAreRepositionedWithHullAndRotateWithShip() {
        let anchors = PlayerShipAsset.engineAnchors
        XCTAssertEqual(anchors.count, 2)
        XCTAssertEqual(anchors[0].x, -0.587836, accuracy: 0.0001)
        XCTAssertEqual(anchors[1].x, 0.587836, accuracy: 0.0001)
        XCTAssertEqual(anchors[0].y, 0.198510, accuracy: 0.0001)
        XCTAssertEqual(anchors[0].z, -3.243869, accuracy: 0.0001)
        let rolled = simd_float4x4.rotationZ(.pi / 2) * SIMD4(anchors[1], 1)
        XCTAssertEqual(rolled.x, -0.198510, accuracy: 0.0001)
        XCTAssertEqual(rolled.y, 0.587836, accuracy: 0.0001)
        XCTAssertEqual(rolled.z, -3.243869, accuracy: 0.0001)
    }
}
