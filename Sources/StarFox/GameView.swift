import Cocoa
import Metal
import QuartzCore

@available(macOS 26.0, *)
final class GameView: NSView {
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private var renderer: Renderer?
    private var game: Game?
    private var hud: HUDView?
    private let input = Input()
    private var displayLink: CVDisplayLink?
    private var lastTick: CFTimeInterval = 0
    private let tickLock = NSLock()
    private var tickPending = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func makeBackingLayer() -> CALayer {
        let l = CAMetalLayer()
        l.pixelFormat = .bgra8Unorm
        l.framebufferOnly = true
        l.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        return l
    }

    func start(snapshotPath: String? = nil, snapshotFrame: Int = 90) {
        guard renderer == nil else { return }
        guard let r = Renderer(layer: metalLayer, snapshotPath: snapshotPath, snapshotFrame: snapshotFrame) else {
            fatalError("Falha ao inicializar o renderer Metal 4.")
        }
        renderer = r
        let g = Game()
        game = g

        input.onDoubleTap = { [weak self] code in
            guard let g = self?.game else { return }
            switch code {
            case Input.leftArrow, Input.keyA: g.startBarrel(dir: -1)
            case Input.rightArrow, Input.keyD: g.startBarrel(dir: 1)
            default: break
            }
        }

        let hud = HUDView(frame: bounds)
        hud.autoresizingMask = [.width, .height]
        addSubview(hud)
        self.hud = hud

        var cvLink: CVDisplayLink?
        let rv = CVDisplayLinkCreateWithCGDisplay(CGMainDisplayID(), &cvLink)
        if rv == kCVReturnSuccess, let link = cvLink {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            CVDisplayLinkSetOutputCallback(link, { _, _, _, _, _, context -> CVReturn in
                guard let context else { return kCVReturnError }
                let view = Unmanaged<GameView>.fromOpaque(context).takeUnretainedValue()
                view.tickLock.lock()
                if view.tickPending { view.tickLock.unlock(); return kCVReturnSuccess }
                view.tickPending = true
                view.tickLock.unlock()
                DispatchQueue.main.async {
                    view.tick()
                    view.tickLock.lock()
                    view.tickPending = false
                    view.tickLock.unlock()
                }
                return kCVReturnSuccess
            }, ctx)
            CVDisplayLinkStart(link)
            displayLink = link
            FileHandle.standardError.write("LOOP cvdisplaylink\n".data(using: .utf8)!)
        } else {
            // Fallback: timer a 120 Hz (modo headless/teste).
            FileHandle.standardError.write("LOOP timer (cvdisplaylink rv=\(rv))\n".data(using: .utf8)!)
            Timer.scheduledTimer(withTimeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
                self?.tick()
            }
        }
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    private var fpsFrames = 0
    private var fpsT0: CFTimeInterval = 0
    private var hudTick = 0
    func tick() {
        // Medição de FPS (a cada 600 frames).
        fpsFrames += 1
        if fpsT0 == 0 { fpsT0 = CACurrentMediaTime() }
        if fpsFrames >= 600 {
            let now = CACurrentMediaTime()
            FileHandle.standardError.write("FPS \(String(format: "%.1f", Double(fpsFrames) / (now - fpsT0)))\n".data(using: .utf8)!)
            fpsFrames = 0; fpsT0 = now
        }
        syncDrawableSize()
        guard let r = renderer, let g = game else { return }
        let now = CACurrentMediaTime()
        let dt = lastTick > 0 ? Float(now - lastTick) : 1.0 / 60.0
        lastTick = now
        g.update(dt: dt > 0 ? dt : 1.0 / 60.0, input: input)
        hudTick += 1
        if hudTick % 6 == 0 {
            hud?.update(score: g.hudScore, lives: g.hudLives, state: g.hudState,
                        bossFraction: g.hudBossFraction, progress: g.hudProgress, banners: g.hudBanners)
        }
        r.beginFrame(g.frameParams(aspect: r.aspect))
        g.render(r)
        r.endFrame()
    }

    override func keyDown(with event: NSEvent) {
        if !event.isARepeat { input.keyDown(event.keyCode) }
    }

    override func keyUp(with event: NSEvent) {
        input.keyUp(event.keyCode)
    }

    // Caminho blindado via monitor local de eventos (AppDelegate).
    func handleKeyDown(_ code: UInt16) { input.keyDown(code) }
    func handleKeyUp(_ code: UInt16) { input.keyUp(code) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncDrawableSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncDrawableSize()
    }

    private func syncDrawableSize() {
        guard let window else { return }
        let scale = window.backingScaleFactor
        metalLayer.contentsScale = scale
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        guard size.width > 0, size.height > 0 else { return }
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        renderer?.resize(to: size) // idempotente; garante viewSize == drawableSize
    }

    override var acceptsFirstResponder: Bool { true }
}
