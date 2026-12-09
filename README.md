# beleleutify

Player leve para ouvir **áudio do YouTube sem anúncios** no Windows. Não abre o site nem o vídeo — toca só o melhor áudio, usando [mpv](https://mpv.io) + [yt-dlp](https://github.com/yt-dlp/yt-dlp).

## O que tem na pasta

| Arquivo | O que é |
|---|---|
| `gui.ps1` | Interface gráfica (PowerShell/WinForms): busca, lista, Anterior/Pausar/Próxima, volume e modo **Rádio**. Versão principal. |
| `beleleutify.cmd` | Versão só de terminal, bem mais leve (só o mpv). |
| `main.c` | Versão em C nativa (a mais leve). Compila com `build.bat`, mas alguns antivírus apagam o `.exe` como falso positivo. |
| `build.bat` | Compila o `main.c` com o MSVC do Visual Studio. |

## Requisitos

Instale uma vez (precisa do [winget](https://learn.microsoft.com/windows/package-manager/winget/)):

```powershell
winget install shinchiro.mpv
winget install yt-dlp.yt-dlp
```

O yt-dlp usa o **Node.js** para extrair o link, então tenha o Node instalado (`winget install OpenJS.NodeJS`).

## Como usar (interface gráfica)

```powershell
powershell -STA -ExecutionPolicy Bypass -File gui.ps1
```

1. Digite o nome da música (ou cole um link/playlist do YouTube) e aperte **Enter**.
2. Dê **dois cliques** num resultado para tocar. A partir dele, segue a lista na ordem.
3. Marque **Rádio** e dê dois cliques numa música: ele vai emendando outras parecidas (o "Mix" do YouTube, tipo o rádio do Spotify).

**Controles:** botões Anterior / Pausar / Próxima e a barra de volume.

Dica: busca curta acha melhor (`tim maia ela partiu` em vez da frase inteira).

## Versão terminal

```powershell
.\beleleutify.cmd
```

Digite a música ou cole um link; dentro do mpv, `espaço` pausa, `9`/`0` mudam o volume, `q` passa para a próxima.

## Observações

- Anúncio falado pelo próprio criador do vídeo continua, porque faz parte do áudio.
- Se parar de funcionar, atualize o yt-dlp: `winget upgrade yt-dlp.yt-dlp`.
