import Foundation
import simd

struct GLBMesh {
    let positions: [SIMD3<Float>]
    let normals: [SIMD3<Float>]
    let texcoords: [SIMD2<Float>]
    let indices: [UInt32]
    let baseColorFactor: SIMD4<Float>
    let baseColorImage: Data
}

/// Deliberately small glTF 2 reader for one static, textured triangle mesh.
/// Authored normals and UVs are preserved; scene transforms must already be baked.
enum GLBMeshLoader {
    static func load(data: Data) throws -> GLBMesh {
        let file = Bytes(data)
        guard file.count >= 28, try file.word(0) == 0x46546c67,
              try file.word(4) == 2, try file.word(8) == file.count else {
            throw Failure("Invalid GLB 2 header or file length")
        }
        let jsonLength = Int(try file.word(12))
        guard try file.word(16) == 0x4e4f534a, jsonLength % 4 == 0,
              jsonLength <= file.count - 28 else { throw Failure("Invalid GLB JSON chunk") }
        let binHeader = 20 + jsonLength
        let binLength = Int(try file.word(binHeader))
        guard try file.word(binHeader + 4) == 0x004e4942, binLength % 4 == 0,
              binLength == file.count - binHeader - 8 else { throw Failure("Invalid GLB BIN chunk") }
        let document = try JSONDecoder().decode(Document.self, from: file.data(20..<(20 + jsonLength)))
        let binary = Bytes(file.data((binHeader + 8)..<file.count))
        let reader = Reader(document: document, binary: binary)
        return try reader.mesh()
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = "Ship GLB: \(reason)" }
    }

    /// Byte assembly avoids alignment assumptions about Data storage or glTF offsets.
    private struct Bytes {
        let bytes: [UInt8]
        var count: Int { bytes.count }
        init(_ data: Data) { bytes = Array(data) }
        func data(_ range: Range<Int>) -> Data { Data(bytes[range]) }
        func word(_ offset: Int, size: Int = 4) throws -> UInt32 {
            guard offset >= 0, offset <= count, size <= count - offset else {
                throw Failure("Binary read exceeds the buffer")
            }
            var value: UInt32 = 0
            for byte in 0..<size { value |= UInt32(bytes[offset + byte]) << (byte * 8) }
            return value
        }
    }

    private struct Reader {
        let document: Document
        let binary: Bytes

        func mesh() throws -> GLBMesh {
            guard document.asset.version == "2.0", document.asset.minVersion == nil || document.asset.minVersion == "2.0",
                  (document.extensionsRequired ?? []).isEmpty,
                  (document.animations ?? []).isEmpty, (document.skins ?? []).isEmpty else {
                throw Failure("Unsupported version, required extension, or animated mesh")
            }
            guard document.buffers.count == 1, let buffer = document.buffers.first,
                  buffer.uri == nil, buffer.byteLength > 0, buffer.byteLength <= binary.count,
                  binary.count - buffer.byteLength <= 3 else { throw Failure("Expected one embedded buffer") }
            for index in document.bufferViews.indices { _ = try viewRange(index) }
            try validateScene()
            guard document.meshes.count == 1, let mesh = document.meshes.first,
                  mesh.weights == nil, mesh.primitives.count == 1, let primitive = mesh.primitives.first,
                  (primitive.mode ?? 4) == 4, primitive.targets == nil,
                  Set(primitive.attributes.keys) == Set(["POSITION", "NORMAL", "TEXCOORD_0"]) else {
                throw Failure("Expected one static TRIANGLES primitive with POSITION, NORMAL and TEXCOORD_0")
            }
            let p = try vectors(primitive.attributes["POSITION"]!, components: 3)
            let n = try vectors(primitive.attributes["NORMAL"]!, components: 3)
            let uv = try vectors(primitive.attributes["TEXCOORD_0"]!, components: 2)
            guard p.count == n.count, p.count / 3 == uv.count / 2 else {
                throw Failure("Vertex attribute counts do not match")
            }
            var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], texcoords: [SIMD2<Float>] = []
            positions.reserveCapacity(p.count / 3)
            normals.reserveCapacity(p.count / 3)
            texcoords.reserveCapacity(p.count / 3)
            for vertex in 0..<(p.count / 3) {
                positions.append(SIMD3(p[vertex * 3], p[vertex * 3 + 1], p[vertex * 3 + 2]))
                let normal = SIMD3(n[vertex * 3], n[vertex * 3 + 1], n[vertex * 3 + 2])
                guard abs(simd_length(normal) - 1) < 0.002 else { throw Failure("Normal is not a unit vector") }
                normals.append(normal)
                texcoords.append(SIMD2(uv[vertex * 2], uv[vertex * 2 + 1]))
            }
            let indices = try indices(primitive.indices, vertexCount: positions.count)
            let (factor, image) = try material(primitive.material)
            return GLBMesh(positions: positions, normals: normals, texcoords: texcoords,
                           indices: indices, baseColorFactor: factor, baseColorImage: image)
        }

        func validateScene() throws {
            let nodes = document.nodes
            let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
            for node in nodes {
                guard node.skin == nil, node.weights == nil,
                      node.mesh == nil || node.mesh == 0,
                      node.matrix == nil || node.matrix == identity,
                      node.translation == nil || node.translation == [0, 0, 0],
                      node.rotation == nil || node.rotation == [0, 0, 0, 1],
                      node.scale == nil || node.scale == [1, 1, 1] else {
                    throw Failure("Node transforms, skinning and morph weights must be baked")
                }
            }
            guard document.scenes.count == 1, (document.scene ?? 0) == 0 else {
                throw Failure("Expected one scene")
            }
            var pending = document.scenes[0].nodes
            var visited = Set<Int>(), meshCount = 0
            while let index = pending.popLast() {
                guard nodes.indices.contains(index), visited.insert(index).inserted else {
                    throw Failure("Invalid or repeated scene node")
                }
                if nodes[index].mesh != nil { meshCount += 1 }
                pending.append(contentsOf: nodes[index].children ?? [])
            }
            guard meshCount == 1, visited.count == nodes.count else {
                throw Failure("Expected exactly one mesh instance in a connected scene")
            }
        }

        func viewRange(_ index: Int) throws -> Range<Int> {
            guard document.bufferViews.indices.contains(index) else { throw Failure("Invalid bufferView index") }
            let view = document.bufferViews[index], offset = view.byteOffset ?? 0
            let length = document.buffers[0].byteLength
            guard view.buffer == 0, offset >= 0, view.byteLength > 0,
                  offset <= length, view.byteLength <= length - offset else {
                throw Failure("bufferView exceeds its embedded buffer")
            }
            return offset..<(offset + view.byteLength)
        }

        struct Layout {
            let offset: Int, stride: Int, count: Int, componentType: Int
        }

        func layout(_ index: Int, components: Int, isIndex: Bool = false) throws -> Layout {
            guard document.accessors.indices.contains(index) else { throw Failure("Invalid accessor index") }
            let accessor = document.accessors[index]
            let expectedType = components == 1 ? "SCALAR" : "VEC\(components)"
            let supportedComponent = isIndex ? [5123, 5125].contains(accessor.componentType) : accessor.componentType == 5126
            guard accessor.sparse == nil, accessor.normalized != true, accessor.type == expectedType,
                  supportedComponent, accessor.count > 0, let viewIndex = accessor.bufferView else {
                throw Failure("Unsupported or empty accessor")
            }
            let range = try viewRange(viewIndex), view = document.bufferViews[viewIndex]
            let size = accessor.componentType == 5123 ? 2 : 4
            let elementSize = components * size, offset = accessor.byteOffset ?? 0
            let stride = view.byteStride ?? elementSize
            guard offset >= 0, offset <= range.count, elementSize <= range.count - offset,
                  stride >= elementSize, stride % size == 0,
                  offset % size == 0, range.lowerBound % size == 0,
                  view.byteStride == nil || (!isIndex && stride >= 4 && stride <= 252 && stride % 4 == 0),
                  accessor.count - 1 <= (range.count - offset - elementSize) / stride else {
                throw Failure("Invalid accessor offset, stride or length")
            }
            return Layout(offset: range.lowerBound + offset, stride: stride,
                          count: accessor.count, componentType: accessor.componentType)
        }

        func vectors(_ index: Int, components: Int) throws -> [Float] {
            let layout = try layout(index, components: components)
            var values: [Float] = []
            values.reserveCapacity(layout.count * components)
            for vertex in 0..<layout.count {
                for component in 0..<components {
                    let value = Float(bitPattern: try binary.word(layout.offset + vertex * layout.stride + component * 4))
                    guard value.isFinite else { throw Failure("Vertex attribute contains a non-finite value") }
                    values.append(value)
                }
            }
            return values
        }

        func indices(_ index: Int, vertexCount: Int) throws -> [UInt32] {
            let layout = try layout(index, components: 1, isIndex: true)
            guard layout.count % 3 == 0 else { throw Failure("Incomplete triangle indices") }
            var result: [UInt32] = []
            result.reserveCapacity(layout.count)
            for element in 0..<layout.count {
                let value = try binary.word(layout.offset + element * layout.stride,
                                            size: layout.componentType == 5123 ? 2 : 4)
                guard value < vertexCount else { throw Failure("Index exceeds vertex count") }
                result.append(value)
            }
            return result
        }

        func material(_ index: Int) throws -> (SIMD4<Float>, Data) {
            guard document.materials.indices.contains(index) else { throw Failure("Invalid material index") }
            let material = document.materials[index]
            guard (material.alphaMode ?? "OPAQUE") == "OPAQUE",
                  let textureInfo = material.pbrMetallicRoughness.baseColorTexture,
                  (textureInfo.texCoord ?? 0) == 0, (textureInfo.extensions ?? [:]).isEmpty,
                  document.textures.indices.contains(textureInfo.index) else {
                throw Failure("Expected an opaque base-color texture using TEXCOORD_0")
            }
            let factor = material.pbrMetallicRoughness.baseColorFactor ?? [1, 1, 1, 1]
            guard factor.count == 4, factor.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
                throw Failure("Invalid baseColorFactor")
            }
            let texture = document.textures[textureInfo.index]
            guard let source = texture.source, document.images.indices.contains(source) else {
                throw Failure("Invalid base-color image index")
            }
            let image = document.images[source]
            guard image.uri == nil, image.mimeType == "image/jpeg", let viewIndex = image.bufferView else {
                throw Failure("Expected an embedded JPEG base-color image")
            }
            let range = try viewRange(viewIndex)
            let data = binary.data(range)
            guard data.count >= 4, Array(data.prefix(2)) == [0xff, 0xd8], Array(data.suffix(2)) == [0xff, 0xd9] else {
                throw Failure("Invalid JPEG image markers")
            }
            return (SIMD4(factor[0], factor[1], factor[2], factor[3]), data)
        }
    }

    private struct Document: Decodable {
        let asset: Asset
        let buffers: [Buffer], bufferViews: [BufferView], accessors: [Accessor]
        let meshes: [Mesh], nodes: [Node], scenes: [Scene]
        let materials: [Material], textures: [Texture], images: [Image]
        let scene: Int?
        let extensionsRequired: [String]?
        let animations: [IgnoredObject]?, skins: [IgnoredObject]?
    }
    private struct IgnoredObject: Decodable {}
    private struct Asset: Decodable { let version: String; let minVersion: String? }
    private struct Buffer: Decodable { let byteLength: Int; let uri: String? }
    private struct BufferView: Decodable { let buffer: Int, byteLength: Int; let byteOffset: Int?, byteStride: Int? }
    private struct Accessor: Decodable {
        let bufferView: Int?, byteOffset: Int?
        let componentType: Int, count: Int
        let type: String
        let normalized: Bool?
        let sparse: IgnoredObject?
    }
    private struct Mesh: Decodable { let primitives: [Primitive]; let weights: [Float]? }
    private struct Primitive: Decodable {
        let attributes: [String: Int]
        let indices: Int, material: Int
        let mode: Int?
        let targets: [[String: Int]]?
    }
    private struct Node: Decodable {
        let mesh: Int?, skin: Int?
        let children: [Int]?
        let matrix: [Float]?, translation: [Float]?, rotation: [Float]?, scale: [Float]?, weights: [Float]?
    }
    private struct Scene: Decodable { let nodes: [Int] }
    private struct Material: Decodable { let pbrMetallicRoughness: PBR; let alphaMode: String? }
    private struct PBR: Decodable { let baseColorFactor: [Float]?; let baseColorTexture: TextureInfo? }
    private struct TextureInfo: Decodable { let index: Int; let texCoord: Int?; let extensions: [String: IgnoredObject]? }
    private struct Texture: Decodable { let source: Int? }
    private struct Image: Decodable { let bufferView: Int?; let mimeType: String?, uri: String? }
}
