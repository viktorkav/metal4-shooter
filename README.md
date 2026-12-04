# Metal 4 Shooter — Star Kimi K3

> Faz parte da [base de IA do ViktorKav](https://github.com/viktorkav/ia), com prompts, skills e projetos inteiros para usar como ponto de partida.

Shooter de nave para macOS do canal [ViktorKav](https://www.youtube.com/@vkav), escrito em Swift com renderer nativo em Metal 4. Tem cenário procedural, esquadrões de inimigos, tiros, barrel roll e um chefe.

O jogo nasceu no experimento com o Kimi K3. Esta versão inclui a nave criada no Tripo Smart Mesh P2.0 e a integração feita com o GPT-6 Astra na sessão de 09/10/2026, para o vídeo **“Tripo: pedi uma nave pra colocar no meu jogo”**.

## Requisitos

- macOS 26 ou superior.
- GPU com suporte a Metal 4. Validação desta publicação feita em um Mac com Apple M4 Max.
- Xcode com SDK do macOS 26 ou superior e Swift 6.2 ou superior. Validação feita com Xcode 27 beta.

O projeto usa Swift Package Manager e frameworks do macOS, sem dependências externas. O modelo GLB e sua textura já estão incluídos em `Sources/StarFox/Resources/Ships/player.glb`.

## Compilar e jogar

```sh
git clone https://github.com/viktorkav/metal4-shooter.git
cd metal4-shooter

# Ajuste o caminho se o seu Xcode estiver instalado em outro lugar.
DEVELOPER_DIR=/Applications/Xcode.app ./make_app.sh -c release
open StarFox.app
```

Se você usa o Xcode beta, troque o caminho por `/Applications/Xcode-beta.app`. O script também usa esse caminho por padrão quando `DEVELOPER_DIR` não está definido.

O `.app` gerado inclui o modelo e a textura; pode ser movido para outra pasta e executado sem a árvore de fontes. É uma compilação local, sem assinatura de distribuição ou notarização.

Para executar diretamente pelo SwiftPM:

```sh
DEVELOPER_DIR=/Applications/Xcode.app swift run StarFox
```

## Controles

| Tecla | Ação |
|---|---|
| Setas ou WASD | Mover a nave |
| Espaço | Iniciar a partida e atirar |
| Z ou Shift | Barrel roll |
| Duplo toque para esquerda/direita | Barrel roll para esse lado |
| R | Reiniciar após vitória ou derrota |
| ⌘Q | Sair |

## Testes

```sh
DEVELOPER_DIR=/Applications/Xcode.app swift test
```

Os testes existentes verificam o importador GLB, o arquivo real da nave, a textura, as dimensões, o pivô, a orientação e os pontos dos motores.

Para uma captura com o renderer do jogo:

```sh
DEVELOPER_DIR=/Applications/Xcode.app swift run StarFox \
  --autopilot --godmode --seed 20261005 \
  --snapshot /tmp/metal4-shooter.ppm --frames 120
```

O modo `--snapshot` escreve **PPM/P6**. Outras opções do executável: `--autopilot`, `--godmode`, `--seed N`, `--exit-on-end` e `--test-gameover`.

## Código e nave

- `Game.swift`, `Rail.swift` e `Input.swift`: jogo, cenário e controles.
- `Renderer.swift` e `Shaders.swift`: renderer Metal 4, sombras e bloom.
- `GLBMeshLoader.swift` e `PlayerShipAsset.swift`: importação e calibração da nave.
- `HUD.swift`, `GameView.swift` e `AppDelegate.swift`: interface e janela do macOS.
- [Detalhes da integração da nave](docs/player-ship.md): formato suportado, escala, pivô, motores e textura.

O importador atende ao modelo estático desta demonstração; não cobre cenas glTF arbitrárias, animação, skinning ou compressão. A iluminação continua sendo a do jogo.

## Versão original

A tag [`shooter-original`](https://github.com/viktorkav/metal4-shooter/tree/shooter-original) preserva o shooter com a nave procedural, antes da integração com o Tripo.

```sh
git switch --detach shooter-original
DEVELOPER_DIR=/Applications/Xcode.app ./make_app.sh
open StarFox.app
```

Para voltar à versão com a nave do Tripo, use `git switch main`.
