; Instalador do beleleutify. Compile com: ISCC /DExePath=caminho\beleleutify.exe installer.iss
#ifndef ExePath
  #define ExePath "beleleutify.exe"
#endif

[Setup]
AppName=beleleutify
AppVersion=1.2.0
AppPublisher=beleleeu
DefaultDirName={autopf}\beleleutify
DefaultGroupName=beleleutify
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputBaseFilename=beleleutify-setup
Compression=lzma2
SolidCompression=yes
UninstallDisplayIcon={app}\beleleutify.exe
WizardStyle=modern
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"

[Tasks]
Name: "desktopicon"; Description: "Criar atalho na Área de Trabalho"; Flags: unchecked
Name: "deps"; Description: "Instalar mpv, yt-dlp e Node.js (necessários para tocar; usa o winget)"

[Files]
Source: "{#ExePath}"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\beleleutify"; Filename: "{app}\beleleutify.exe"
Name: "{autodesktop}\beleleutify"; Filename: "{app}\beleleutify.exe"; Tasks: desktopicon

[Run]
Filename: "winget"; Parameters: "install -e --id shinchiro.mpv --accept-source-agreements --accept-package-agreements"; Tasks: deps; Flags: runhidden waituntilterminated; StatusMsg: "Instalando mpv..."
Filename: "winget"; Parameters: "install -e --id yt-dlp.yt-dlp --accept-source-agreements --accept-package-agreements"; Tasks: deps; Flags: runhidden waituntilterminated; StatusMsg: "Instalando yt-dlp..."
Filename: "winget"; Parameters: "install -e --id OpenJS.NodeJS --accept-source-agreements --accept-package-agreements"; Tasks: deps; Flags: runhidden waituntilterminated; StatusMsg: "Instalando Node.js..."
Filename: "{app}\beleleutify.exe"; Description: "Abrir o beleleutify"; Flags: nowait postinstall skipifsilent
