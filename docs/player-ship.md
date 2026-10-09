# Player ship

The bundled `Sources/StarFox/Resources/Ships/player.glb` is an unchanged copy of
`../modelos/r06-nave-nova-smartuv-eva-2k.glb` (Tripo Smart Mesh P2.0).
SHA-256: `48d5c6a561096d20f49de66143a35af129e0119ff44aba62ceb350e77e0ac040`.

## Calibration verified in Blender

`PlayerShipAsset` applies the calibration at load time. The original file stays
unchanged. Source and game both use +Y up and +Z forward; Blender's glTF importer
displays the same model with +Z up and -Y forward.

- Target length: **6.3**, uniform scale `6.3 / 0.99951171875`.
- Hull pivot in source glTF coordinates: `(0, 0.078125, 0.014892578125)`.
  This is the bounding-box center of the central fuselage (`abs(x) < 0.04`),
  excluding wings, engine pods and fins. It is not the full model's box center.
- Resulting dimensions: width **6.072252**, height **1.954323**, length **6.3**.
- Source nozzle lips: `(±0.09326171875, 0.109619140625, -0.499755859375)`.
- Game nozzle anchors: approximately `(±0.587836, 0.198510, -3.243869)`.

Positions and nozzle anchors receive the same pivot/scale transformation once.
The hull and glows share the existing gameplay model matrix, including banking,
yaw, pitch and barrel roll. Glow pulse, color, emission, additive blending and
bloom are unchanged. Collision and shooting rules remain independent of mesh bounds.

## Rendering and resource scope

The asset has 6,632 vertices, 30,030 indices and one 2048×2048 JPEG base-color map.
The static loader preserves authored normals/UVs and validates buffer bounds,
strides and indices. It supports one identity-transform scene/mesh/triangle
primitive with FLOAT attributes and uint16/uint32 indices, not arbitrary glTF
scenes, animation, compression or skinning. Unsupported inputs fail explicitly.

MeshVertex and the Metal Vertex share a 64-byte layout. Base color uses sRGB,
top-left image origin, mipmaps and the original `(0.8, 0.8, 0.8, 1)` factor.
The shader retains the game's lighting rather than reproducing Blender's full
PBR material. Texture slot 2 and sampler slot 1 are reserved for albedo; other
meshes use a white texture. The ship remains in the opaque/shadow passes.

`make_app.sh` copies the SwiftPM resource bundle into the application's resources.
Neither the executable nor the `.app` needs the source `../modelos` directory.

## Verification

```sh
DEVELOPER_DIR=/Applications/Xcode-beta.app swift test
./make_app.sh
```

The tests cover the real asset, malformed/interleaved GLBs, calibrated size/pivot,
forward direction, engine anchors, normals, texture decoding and vertex stride.
The existing `--snapshot <file> --frames N` path writes PPM/P6 (use `.ppm`).
For visual checks, inspect neutral flight, banking/barrel roll, damage flash,
shadow and both engine glows; also open the packaged `.app` outside the project.
