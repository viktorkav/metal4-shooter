import Cocoa

/// HUD 2D em overlay Cocoa: painéis translúcidos, progresso do setor, barra do chefe animada.
final class HUDView: NSView {
    private let scorePanel = NSView()
    private let scoreLabel = NSTextField(labelWithString: "")
    private let livesPanel = NSView()
    private let livesLabel = NSTextField(labelWithString: "")
    private let progressTrack = NSView()
    private let progressFill = NSView()
    private let bannerLabel = NSTextField(labelWithString: "")
    private let centerLabel = NSTextField(labelWithString: "")
    private let bossBarOuter = NSView()
    private let bossBarFill = NSView()
    private let bossLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private var displayedBossFrac: Float = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        func style(_ l: NSTextField, size: CGFloat, color: NSColor = .white, bold: Bool = true) {
            l.textColor = color
            l.font = bold
                ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold)
                : NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            l.backgroundColor = .clear
            l.isBezeled = false
            l.isEditable = false
            l.isSelectable = false
            l.shadow = {
                let s = NSShadow()
                s.shadowColor = NSColor.black.withAlphaComponent(0.85)
                s.shadowBlurRadius = 3
                s.shadowOffset = NSSize(width: 1, height: -1)
                return s
            }()
            l.sizeToFit()
            addSubview(l)
        }

        func panel(_ v: NSView) {
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.40).cgColor
            v.layer?.cornerRadius = 8
            v.layer?.borderWidth = 1
            v.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
            addSubview(v)
        }

        panel(scorePanel)
        style(scoreLabel, size: 19)
        panel(livesPanel)
        style(livesLabel, size: 15, color: NSColor(calibratedRed: 0.55, green: 0.95, blue: 1.0, alpha: 1))

        progressTrack.wantsLayer = true
        progressTrack.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        progressTrack.layer?.cornerRadius = 2.5
        addSubview(progressTrack)
        progressFill.wantsLayer = true
        progressFill.layer?.backgroundColor = NSColor(calibratedRed: 0.45, green: 0.9, blue: 1.0, alpha: 1).cgColor
        progressFill.layer?.cornerRadius = 2.5
        progressTrack.addSubview(progressFill)

        style(bannerLabel, size: 30)
        style(centerLabel, size: 52)
        style(bossLabel, size: 13, color: NSColor.white.withAlphaComponent(0.85))
        style(hintLabel, size: 15, bold: false)
        hintLabel.textColor = NSColor.white.withAlphaComponent(0.78)

        bossBarOuter.wantsLayer = true
        bossBarOuter.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        bossBarOuter.layer?.borderColor = NSColor.white.withAlphaComponent(0.75).cgColor
        bossBarOuter.layer?.borderWidth = 1.5
        bossBarOuter.layer?.cornerRadius = 5
        bossBarFill.wantsLayer = true
        bossBarFill.layer?.backgroundColor = NSColor(calibratedRed: 0.95, green: 0.22, blue: 0.15, alpha: 1).cgColor
        bossBarFill.layer?.cornerRadius = 3.5
        bossBarOuter.addSubview(bossBarFill)
        addSubview(bossBarOuter)
        bossBarOuter.isHidden = true
        bossLabel.isHidden = true

        layoutHUD()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        layoutHUD()
    }

    private func layoutHUD() {
        let w = bounds.width, h = bounds.height
        scorePanel.frame = NSRect(x: 12, y: h - 50, width: 220, height: 38)
        scoreLabel.frame = NSRect(x: 26, y: h - 42, width: 200, height: 24)
        livesPanel.frame = NSRect(x: w - 148, y: h - 50, width: 136, height: 38)
        livesLabel.frame = NSRect(x: w - 134, y: h - 42, width: 120, height: 24)
        progressTrack.frame = NSRect(x: 14, y: h - 66, width: 216, height: 5)
        bannerLabel.sizeToFit()
        bannerLabel.frame.origin = NSPoint(x: (w - bannerLabel.frame.width) / 2, y: h - 116)
        centerLabel.sizeToFit()
        centerLabel.frame.origin = NSPoint(x: (w - centerLabel.frame.width) / 2, y: (h - centerLabel.frame.height) / 2)
        hintLabel.sizeToFit()
        hintLabel.frame.origin = NSPoint(x: (w - hintLabel.frame.width) / 2, y: centerLabel.frame.minY - 40)
        let bw: CGFloat = min(480, w * 0.42)
        bossBarOuter.frame = NSRect(x: (w - bw) / 2, y: h - 64, width: bw, height: 18)
        bossLabel.sizeToFit()
        bossLabel.frame.origin = NSPoint(x: (w - bossLabel.frame.width) / 2, y: h - 88)
    }

    /// banners: lista (texto, fração de vida restante 0..1) para fade. progress: 0..1 do setor.
    func update(score: Int, lives: Int, state: String, bossFraction: Float?, progress: Float, banners: [(String, Float)]) {
        scoreLabel.stringValue = String(format: "SCORE %07d", score)
        livesLabel.stringValue = "NAVES " + String(repeating: "▲", count: max(0, lives))
        let pw = progressTrack.frame.width
        progressFill.frame = NSRect(x: 0, y: 0, width: pw * CGFloat(max(0, min(1, progress))), height: 5)
        layoutHUD()

        if let b = banners.first {
            bannerLabel.stringValue = b.0
            bannerLabel.alphaValue = CGFloat(min(1, b.1 * 2))
            bannerLabel.isHidden = false
        } else {
            bannerLabel.isHidden = true
        }

        switch state {
        case "title":
            centerLabel.stringValue = "STAR KIMI K3"
            centerLabel.textColor = NSColor(calibratedRed: 0.55, green: 0.85, blue: 1.0, alpha: 1)
            centerLabel.isHidden = false
            hintLabel.stringValue = "ESPAÇO — começar    WASD/setas — voar    Z/duplo-toque — barrel roll    argolas = +1 nave"
            hintLabel.isHidden = false
        case "victory":
            centerLabel.stringValue = "MISSÃO CUMPRIDA!"
            centerLabel.textColor = NSColor(calibratedRed: 0.5, green: 1, blue: 0.6, alpha: 1)
            centerLabel.isHidden = false
            hintLabel.stringValue = "R — jogar de novo    ⌘Q — sair"
            hintLabel.isHidden = false
        case "gameOver":
            centerLabel.stringValue = "GAME OVER"
            centerLabel.textColor = NSColor(calibratedRed: 1, green: 0.3, blue: 0.25, alpha: 1)
            centerLabel.isHidden = false
            hintLabel.stringValue = "R — tentar de novo    ⌘Q — sair"
            hintLabel.isHidden = false
        default:
            centerLabel.isHidden = true
            hintLabel.isHidden = true
        }

        if let frac = bossFraction {
            bossBarOuter.isHidden = false
            bossLabel.isHidden = false
            bossLabel.stringValue = "COURAÇADO INIMIGO"
            displayedBossFrac += (frac - displayedBossFrac) * 0.18
            let inset: CGFloat = 3
            let fw = max(0, (bossBarOuter.frame.width - inset * 2) * CGFloat(max(0, displayedBossFrac)))
            bossBarFill.frame = NSRect(x: inset, y: inset, width: fw, height: bossBarOuter.frame.height - inset * 2)
            bossBarFill.layer?.backgroundColor = (frac < 0.3
                ? NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.1, alpha: 1)
                : NSColor(calibratedRed: 0.95, green: 0.22, blue: 0.15, alpha: 1)).cgColor
        } else {
            displayedBossFrac = 1
            bossBarOuter.isHidden = true
            bossLabel.isHidden = true
        }
    }
}
