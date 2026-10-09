import Cocoa

guard #available(macOS 26.0, *) else {
    fatalError("Este jogo requer macOS 26+ (Metal 4).")
}

// Flags:
//   --snapshot <png> [--frames N]  renderiza offscreen e salva PNG no frame N (verificação)
//   --autopilot                    IA joga sozinha (teste de ponta a ponta)
//   --godmode                      invencível
//   --exit-on-end                  sai do processo ao chegar em vitória/game over
//   --test-gameover                força game over aos 5s (testa o caminho de derrota)
//   --seed N                       seed do nível procedural
var snapshotPath: String?
var snapshotFrame = 90
var args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    snapshotPath = args[i + 1]
}
if let i = args.firstIndex(of: "--frames"), i + 1 < args.count, let n = Int(args[i + 1]) {
    snapshotFrame = n
}
if let i = args.firstIndex(of: "--seed"), i + 1 < args.count, let n = UInt32(args[i + 1]) {
    LaunchConfig.seed = n
}
LaunchConfig.autopilot = args.contains("--autopilot")
LaunchConfig.godmode = args.contains("--godmode")
LaunchConfig.exitOnEnd = args.contains("--exit-on-end")
LaunchConfig.testGameOver = args.contains("--test-gameover")

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.activate(ignoringOtherApps: true)
app.run()
