import Cocoa

/// Estado de teclado + detecção de duplo-toque (barrel roll) e bordas de tecla.
final class Input {
    static let leftArrow: UInt16 = 123
    static let rightArrow: UInt16 = 124
    static let downArrow: UInt16 = 125
    static let upArrow: UInt16 = 126
    static let keyA: UInt16 = 0
    static let keyS: UInt16 = 1
    static let keyD: UInt16 = 2
    static let keyW: UInt16 = 13
    static let keyZ: UInt16 = 6
    static let keyR: UInt16 = 15
    static let keySpace: UInt16 = 49
    static let keyShift: UInt16 = 56

    private var down = Set<UInt16>()
    private var lastTap: [UInt16: TimeInterval] = [:]
    /// Chamado no duplo-toque rápido de uma tecla (ex.: setas laterais p/ barrel roll).
    var onDoubleTap: ((UInt16) -> Void)?

    func keyDown(_ code: UInt16) {
        if !down.contains(code) {
            let now = CACurrentMediaTime()
            if let last = lastTap[code], now - last < 0.28 {
                onDoubleTap?(code)
                lastTap[code] = nil
            } else {
                lastTap[code] = now
            }
        }
        down.insert(code)
    }

    func keyUp(_ code: UInt16) { down.remove(code) }
    func pressed(_ code: UInt16) -> Bool { down.contains(code) }

    // +1 = direita NA TELA. A base do trilho usa +X como lateral, mas com a câmera
    // olhando para +Z, o +X do mundo aparece à ESQUERDA — por isso o sinal é invertido.
    var axisX: Float {
        (pressed(Self.leftArrow) || pressed(Self.keyA) ? 1 : 0) - (pressed(Self.rightArrow) || pressed(Self.keyD) ? 1 : 0)
    }
    var axisY: Float {
        (pressed(Self.upArrow) || pressed(Self.keyW) ? 1 : 0) - (pressed(Self.downArrow) || pressed(Self.keyS) ? 1 : 0)
    }
    var firing: Bool { pressed(Self.keySpace) }
    var rollKey: Bool { pressed(Self.keyZ) || pressed(Self.keyShift) }
    var restartKey: Bool { pressed(Self.keyR) }
}
