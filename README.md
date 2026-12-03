# MonitorBar

App de barra de menus para macOS que mostra CPU e memória em uso. Ao clicar, abre um painel com:

- CPU (usuário, sistema, load) e memória (apps, fixa, comprimida, cache) com a pressão de memória
- swap em uso e tempo ligado
- processos ordenados por CPU ou memória, agrupados por app ou não
- encerrar (SIGTERM / pedido normal ao app) ou forçar (SIGKILL) o item selecionado, com confirmação

A lista de processos vem do `/usr/bin/top`, que enxerga também os processos de root; ela só é coletada
enquanto o painel está aberto. O número da barra usa as APIs do kernel e custa quase nada.

## Build

```sh
./build.sh            # gera build/MonitorBar.app
./build.sh --install  # copia para ~/Applications e abre
```

O ícone do app (`Resources/AppIcon.icns`) é desenhado por código em `Tools/make-icon.swift`, sem
imagem de terceiros. Para gerar de novo depois de mudar o desenho:

```sh
./Tools/make-icns.sh
```

Diagnóstico sem interface:

```sh
build/MonitorBar.app/Contents/MacOS/MonitorBar --dump
build/MonitorBar.app/Contents/MacOS/MonitorBar --preview <pasta>   # gera PNGs do ícone e do painel
```
