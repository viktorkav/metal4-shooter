import Foundation
import XCTest
import simd
@testable import StarFox

final class GLBMeshLoaderTests: XCTestCase {
    func testLoadsBundledShipWithoutChangingAuthoredAttributes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Sources/StarFox/Resources/Ships/player.glb"))
        let mesh = try GLBMeshLoader.load(data: data)

        XCTAssertEqual(mesh.positions.count, 6_632)
        XCTAssertEqual(mesh.normals.count, 6_632)
        XCTAssertEqual(mesh.texcoords.count, 6_632)
        XCTAssertEqual(mesh.indices.count, 30_030)
        XCTAssertEqual(mesh.indices.max(), 6_631)
        XCTAssertEqual(mesh.baseColorFactor, SIMD4<Float>(0.8, 0.8, 0.8, 1))
        XCTAssertEqual(mesh.baseColorImage.count, 900_595)
        XCTAssertEqual(Array(mesh.baseColorImage.prefix(2)), [0xff, 0xd8])
        XCTAssertEqual(Array(mesh.baseColorImage.suffix(2)), [0xff, 0xd9])
        XCTAssertTrue(mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 0.002 })
    }

    func testRespectsInterleavedBufferAndAccessorOffsetsForBothIndexWidths() throws {
        for componentType in [5123, 5125] {
            let mesh = try GLBMeshLoader.load(data: fixture(indexComponentType: componentType))
            XCTAssertEqual(mesh.positions, [SIMD3<Float>(1, 2, 3), SIMD3<Float>(4, 5, 6), SIMD3<Float>(7, 8, 9)])
            XCTAssertEqual(mesh.normals, [SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1), SIMD3<Float>(1, 0, 0)])
            XCTAssertEqual(mesh.texcoords, [SIMD2<Float>(0.1, 0.2), SIMD2<Float>(0.3, 0.4), SIMD2<Float>(0.5, 0.6)])
            XCTAssertEqual(mesh.indices, [2, 0, 1])
            XCTAssertEqual(mesh.baseColorFactor, SIMD4<Float>(0.25, 0.5, 0.75, 1))
            XCTAssertEqual(mesh.baseColorImage, Data([0xff, 0xd8, 0xff, 0xd9]))
        }
    }

    func testRejectsTruncatedAndMalformedContainers() throws {
        let valid = try fixture()
        for count in [0, 3, 12, 19, valid.count - 1] {
            XCTAssertThrowsError(try GLBMeshLoader.load(data: Data(valid.prefix(count))))
        }
        var badMagic = valid
        badMagic[0] = 0
        XCTAssertThrowsError(try GLBMeshLoader.load(data: badMagic))
        var badChunkLength = valid
        badChunkLength.replaceSubrange(12..<16, with: [0xfc, 0xff, 0xff, 0xff])
        XCTAssertThrowsError(try GLBMeshLoader.load(data: badChunkLength))
    }

    func testRejectsIndexOutsideVertexBuffer() throws {
        XCTAssertThrowsError(try GLBMeshLoader.load(data: fixture(indices: [0, 1, 3])))
    }

    func testRejectsNonFiniteAttributesAndInvalidNormals() throws {
        for (offset, value) in [(8, Float.infinity), (20, Float.nan), (32, Float.infinity), (24, Float(0))] {
            XCTAssertThrowsError(try GLBMeshLoader.load(data: fixture(editBytes: { bytes in
                bytes.replaceSubrange(offset..<(offset + 4), with: littleEndian(value.bitPattern))
            })))
        }
    }

    func testRejectsAccessorsExtendingPastTheirBufferView() throws {
        XCTAssertThrowsError(try GLBMeshLoader.load(data: fixture(editJSON: { json in
            var views = json["bufferViews"] as! [[String: Any]]
            views[0]["byteLength"] = 103
            json["bufferViews"] = views
        })))
        XCTAssertThrowsError(try GLBMeshLoader.load(data: fixture(editJSON: { json in
            var accessors = json["accessors"] as! [[String: Any]]
            accessors[0]["count"] = Int.max
            json["accessors"] = accessors
        })))
    }

    func testRejectsUnsupportedRequiredExtensionsSparseAccessorsAndTransforms() throws {
        let mutations: [(inout [String: Any]) -> Void] = [
            { $0["extensionsRequired"] = ["KHR_draco_mesh_compression"] },
            { json in
                var accessors = json["accessors"] as! [[String: Any]]
                accessors[0]["sparse"] = ["count": 1]
                json["accessors"] = accessors
            },
            { $0["nodes"] = [["mesh": 0, "translation": [1, 0, 0]]] },
            { $0["nodes"] = [["mesh": 0, "scale": [2, 2, 2]]] },
            { $0["animations"] = [[:]] },
            { json in
                var meshes = json["meshes"] as! [[String: Any]]
                var primitives = meshes[0]["primitives"] as! [[String: Any]]
                primitives[0]["mode"] = 5
                meshes[0]["primitives"] = primitives
                json["meshes"] = meshes
            }
        ]
        for mutation in mutations {
            XCTAssertThrowsError(try GLBMeshLoader.load(data: fixture(editJSON: mutation)))
        }
    }
}

private func littleEndian(_ value: UInt32) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
     UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)]
}

/// Three authored vertices: 4 bytes before the view, 4 before each interleaved record.
private func fixture(indexComponentType: Int = 5125, indices: [UInt32] = [2, 0, 1],
                     editBytes: ((inout [UInt8]) -> Void)? = nil,
                     editJSON: ((inout [String: Any]) -> Void)? = nil) throws -> Data {
    var bytes: [UInt8] = [0, 0, 0, 0]
    let vertices: [[Float]] = [[1, 2, 3, 0, 1, 0, 0.1, 0.2],
                               [4, 5, 6, 0, 0, 1, 0.3, 0.4],
                               [7, 8, 9, 1, 0, 0, 0.5, 0.6]]
    for vertex in vertices {
        bytes.append(contentsOf: [0, 0, 0, 0])
        for component in vertex { bytes.append(contentsOf: littleEndian(component.bitPattern)) }
    }
    let indexOffset = bytes.count
    bytes.append(contentsOf: [0, 0, 0, 0])
    let indexSize = indexComponentType == 5123 ? 2 : 4
    for index in indices { bytes.append(contentsOf: littleEndian(index).prefix(indexSize)) }
    let indexLength = bytes.count - indexOffset
    while bytes.count % 4 != 0 { bytes.append(0) }
    let imageOffset = bytes.count
    bytes.append(contentsOf: [0xff, 0xd8, 0xff, 0xd9])
    editBytes?(&bytes)

    var json: [String: Any] = [
        "asset": ["version": "2.0"],
        "buffers": [["byteLength": bytes.count]],
        "bufferViews": [
            ["buffer": 0, "byteOffset": 4, "byteLength": 108, "byteStride": 36],
            ["buffer": 0, "byteOffset": indexOffset, "byteLength": indexLength],
            ["buffer": 0, "byteOffset": imageOffset, "byteLength": 4]
        ],
        "accessors": [
            ["bufferView": 0, "byteOffset": 4, "componentType": 5126, "count": 3, "type": "VEC3"],
            ["bufferView": 0, "byteOffset": 16, "componentType": 5126, "count": 3, "type": "VEC3"],
            ["bufferView": 0, "byteOffset": 28, "componentType": 5126, "count": 3, "type": "VEC2"],
            ["bufferView": 1, "byteOffset": 4, "componentType": indexComponentType, "count": 3, "type": "SCALAR"]
        ],
        "meshes": [["primitives": [["attributes": ["POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2], "indices": 3, "material": 0, "mode": 4]]]],
        "nodes": [["mesh": 0]], "scenes": [["nodes": [0]]], "scene": 0,
        "materials": [["pbrMetallicRoughness": ["baseColorFactor": [0.25, 0.5, 0.75, 1], "baseColorTexture": ["index": 0]]]],
        "textures": [["source": 0]],
        "images": [["bufferView": 2, "mimeType": "image/jpeg"]]
    ]
    editJSON?(&json)
    var jsonBytes = Array(try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]))
    while jsonBytes.count % 4 != 0 { jsonBytes.append(0x20) }
    var result = littleEndian(0x46546c67) + littleEndian(2) + littleEndian(UInt32(28 + jsonBytes.count + bytes.count))
    result += littleEndian(UInt32(jsonBytes.count)) + littleEndian(0x4e4f534a) + jsonBytes
    result += littleEndian(UInt32(bytes.count)) + littleEndian(0x004e4942) + bytes
    return Data(result)
}
