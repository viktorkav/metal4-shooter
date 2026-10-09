import Foundation
import simd

/// Configuração vinda da linha de comando (ver main.swift).
enum LaunchConfig {
    nonisolated(unsafe) static var autopilot = false
    nonisolated(unsafe) static var godmode = false
    nonisolated(unsafe) static var exitOnEnd = false
    nonisolated(unsafe) static var testGameOver = false
    nonisolated(unsafe) static var seed: UInt32 = 20260717
}

struct RNG {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 11
    }
    mutating func float() -> Float { Float(next() & 0xFFFFFF) / Float(0x1000000) }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * float() }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
}

@available(macOS 26.0, *)
final class Game {
    enum State { case title, playing, bossFight, victory, gameOver }

    // MARK: - Entidades

    struct Bolt {
        var pos: simd_float3
        var vel: simd_float3
        var life: Float
        var friendly: Bool
    }

    enum EnemyKind { case fighter, mine }
    enum FighterMode { case approach, dogfight, exit }
    struct Enemy {
        var anchorS: Float
        var off: simd_float3 // x,y = offset no frame do trilho; z = fase p/ deriva
        var hp: Int
        var kind: EnemyKind
        var dive: Bool
        var fireT: Float
        var mode: FighterMode = .approach
        var modeT: Float = 0
        var exitAt: Float = 8
        var shooter: Bool = false // apenas UM por esquadrão atira (pintado de vermelho)
        var flash: Float = 0
        var alive = true
    }

    struct Particle {
        var pos: simd_float3
        var vel: simd_float3
        var life: Float
        var life0: Float
        var size: Float
        var color: simd_float4
    }

    struct Ring {
        var s: Float
        var pos: simd_float3
        var collected = false
    }

    struct Shockwave {
        var pos: simd_float3
        var t: Float
    }

    enum ObsKind { case rock, pillar, arch }
    struct Obstacle {
        var s: Float
        var pos: simd_float3
        var scaleV: simd_float3
        var rotY: Float
        var radius: Float
        var kind: ObsKind
        var hp: Int = 0      // >0 apenas em rochas (destrutíveis); cenário (pilar/arco) é indestrutível
        var destroyed = false
    }

    enum WaveKind { case vee, line, circle, dive, mines }
    struct WaveDef { let s: Float; let kind: WaveKind; let count: Int }

    // MARK: - Estado

    private(set) var state: State = LaunchConfig.autopilot || LaunchConfig.exitOnEnd || LaunchConfig.testGameOver ? .playing : .title
    private(set) var score = 0
    private(set) var lives = 3
    var time: Float = 0

    private var sCam: Float = 0
    private var shipOffset = simd_float2(0, 0)
    private var shipVel = simd_float2(0, 0)
    private var aimOffset = simd_float2(0, 0)
    private var invulnT: Float = 0
    private var barrelT: Float = -1
    private var barrelDir: Float = 1
    private var barrelCooldown: Float = 0
    private var fireCooldown: Float = 0
    private var prevRollKey = false
    private var shake: Float = 0
    private var camDrift: Float = 0

    private var bolts: [Bolt] = []
    private var enemies: [Enemy] = []
    private var particles: [Particle] = []
    private var obstacles: [Obstacle] = []
    private var rings: [Ring] = []
    private var shockwaves: [Shockwave] = []
    private var prevShipS: Float = 0
    private var rng = RNG(UInt64(LaunchConfig.seed))

    private let waves: [WaveDef] = [
        .init(s: 150, kind: .vee, count: 5),
        .init(s: 300, kind: .line, count: 4),
        .init(s: 430, kind: .mines, count: 6),
        .init(s: 560, kind: .circle, count: 6),
        .init(s: 700, kind: .dive, count: 4),
        .init(s: 840, kind: .vee, count: 6),
        .init(s: 980, kind: .mines, count: 8),
        .init(s: 1110, kind: .line, count: 5),
        .init(s: 1250, kind: .dive, count: 5),
        .init(s: 1390, kind: .circle, count: 6),
        .init(s: 1530, kind: .vee, count: 6),
        .init(s: 1670, kind: .mines, count: 8),
        .init(s: 1810, kind: .line, count: 6),
        .init(s: 1950, kind: .dive, count: 6),
        .init(s: 2090, kind: .circle, count: 8),
        .init(s: 2230, kind: .vee, count: 8),
    ]
    private var nextWave = 0
    private var banners: [(text: String, ttl: Float, ttl0: Float)] = []

    // Boss
    private let bossMaxHP = 300
    private var bossHP = 300
    private var bossAlive = false
    private var bossT: Float = 0
    private var bossAttackT: Float = 0
    private var bossLastPhase = -1
    private var bossFired = Set<Int>()
    private var bossFlash: Float = 0
    private var bossDeathT: Float = -1
    private var endT: Float = -1
    private var testGameOverDone = false

    // MARK: - Geometria do mundo (terreno procedural)

    static func hash2(_ x: Int32, _ z: Int32) -> Float {
        var h = UInt32(bitPattern: x &* 374761393 &+ z &* 668265263)
        h = (h ^ (h >> 13)) &* 1274126177
        h ^= h >> 16
        return Float(h & 0xFFFFFF) / Float(0xFFFFFF)
    }

    static func vnoise(_ x: Float, _ z: Float) -> Float {
        let xi = floor(x), zi = floor(z)
        let xf = x - xi, zf = z - zi
        let u = xf * xf * (3 - 2 * xf), v = zf * zf * (3 - 2 * zf)
        let a = hash2(Int32(xi), Int32(zi)), b = hash2(Int32(xi) + 1, Int32(zi))
        let c = hash2(Int32(xi), Int32(zi) + 1), d = hash2(Int32(xi) + 1, Int32(zi) + 1)
        return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v
    }

    /// Altura do terreno em (dx lateral relativo ao trilho, s ao longo do trilho).
    static func terrainH(dx: Float, s: Float) -> Float {
        let n = vnoise(dx * 0.02, s * 0.02) * 6 + vnoise(dx * 0.055 + 7, s * 0.055 + 3) * 2.5
        let wall = max(0, abs(dx) - 66)
        return n + wall * 0.85
    }

    init() {
        banner("SETOR 1 — INÍCIO DA MISSÃO", 2.8)
        log("SECTOR_START seed=\(LaunchConfig.seed)")
        reset(seedBump: false)
    }

    /// Normal suave do heightfield (diferenças finitas da função de altura).
    static func terrainNormal(dx: Float, s: Float) -> simd_float3 {
        let e: Float = 2.0
        let hL = terrainH(dx: dx - e, s: s), hR = terrainH(dx: dx + e, s: s)
        let hD = terrainH(dx: dx, s: s - e), hU = terrainH(dx: dx, s: s + e)
        return simd_normalize(simd_float3(hL - hR, 2 * e, hD - hU))
    }

    static func buildTerrain(into b: MeshBuilder) {
        let s0: Float = -180, s1: Float = Rail.length + 500
        let step: Float = 14
        let cols = 28
        let dxMax: Float = 130
        var prevRow: [(p: simd_float3, n: simd_float3, h: Float)] = []
        var s = s0
        var rowIndex = 0
        while s <= s1 {
            var row: [(p: simd_float3, n: simd_float3, h: Float)] = []
            let railX = Rail.position(s).x
            for i in 0..<cols {
                let dx = -dxMax + 2 * dxMax * Float(i) / Float(cols - 1)
                let h = Game.terrainH(dx: dx, s: s)
                row.append((simd_float3(railX + dx, h, s), Game.terrainNormal(dx: dx, s: s), h))
            }
            if rowIndex > 0 {
                for i in 0..<(cols - 1) {
                    let a = prevRow[i], bb = prevRow[i + 1], c = row[i + 1], d = row[i]
                    let hAvg = (a.h + bb.h + c.h + d.h) * 0.25
                    b.quadN(d.p, d.n, c.p, c.n, bb.p, bb.n, a.p, a.n, color: terrainColor(h: hAvg, s: s, i: i))
                }
            }
            prevRow = row
            s += step
            rowIndex += 1
        }
    }

    private static func terrainColor(h: Float, s: Float, i: Int) -> simd_float4 {
        let grass = simd_float4(0.22, 0.42, 0.2, 1)
        let dirt = simd_float4(0.42, 0.35, 0.24, 1)
        let rock = simd_float4(0.45, 0.44, 0.46, 1)
        var c = h < 3 ? simd_mix(grass, dirt, simd_float4(repeating: h / 3)) :
                h < 12 ? simd_mix(dirt, rock, simd_float4(repeating: (h - 3) / 9)) : rock
        let tint = Game.hash2(Int32(i), Int32(s)) * 0.05 - 0.025
        c.x += tint; c.y += tint; c.z += tint
        return c
    }

    // MARK: - Reset / nível

    func reset(seedBump: Bool = true) {
        if seedBump { LaunchConfig.seed &+= 1 }
        rng = RNG(UInt64(LaunchConfig.seed))
        state = .playing
        score = 0
        lives = 3
        time = 0
        sCam = 0
        shipOffset = .zero
        shipVel = .zero
        aimOffset = .zero
        invulnT = 0
        barrelT = -1
        barrelCooldown = 0
        shake = 0
        bolts.removeAll()
        enemies.removeAll()
        particles.removeAll()
        obstacles.removeAll()
        rings.removeAll()
        shockwaves.removeAll()
        prevShipS = 0
        nextWave = 0
        banners.removeAll()
        bossHP = bossMaxHP
        bossAlive = false
        bossDeathT = -1
        bossAttackT = 0
        bossLastPhase = -1
        bossFired.removeAll()
        endT = -1
        testGameOverDone = false
        buildObstacles()
        if !LaunchConfig.autopilot { state = .title }
        banner("SETOR 1 — INÍCIO DA MISSÃO", 2.8)
        log("RESET seed=\(LaunchConfig.seed)")
    }

    private func buildObstacles() {
        var s: Float = 90
        while s < Rail.bossArenaS - 60 {
            let roll = rng.float()
            if roll < 0.34 {
                // Aglomerado de rochas (1–4), algumas no corredor de voo.
                let n = rng.int(3) + 1
                for _ in 0..<n {
                    let fr = Rail.frame(s + rng.range(-8, 8))
                    let dx = rng.range(-30, 30)
                    let dy = rng.range(-8, 14)
                    let r = rng.range(2.2, 5.5)
                    let p = fr.pos + fr.right * dx + fr.up * dy
                    obstacles.append(.init(s: s, pos: simd_float3(p.x, max(p.y, Game.terrainH(dx: dx, s: s) + r * 0.6), p.z),
                                           scaleV: simd_float3(repeating: r), rotY: rng.range(0, .pi * 2), radius: r, kind: .rock,
                                           hp: r >= 4 ? 4 : 2))
                }
                s += rng.range(26, 44)
            } else if roll < 0.62 {
                // Pilares partindo do solo.
                let n = rng.int(2) + 1
                for _ in 0..<n {
                    let fr = Rail.frame(s + rng.range(-6, 6))
                    let dx = rng.range(-26, 26)
                    let baseH = Game.terrainH(dx: dx, s: s)
                    let hgt = rng.range(10, 26)
                    let wdt = rng.range(2.5, 5)
                    let p = simd_float3(fr.pos.x + dx, baseH, fr.pos.z)
                    obstacles.append(.init(s: s, pos: p, scaleV: simd_float3(wdt, hgt, wdt), rotY: rng.range(0, .pi * 2), radius: wdt * 0.8, kind: .pillar))
                }
                s += rng.range(34, 60)
            } else if roll < 0.72 {
                // Arco sobre o corredor.
                let fr = Rail.frame(s)
                let halfW: Float = 26
                let hgt: Float = 30
                let p = simd_float3(fr.pos.x, 0, fr.pos.z)
                obstacles.append(.init(s: s, pos: p, scaleV: simd_float3(halfW, hgt, 4), rotY: 0, radius: 0, kind: .arch))
                s += rng.range(90, 150)
            } else {
                s += rng.range(16, 30)
            }
        }

        // Argolas de +1 vida: uma a cada ~150-220 unidades, dentro do corredor alcançável.
        var rs: Float = 170
        while rs < Rail.bossArenaS - 90 {
            let fr = Rail.frame(rs)
            let dx = rng.range(-13, 13)
            let dy = rng.range(-5, 9)
            rings.append(Ring(s: rs, pos: fr.pos + fr.right * dx + fr.up * dy))
            rs += rng.range(150, 220)
        }
        // Duas garantidas, centradas, na reta final antes do chefe.
        for fixed: Float in [2080, 2260] {
            let fr = Rail.frame(fixed)
            rings.append(Ring(s: fixed, pos: fr.pos + fr.right * rng.range(-6, 6) + fr.up * rng.range(0, 5)))
        }
    }

    // MARK: - Helpers de posição

    var shipS: Float { sCam + 16 }

    var shipPos: simd_float3 {
        let fr = Rail.frame(shipS)
        return fr.pos + fr.right * shipOffset.x + fr.up * shipOffset.y
    }

    var aimWorld: simd_float3 {
        let fr = Rail.frame(sCam + 55)
        return fr.pos + fr.right * aimOffset.x + fr.up * aimOffset.y
    }

    var bossPos: simd_float3 {
        let fr = Rail.frame(Rail.bossS)
        return fr.pos + fr.right * (20 * sin(bossT * 0.55)) + fr.up * (6 + 5 * sin(bossT * 1.05))
    }

    private func enemyPos(_ e: Enemy) -> simd_float3 {
        let fr = Rail.frame(e.anchorS)
        var p = fr.pos + fr.right * e.off.x + fr.up * e.off.y
        if e.kind == .fighter {
            if e.dive {
                p += fr.right * sin(time * 2.2 + e.off.z) * 5
            } else if e.mode == .dogfight {
                // Cruzando à frente do jogador: amplitude grande, sensação de dogfight.
                p += fr.right * sin(e.modeT * 1.9 + e.off.z) * 9
                p += fr.up * sin(e.modeT * 2.6 + e.off.z * 1.7) * 5
            } else {
                p += fr.right * sin(time * 1.3 + e.off.z) * 2.5
                p += fr.up * cos(time * 0.9 + e.off.z * 2.0) * 1.5
            }
        }
        return p
    }

    private func lookMatrix(pos: simd_float3, fwd: simd_float3, roll: Float = 0) -> simd_float4x4 {
        let f = simd_normalize(fwd)
        var r = simd_cross(simd_float3(0, 1, 0), f)
        if simd_length_squared(r) < 0.001 { r = simd_float3(1, 0, 0) }
        r = simd_normalize(r)
        var u = simd_cross(f, r)
        if roll != 0 {
            let c = cos(roll), s = sin(roll)
            let r2 = r * c + u * s
            let u2 = u * c - r * s
            r = r2; u = u2
        }
        return simd_float4x4(columns: (
            simd_float4(r, 0),
            simd_float4(u, 0),
            simd_float4(f, 0),
            simd_float4(pos, 1)
        ))
    }

    // MARK: - Log / banners

    private func log(_ s: String) {
        print("[GAME] \(s)")
        fflush(stdout)
    }

    private func banner(_ text: String, _ ttl: Float) {
        banners.append((text, ttl, ttl))
        log("BANNER \(text)")
    }

    // MARK: - Update

    func update(dt rawDt: Float, input: Input) {
        let dt = min(rawDt, 1.0 / 30.0)
        time += dt
        shake = max(0, shake - dt * 2.2)
        for i in banners.indices { banners[i].ttl -= dt }
        banners.removeAll { $0.ttl <= 0 }

        // Tela de título: mundo parado ao fundo, aguarda o jogador começar.
        if state == .title {
            if input.firing || input.restartKey || input.axisX != 0 || input.axisY != 0 {
                state = .playing
                banner("SETOR 1 — INÍCIO DA MISSÃO", 2.8)
                log("START")
            }
            return
        }

        if state == .victory || state == .gameOver {
            updateParticles(dt)
            if input.restartKey { reset() }
            if endT >= 0 {
                endT -= dt
                if endT < 0 {
                    log("EXIT state=\(state == .victory ? "VICTORY" : "GAME_OVER") score=\(score)")
                    exit(0)
                }
            }
            return
        }

        // Avanço do trilho (para na arena do chefe).
        if state == .playing {
            sCam += 38 * dt
            if sCam >= Rail.bossArenaS {
                sCam = Rail.bossArenaS
                state = .bossFight
                bossAlive = true
                banner("ALERTA — COURAÇADO INIMIGO À FRENTE", 3.0)
                log("BOSS_START")
            }
        } else {
            camDrift = sin(time * 0.45) * 6
        }

        spawnWaves()
        updatePlayer(dt: dt, input: input)
        updateRings(dt: dt)
        updateEnemies(dt: dt)
        updateBoss(dt: dt)
        updateBolts(dt: dt)
        updateParticles(dt)
        collide()

        if LaunchConfig.testGameOver && !testGameOverDone && time > 5 {
            testGameOverDone = true
            lives = 1
            invulnT = 0
            playerHit(force: true)
        }
    }

    private func updatePlayer(dt: Float, input: Input) {
        var ax = input.axisX
        var ay = input.axisY
        var firing = input.firing

        // Autopiloto (modo de teste): mira no alvo mais próximo e desvia de tiros.
        if LaunchConfig.autopilot {
            firing = true
            if let tgt = autopilotTarget() {
                let fr = Rail.frame(shipS)
                let d = tgt - shipPos
                ax = simd_clamp(simd_dot(d, fr.right) * 0.09, -1, 1)
                ay = simd_clamp(simd_dot(d, fr.up) * 0.09, -1, 1)
            }
            if barrelT < 0 && barrelCooldown <= 0 && enemyBoltNear(8) {
                startBarrel(dir: rng.float() < 0.5 ? -1 : 1)
            }
        }

        // Barrel roll: tecla dedicada (borda) ou duplo-toque lateral (via Input.onDoubleTap → startBarrel).
        let rollKey = input.rollKey
        if rollKey && !prevRollKey && barrelT < 0 && barrelCooldown <= 0 {
            startBarrel(dir: ax != 0 ? (ax > 0 ? 1 : -1) : 1)
        }
        prevRollKey = rollKey

        let targetVel = simd_float2(ax, ay) * 34
        let k: Float = 1 - exp(-9 * dt)
        shipVel = simd_mix(shipVel, targetVel, simd_float2(repeating: k))
        if barrelT < 0 { shipOffset += shipVel * dt } else { shipOffset += shipVel * dt * 0.35 }
        shipOffset.x = simd_clamp(shipOffset.x, -20, 20)
        shipOffset.y = simd_clamp(shipOffset.y, -11, 12)

        let aimTarget = shipOffset + simd_float2(ax, ay) * 9
        let ka: Float = 1 - exp(-11 * dt)
        aimOffset = simd_mix(aimOffset, aimTarget, simd_float2(repeating: ka))
        aimOffset.x = simd_clamp(aimOffset.x, -26, 26)
        aimOffset.y = simd_clamp(aimOffset.y, -14, 15)

        if barrelT >= 0 {
            barrelT += dt
            deflectBolts()
            if barrelT >= 0.5 { barrelT = -1; barrelCooldown = 0.25 }
        }
        barrelCooldown = max(0, barrelCooldown - dt)
        invulnT = max(0, invulnT - dt)

        // Colisão com o solo: empurra p/ cima e dana a nave.
        let groundH = Game.terrainH(dx: shipOffset.x, s: shipS)
        let fr = Rail.frame(shipS)
        let shipY = (fr.pos + fr.right * shipOffset.x + fr.up * shipOffset.y).y
        if shipY < groundH + 1.8 {
            shipOffset.y += (groundH + 1.8 - shipY) * 0.9
            playerHit()
        }

        // Fogo contínuo.
        fireCooldown -= dt
        if firing && fireCooldown <= 0 && barrelT < 0 {
            fireCooldown = 0.13
            firePlayerBolts()
        }
    }

    func startBarrel(dir: Float) {
        guard barrelT < 0 && barrelCooldown <= 0 else { return }
        barrelT = 0
        barrelDir = dir
        log("BARREL_ROLL dir=\(dir)")
    }

    private func firePlayerBolts() {
        let fr = Rail.frame(shipS)
        let sp = shipPos
        let target = aimWorld
        for side: Float in [-1.3, 1.3] {
            let origin = sp + fr.right * side + fr.up * -0.2
            let dir = simd_normalize(target - origin)
            bolts.append(Bolt(pos: origin, vel: dir * 150, life: 1.1, friendly: true))
        }
    }

    private func spawnWaves() {
        while nextWave < waves.count && sCam > waves[nextWave].s - 350 {
            let w = waves[nextWave]
            nextWave += 1
            spawnWave(w)
            banner("ONDA \(nextWave)/\(waves.count)", 2.0)
            log("WAVE \(nextWave) kind=\(w.kind) count=\(w.count)")
        }
    }

    private func spawnWave(_ w: WaveDef) {
        let s = w.s
        let groupStart = enemies.count
        func makeEnemy(_ x: Float, _ y: Float, hp: Int = 2, dive: Bool = false) -> Enemy {
            Enemy(anchorS: s, off: simd_float3(x, y, rng.range(0, 6)), hp: hp, kind: .fighter, dive: dive,
                  fireT: rng.range(1.2, 2.8), exitAt: rng.range(7, 11))
        }
        switch w.kind {
        case .vee:
            let offs: [simd_float2] = [[0, 7], [-5, 4], [5, 4], [-10, 1], [10, 1], [-15, -2], [15, -2], [-20, -5]]
            for i in 0..<min(w.count, offs.count) { enemies.append(makeEnemy(offs[i].x, offs[i].y)) }
        case .line:
            for i in 0..<w.count {
                let x = (Float(i) - Float(w.count - 1) / 2) * 6
                enemies.append(makeEnemy(x, 7))
            }
        case .circle:
            for i in 0..<w.count {
                let a = Float(i) / Float(w.count) * 2 * .pi
                enemies.append(makeEnemy(cos(a) * 11, 6 + sin(a) * 6))
            }
        case .dive:
            for i in 0..<w.count {
                let x = (Float(i) - Float(w.count - 1) / 2) * 8
                enemies.append(makeEnemy(x, 11 + Float(i % 2) * 3, hp: 1, dive: true))
            }
        case .mines:
            for i in 0..<w.count {
                enemies.append(Enemy(anchorS: s + Float(i) * 8,
                                     off: simd_float3(rng.range(-18, 18), rng.range(0, 12), rng.range(0, 6)),
                                     hp: 3, kind: .mine, dive: false, fireT: 999))
            }
        }
        // Um atirador por esquadrão (minas não atiram).
        if w.kind != .mines {
            let n = enemies.count - groupStart
            if n > 0 { enemies[groupStart + rng.int(n)].shooter = true }
        }
    }

    private func updateRings(dt: Float) {
        let curShipS = shipS
        for i in rings.indices where !rings[i].collected {
            // Cruzou o plano da argola neste frame?
            if prevShipS < rings[i].s && curShipS >= rings[i].s {
                if simd_distance(shipPos, rings[i].pos) < 5.2 {
                    rings[i].collected = true
                    lives = min(5, lives + 1)
                    shockwaves.append(Shockwave(pos: rings[i].pos, t: 0))
                    // Explosão dourada com partículas ao longo do aro.
                    for k in 0..<26 {
                        let a = Float(k) / 26 * 2 * .pi
                        let fr = Rail.frame(rings[i].s)
                        let edge = rings[i].pos + fr.right * (cos(a) * 4) + fr.up * (sin(a) * 4)
                        let life = rng.range(0.4, 0.9)
                        particles.append(Particle(pos: edge,
                                                  vel: simd_float3(cos(a), sin(a), 0.4) * rng.range(6, 14),
                                                  life: life, life0: life, size: rng.range(0.3, 0.55),
                                                  color: simd_float4(1.0, 0.85, 0.3, 1)))
                    }
                    banner("+1 VIDA", 1.5)
                    log("RING lives=\(lives)")
                }
            }
        }
        prevShipS = curShipS
        for i in shockwaves.indices { shockwaves[i].t += dt }
        shockwaves.removeAll { $0.t > 0.55 }
    }

    private func updateEnemies(dt: Float) {
        for i in enemies.indices {
            guard enemies[i].alive else { continue }
            enemies[i].flash = max(0, enemies[i].flash - dt * 6)
            enemies[i].modeT += dt

            if enemies[i].kind == .fighter && !enemies[i].dive {
                switch enemies[i].mode {
                case .approach:
                    // Aguarda o jogador se aproximar, depois engaja.
                    if enemies[i].anchorS - sCam < 110 {
                        enemies[i].mode = .dogfight
                        enemies[i].modeT = 0
                    }
                case .dogfight:
                    // Acompanha a velocidade do jogador, cruzando à frente — permanece na tela.
                    // (converge suavemente para a trilha de dogfight, sem teleporte)
                    let track = sCam + 55 + sin(enemies[i].modeT * 0.9 + enemies[i].off.z) * 28
                    let k: Float = 1 - exp(-2.5 * dt)
                    enemies[i].anchorS += (track - enemies[i].anchorS) * k
                    if enemies[i].modeT > enemies[i].exitAt {
                        enemies[i].mode = .exit
                        enemies[i].modeT = 0
                    }
                case .exit:
                    // Descola lateralmente e ultrapassa o jogador a uma distância segura.
                    enemies[i].anchorS -= 55 * dt
                    let side: Float = enemies[i].off.x >= 0 ? 1 : -1
                    enemies[i].off.x += side * 42 * dt
                    enemies[i].off.y += 9 * dt
                }
            } else if enemies[i].dive {
                enemies[i].anchorS -= 26 * dt
            }

            // Despawn ao passar da câmera.
            if enemies[i].anchorS < sCam - 18 {
                enemies[i].alive = false
                continue
            }

            // Fogo inimigo: apenas o atirador designado do esquadrão.
            if enemies[i].kind == .fighter && enemies[i].shooter {
                enemies[i].fireT -= dt
                let dist = enemies[i].anchorS - sCam
                if enemies[i].fireT <= 0 && dist > 8 && dist < 170 {
                    let dogfight = enemies[i].mode == .dogfight
                    enemies[i].fireT = dogfight ? rng.range(1.1, 2.1) : rng.range(1.7, 3.4)
                    let ep = enemyPos(enemies[i])
                    let lead = shipPos + simd_float3(shipVel.x, shipVel.y, 0) * (dist / 42 * 0.4)
                    let dir = simd_normalize(lead - ep)
                    bolts.append(Bolt(pos: ep, vel: dir * 44, life: 4.0, friendly: false))
                    if dogfight && rng.float() < 0.45 {
                        // Leque de 3 tiros durante o dogfight.
                        let fr = Rail.frame(enemies[i].anchorS)
                        for side: Float in [-0.12, 0.12] {
                            let d2 = simd_normalize(dir + fr.right * side)
                            bolts.append(Bolt(pos: ep, vel: d2 * 42, life: 4.0, friendly: false))
                        }
                    }
                }
            }
        }
        enemies.removeAll { !$0.alive }
    }

    private func updateBoss(dt: Float) {
        guard state == .bossFight else { return }
        bossT += dt
        bossFlash = max(0, bossFlash - dt * 5)

        if bossDeathT >= 0 {
            bossDeathT += dt
            // Explosões sequenciais no corpo do chefe.
            if Int(bossDeathT / 0.09) != Int((bossDeathT - dt) / 0.09) {
                let bp = bossPos + simd_float3(rng.range(-9, 9), rng.range(-3, 3), rng.range(-4, 4))
                explode(at: bp, scale: rng.range(0.8, 1.6), warm: true)
            }
            if bossDeathT > 2.8 {
                bossDeathT = -1
                state = .victory
                log("VICTORY score=\(score) time=\(Int(time))s")
                if LaunchConfig.exitOnEnd { endT = 1.5 }
            }
            return
        }

        guard bossAlive else { return }
        bossAttackT += dt
        let cycle: Float = bossHP < bossMaxHP / 2 ? 3.4 : 4.2
        let phase = Int(bossAttackT / cycle) % 3
        if phase != bossLastPhase {
            bossLastPhase = phase
            bossFired.removeAll()
        }
        let t = bossAttackT.truncatingRemainder(dividingBy: cycle)
        let bp = bossPos
        let toPlayer = simd_normalize(shipPos - bp)
        let fr = Rail.frame(Rail.bossS)

        switch phase {
        case 0: // Leques mirados: 4 salvas de 7 tiros.
            for (idx, fireAt) in [Float(0.15), 0.55, 0.95, 1.35].enumerated() where t >= fireAt && !bossFired.contains(idx) {
                bossFired.insert(idx)
                for j in -3...3 {
                    let dir = simd_normalize(toPlayer + fr.right * (Float(j) * 0.075) + fr.up * (Float(abs(j)) * -0.015))
                    bolts.append(Bolt(pos: bp + dir * 6, vel: dir * 46, life: 5, friendly: false))
                }
            }
        case 1: // Anéis duplos defasados.
            for (idx, fireAt, offset) in [(10, Float(0.25), Float(0)), (11, 1.05, Float.pi / 30)] where t >= fireAt && !bossFired.contains(idx) {
                bossFired.insert(idx)
                for j in 0..<30 {
                    let a = Float(j) / 30 * 2 * .pi + offset
                    let dir = simd_normalize(fr.right * cos(a) + fr.up * sin(a))
                    bolts.append(Bolt(pos: bp + dir * 8, vel: dir * 28, life: 6, friendly: false))
                }
                log("BOSS_RING")
            }
        default: // Espiral contínua + esquadrão de escolta.
            if t >= 0.3 && !bossFired.contains(20) {
                bossFired.insert(20)
                for j in -1...1 {
                    enemies.append(Enemy(anchorS: sCam + 95, off: simd_float3(Float(j) * 9, 8 + Float(abs(j)) * 3, rng.range(0, 6)), hp: 2, kind: .fighter, dive: true, fireT: rng.range(1, 2), shooter: j == 0))
                }
                log("BOSS_MINIONS")
            }
            // Espiral bullet hell: emissão contínua girando durante toda a fase.
            let step = Int(t / 0.085)
            if !bossFired.contains(1000 + step) {
                bossFired.insert(1000 + step)
                let a = Float(step) * 0.55
                let dir = simd_normalize(fr.right * cos(a) + fr.up * sin(a))
                bolts.append(Bolt(pos: bp + dir * 7, vel: dir * 30, life: 6, friendly: false))
                // Braço oposto na segunda metade da vida.
                if bossHP < bossMaxHP / 2 {
                    let dir2 = simd_normalize(fr.right * cos(a + .pi) + fr.up * sin(a + .pi))
                    bolts.append(Bolt(pos: bp + dir2 * 7, vel: dir2 * 30, life: 6, friendly: false))
                }
            }
        }
    }

    private func updateBolts(dt: Float) {
        for i in bolts.indices {
            bolts[i].pos += bolts[i].vel * dt
            bolts[i].life -= dt
        }
        bolts.removeAll { b in
            if b.life <= 0 { return true }
            // Terreno.
            let dx = b.pos.x - Rail.position(b.pos.z).x
            if b.pos.y < Game.terrainH(dx: dx, s: b.pos.z) + 0.3 { return true }
            if b.pos.z > Rail.bossS + 120 { return true }
            return false
        }
    }

    private func updateParticles(_ dt: Float) {
        for i in particles.indices {
            particles[i].pos += particles[i].vel * dt
            particles[i].vel.y -= 9 * dt
            particles[i].life -= dt
        }
        particles.removeAll { $0.life <= 0 }
        if particles.count > 700 {
            particles.removeFirst(particles.count - 700)
        }
    }

    // MARK: - Colisões

    private func collide() {
        let sp = shipPos

        // Tiros do jogador × inimigos / obstáculos / chefe.
        for bi in bolts.indices where bolts[bi].friendly {
            var hit = false
            for ei in enemies.indices where enemies[ei].alive {
                let r: Float = enemies[ei].kind == .mine ? 2.0 : 2.6
                if simd_distance(bolts[bi].pos, enemyPos(enemies[ei])) < r {
                    enemies[ei].hp -= 1
                    enemies[ei].flash = 1
                    hit = true
                    if enemies[ei].hp <= 0 {
                        enemies[ei].alive = false
                        let val = enemies[ei].kind == .mine ? 150 : 100
                        score += val
                        explode(at: enemyPos(enemies[ei]), scale: enemies[ei].kind == .mine ? 1.2 : 1.0, warm: true)
                        log("KILL \(enemies[ei].kind == .mine ? "mine" : "fighter") score=\(score)")
                    }
                    break
                }
            }
            if hit { bolts[bi].life = 0; continue }

            // Chefe.
            if state == .bossFight && bossAlive {
                let bp = bossPos
                let toPlayer = simd_normalize(shipPos - bp)
                let core = bp + toPlayer * 5.8
                if simd_distance(bolts[bi].pos, core) < 3.2 {
                    damageBoss(4)
                    bolts[bi].life = 0
                    continue
                } else if simd_distance(bolts[bi].pos, bp) < 11 {
                    damageBoss(1)
                    bolts[bi].life = 0
                    continue
                }
            }

            // Rochas são destrutíveis (cenário — pilares/arcos — não).
            for oi in obstacles.indices where obstacles[oi].kind == .rock && !obstacles[oi].destroyed && abs(obstacles[oi].s - bolts[bi].pos.z) < 30 {
                if simd_distance(bolts[bi].pos, obstacles[oi].pos) < obstacles[oi].radius {
                    obstacles[oi].hp -= 1
                    bolts[bi].life = 0
                    if obstacles[oi].hp <= 0 {
                        obstacles[oi].destroyed = true
                        score += 50
                        explode(at: obstacles[oi].pos, scale: obstacles[oi].radius * 0.45, warm: false)
                        log("ROCK_DOWN score=\(score)")
                    } else {
                        sparks(at: bolts[bi].pos, count: 4)
                    }
                    break
                }
            }
        }

        // Tiros inimigos × jogador.
        for bi in bolts.indices where !bolts[bi].friendly {
            if simd_distance(bolts[bi].pos, sp) < 1.8 {
                bolts[bi].life = 0
                playerHit()
            }
        }

        // Jogador × obstáculos (apenas asteroides e cenário colidem).
        if invulnT <= 0 && barrelT < 0 {
            for o in obstacles where abs(o.s - shipS) < 12 && !o.destroyed {
                switch o.kind {
                case .rock:
                    if simd_distance(o.pos, sp) < o.radius + 1.2 { playerHit() }
                case .pillar:
                    let d = simd_float2(o.pos.x - sp.x, o.pos.z - sp.z)
                    if simd_length(d) < o.radius + 1.2 && sp.y < o.pos.y + o.scaleV.y { playerHit() }
                case .arch:
                    for side: Float in [-1, 1] {
                        let legX = o.pos.x + side * o.scaleV.x
                        let d = simd_float2(legX - sp.x, o.pos.z - sp.z)
                        if simd_length(d) < o.scaleV.x * 0.12 + 1.4 && sp.y < o.scaleV.y { playerHit() }
                    }
                }
            }
        }

        bolts.removeAll { $0.life <= 0 }
    }

    private func damageBoss(_ dmg: Int) {
        guard bossAlive else { return }
        bossHP -= dmg
        bossFlash = 1
        score += 10
        if bossHP % 30 < dmg { log("BOSS_HP \(max(0, bossHP))/\(bossMaxHP)") }
        if bossHP <= 0 {
            bossHP = 0
            bossAlive = false
            bossDeathT = 0
            score += 5000
            shake = 2.0
            explode(at: bossPos, scale: 2.4, warm: true)
            log("BOSS_DOWN score=\(score)")
        }
    }

    private func playerHit(force: Bool = false) {
        guard state == .playing || state == .bossFight else { return }
        if LaunchConfig.godmode { return }
        if !force && (invulnT > 0 || barrelT >= 0) { return }
        lives -= 1
        shake = 1.4
        explode(at: shipPos, scale: 0.9, warm: true)
        log("PLAYER_HIT lives=\(lives)")
        if lives <= 0 {
            lives = 0
            explode(at: shipPos, scale: 2.2, warm: true)
            state = .gameOver
            log("GAME_OVER score=\(score) time=\(Int(time))s")
            if LaunchConfig.exitOnEnd { endT = 1.5 }
        } else {
            invulnT = 2.4
        }
    }

    /// Barrel roll desvia tiros inimigos próximos.
    private func deflectBolts() {
        let sp = shipPos
        for bi in bolts.indices where !bolts[bi].friendly {
            if simd_distance(bolts[bi].pos, sp) < 6 {
                sparks(at: bolts[bi].pos, count: 6)
                bolts[bi].life = 0
            }
        }
    }

    // MARK: - Efeitos

    private func explode(at p: simd_float3, scale: Float, warm: Bool) {
        shake = min(2, shake + 0.35 * scale)
        let n = Int(20 * scale)
        for _ in 0..<n {
            var dir = simd_float3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-1, 1))
            dir = simd_normalize(dir + simd_float3(0.001, 0, 0))
            let spd = rng.range(5, 17) * scale
            let heat = rng.float()
            let col: simd_float4 = warm
                ? simd_float4(1.0, 0.45 + 0.5 * heat, 0.15 * heat, 1)
                : simd_float4(0.6 + 0.4 * heat, 0.7 + 0.3 * heat, 1.0, 1)
            let life = rng.range(0.45, 1.0) * (0.6 + scale * 0.5)
            particles.append(Particle(pos: p, vel: dir * spd, life: life, life0: life, size: rng.range(0.3, 0.8) * scale, color: col))
        }
    }

    private func sparks(at p: simd_float3, count: Int) {
        for _ in 0..<count {
            var dir = simd_float3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-1, 1))
            dir = simd_normalize(dir + simd_float3(0.001, 0, 0))
            let life = rng.range(0.15, 0.4)
            particles.append(Particle(pos: p, vel: dir * rng.range(4, 12), life: life, life0: life, size: 0.25, color: simd_float4(1, 0.9, 0.4, 1)))
        }
    }

    // MARK: - Autopiloto (testes automatizados)

    private func autopilotTarget() -> simd_float3? {
        var best: simd_float3?
        var bestD = Float.greatestFiniteMagnitude
        for e in enemies where e.alive {
            let d = e.anchorS - sCam
            if d > 6 && d < 130 && d < bestD {
                bestD = d
                best = enemyPos(e)
            }
        }
        if best == nil, state == .bossFight, bossAlive {
            best = bossPos + simd_normalize(shipPos - bossPos) * 5.8
        }
        // Sem inimigos por perto, busca a argola mais próxima à frente.
        if best == nil {
            var bestD = Float.greatestFiniteMagnitude
            for ring in rings where !ring.collected {
                let d = ring.s - sCam
                if d > 6 && d < 100 && d < bestD { bestD = d; best = ring.pos }
            }
        }
        return best
    }

    private func enemyBoltNear(_ r: Float) -> Bool {
        let sp = shipPos
        for b in bolts where !b.friendly {
            if simd_distance(b.pos, sp) < r { return true }
        }
        return false
    }

    // MARK: - Câmera / FrameParams

    func frameParams(aspect: Float) -> FrameParams {
        let camF = Rail.frame(sCam)
        var camPos = camF.pos + camF.right * (shipOffset.x * 0.22 + camDrift) + camF.up * (shipOffset.y * 0.18)
        let sh = shake * shake
        camPos += camF.right * (Game.vnoise(time * 31, 3.7) - 0.5) * sh * 1.6
        camPos += camF.up * (Game.vnoise(time * 29, 9.1) - 0.5) * sh * 1.6
        let lookF = Rail.frame(sCam + 40)
        let look = lookF.pos + lookF.right * (shipOffset.x * 0.55 + camDrift * 0.6) + lookF.up * (shipOffset.y * 0.5)
        let view = simd_float4x4.lookAt(eye: camPos, center: look, up: camF.up)
        let proj = simd_float4x4.perspective(fovY: 1.13, aspect: aspect, near: 0.5, far: 1200)
        var p = FrameParams()
        p.viewProj = proj * view
        p.invViewProj = simd_inverse(p.viewProj)
        p.cameraPos = camPos
        p.time = time
        // Câmera ortográfica da luz (shadow map) centrada à frente do jogador.
        let L = -simd_normalize(p.lightDir)
        let focus = camPos + camF.fwd * 70
        let lightEye = focus + L * 180
        let lightView = simd_float4x4.lookAt(eye: lightEye, center: focus, up: simd_float3(0, 1, 0))
        p.lightViewProj = simd_float4x4.ortho(left: -85, right: 85, bottom: -85, top: 85, near: 1, far: 400) * lightView
        return p
    }

    // MARK: - Render

    func render(_ r: Renderer) {
        let g = r.geometry

        // Terreno (vértices já em mundo).
        r.draw(g.range("terrain"), model: matrix_identity_float4x4, color: simd_float4(1, 1, 1, 1),
               detail: 1.0, specular: 0.05, specPow: 6, rim: 0.0)

        // Obstáculos próximos.
        for o in obstacles where o.s > sCam - 80 && o.s < sCam + 430 && !o.destroyed {
            let model = simd_float4x4.translation(o.pos) * simd_float4x4.rotationY(o.rotY) * simd_float4x4.scale(o.scaleV)
            switch o.kind {
            case .rock: r.draw(g.range("rock"), model: model, color: simd_float4(1, 1, 1, 1), detail: 0.6, specular: 0.12, specPow: 10, rim: 0.15)
            case .pillar: r.draw(g.range("pillar"), model: model, color: simd_float4(1, 1, 1, 1))
            case .arch: r.draw(g.range("arch"), model: model, color: simd_float4(1, 1, 1, 1))
            }
        }

        // Inimigos.
        for e in enemies where e.alive {
            let p = enemyPos(e)
            let fwd = simd_normalize(shipPos - p)
            switch e.kind {
            case .fighter:
                let model = lookMatrix(pos: p, fwd: fwd, roll: sin(time * 1.3 + e.off.z) * 0.35) * simd_float4x4.scale(simd_float3(repeating: 1.1))
                let tint: simd_float4 = e.shooter ? simd_float4(1.0, 0.32, 0.28, 1) : simd_float4(1, 1, 1, 1)
                r.draw(g.range("fighter"), model: model, color: tint, emissive: e.shooter ? 0.25 : 0, flash: e.flash)
            case .mine:
                let pulse = 1 + 0.12 * sin(time * 6 + e.off.z)
                let model = simd_float4x4.translation(p) * simd_float4x4.rotationY(time * 0.8 + e.off.z) * simd_float4x4.scale(simd_float3(repeating: 1.4 * pulse))
                r.draw(g.range("mine"), model: model, color: simd_float4(1, 1, 1, 1), emissive: 0.15 + 0.2 * (0.5 + 0.5 * sin(time * 6 + e.off.z)), flash: e.flash)
            }
        }

        // Chefe.
        if state == .bossFight && (bossAlive || bossDeathT >= 0) {
            let bp = bossPos
            let toPlayer = simd_normalize(shipPos - bp)
            var sink = simd_float3(0, 0, 0)
            var roll: Float = 0
            if bossDeathT >= 0 {
                sink = simd_float3(0, -bossDeathT * 3.5, 0)
                roll = bossDeathT * 0.35
            }
            let model = lookMatrix(pos: bp + sink, fwd: toPlayer, roll: roll)
            r.draw(g.range("boss"), model: model, color: simd_float4(1, 1, 1, 1), flash: bossFlash)
            if bossAlive {
                let core = bp + toPlayer * 5.8
                let pulse = 2.6 * (1 + 0.15 * sin(time * 5))
                let cm = simd_float4x4.translation(core) * simd_float4x4.scale(simd_float3(repeating: pulse))
                r.draw(g.range("bossCore"), model: cm, color: simd_float4(1, 1, 1, 1), emissive: 1.4, noFog: true)
            }
        }

        // Nave do jogador (some no game over).
        if state != .gameOver || lives > 0 {
            let fr = Rail.frame(shipS)
            let sp = shipPos
            var rollAngle = -shipVel.x * 0.045
            var blinkFlash: Float = 0
            if barrelT >= 0 {
                let p = min(1, barrelT / 0.5)
                rollAngle += barrelDir * 2 * .pi * (1 - pow(1 - p, 3))
            } else if invulnT > 0 {
                blinkFlash = sin(time * 42) > 0 ? 0.85 : 0
            }
            var model = lookMatrix(pos: sp, fwd: fr.fwd, roll: rollAngle)
            model = model * simd_float4x4.rotationY(-shipVel.x * 0.017) * simd_float4x4.rotationX(shipVel.y * 0.012)
            r.draw(g.range("ship"), model: model, color: simd_float4(1, 1, 1, 1), flash: blinkFlash)
            // Brilho dos motores: presos à matriz da nave (acompanham roll/banking).
            let glowPulse = 1 + 0.2 * sin(time * 31)
            for side: Float in [-1.15, 1.15] {
                let gm = model * simd_float4x4.translation(simd_float3(side, 0, -2.35))
                    * simd_float4x4.scale(simd_float3(0.55, 0.55, 1.0) * glowPulse)
                r.draw(g.range("engineGlow"), model: gm, color: simd_float4(0.4, 0.7, 1, 1), emissive: 1.2, noFog: true, alpha: 0.55, additive: true)
            }
        }

        // Argolas (girando, brilho dourado).
        for ring in rings where !ring.collected && ring.s > sCam - 40 && ring.s < sCam + 380 {
            let bob = sin(time * 1.8 + ring.s * 0.1) * 0.5
            let fr = Rail.frame(ring.s)
            let p = ring.pos + fr.up * bob
            let model = simd_float4x4.translation(p) * simd_float4x4.rotationZ(time * 1.3)
            r.draw(g.range("ring"), model: model, color: simd_float4(1, 1, 1, 1), emissive: 0.85)
            // Halo aditivo suave para legibilidade à distância.
            let halo = simd_float4x4.translation(p) * simd_float4x4.scale(simd_float3(repeating: 1.15 + 0.1 * sin(time * 4)))
            r.draw(g.range("ring"), model: halo, color: simd_float4(1, 0.8, 0.3, 1), emissive: 0.6, noFog: true, alpha: 0.35, additive: true)
        }

        // Ondas de choque da coleta (expandem e somem).
        for w in shockwaves {
            let k = w.t / 0.55
            let model = simd_float4x4.translation(w.pos) * simd_float4x4.scale(simd_float3(repeating: 1 + k * 5))
            r.draw(g.range("ring"), model: model, color: simd_float4(1, 0.9, 0.4, 1), emissive: 1.6, noFog: true, alpha: (1 - k) * 0.9, additive: true)
        }

        // Tiros.
        for b in bolts {
            let model = lookMatrix(pos: b.pos, fwd: simd_normalize(b.vel))
            if b.friendly {
                r.draw(g.range("bolt"), model: model, color: simd_float4(0.55, 1, 0.65, 1), emissive: 1.7, noFog: true, additive: true)
            } else {
                let s: Float = 1.0
                r.draw(g.range("enemyBolt"), model: model * simd_float4x4.scale(simd_float3(repeating: s)), color: simd_float4(1, 0.4, 0.85, 1), emissive: 1.9, noFog: true, additive: true)
            }
        }

        // Partículas.
        for p in particles {
            let k = p.life / p.life0
            let model = simd_float4x4.translation(p.pos) * simd_float4x4.scale(simd_float3(repeating: p.size * (0.5 + k)))
            r.draw(g.range("particle"), model: model, color: p.color, emissive: 1.4, noFog: true, alpha: k, additive: true)
        }

        // Retícula (billboard na profundidade da mira).
        if state == .playing || state == .bossFight {
            let camF = Rail.frame(sCam)
            let aw = aimWorld
            let pulse: Float = 1.15 + 0.1 * sin(time * 8)
            let model = simd_float4x4(columns: (
                simd_float4(camF.right, 0),
                simd_float4(camF.up, 0),
                simd_float4(camF.fwd, 0),
                simd_float4(aw, 1)
            )) * simd_float4x4.scale(simd_float3(repeating: pulse))
            r.draw(g.range("reticle"), model: model, color: simd_float4(0.45, 1, 0.55, 1), emissive: 1.5, noFog: true, alpha: 0.95, additive: true)
        }
    }

    // MARK: - HUD

    var hudScore: Int { score }
    var hudLives: Int { lives }
    var hudState: String {
        switch state {
        case .victory: return "victory"
        case .gameOver: return "gameOver"
        case .title: return "title"
        default: return "playing"
        }
    }
    var hudProgress: Float { min(1, sCam / Rail.bossArenaS) }
    var hudBossFraction: Float? {
        guard state == .bossFight else { return nil }
        return Float(bossHP) / Float(bossMaxHP)
    }
    var hudBanners: [(String, Float)] { banners.map { ($0.text, $0.ttl / $0.ttl0) } }
}
