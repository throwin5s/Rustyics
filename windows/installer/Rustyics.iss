; The Rustyics installer.
;
; Built on Windows by .github/workflows/windows.yml:
;   ISCC.exe /DAppVersion=<version> /DSourceExe=<Rustyics.exe> /DOutputDir=<dist> Rustyics.iss
;
; It installs the one executable that is the whole app, adds a Start Menu entry
; (and an optional desktop icon), and registers an uninstaller in Settings >
; Apps. Projects and the recovered session live in %APPDATA%\Rustyics and are
; deliberately left alone by both installing and uninstalling.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceExe
  #define SourceExe "..\target\release\Rustyics.exe"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif

[Setup]
; The AppId is what makes an upgrade an upgrade rather than a second copy.
AppId={{5D2A6E43-6B2F-4F5E-9A63-2C7B1D8E4F10}
AppName=Rustyics
AppVersion={#AppVersion}
AppVerName=Rustyics {#AppVersion}
AppPublisher=Rustyics
AppPublisherURL=https://github.com/throwin5s/Rustyics
AppSupportURL=https://github.com/throwin5s/Rustyics/issues
AppUpdatesURL=https://github.com/throwin5s/Rustyics/releases
DefaultDirName={autopf}\Rustyics
DefaultGroupName=Rustyics
DisableProgramGroupPage=yes
OutputDir={#OutputDir}
OutputBaseFilename=Rustyics-Setup-{#AppVersion}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
MinVersion=10.0
UninstallDisplayIcon={app}\Rustyics.exe
UninstallDisplayName=Rustyics
; An upgrade replaces Rustyics.exe, so a running copy has to go first. Projects
; are already saved in %APPDATA% by the app, so closing it loses nothing.
CloseApplications=yes
RestartApplications=no
PrivilegesRequired=admin

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceExe}"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\README.md"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\Rustyics"; Filename: "{app}\Rustyics.exe"
Name: "{group}\Rustyics on GitHub"; Filename: "https://github.com/throwin5s/Rustyics"
Name: "{autodesktop}\Rustyics"; Filename: "{app}\Rustyics.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\Rustyics.exe"; Description: "{cm:LaunchProgram,Rustyics}"; Flags: nowait postinstall skipifsilent
