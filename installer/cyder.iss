; Inno Setup script for Waveform, called Cyder up to 0.15.0. The AppId, the exe, the install folder and the
; download names stay "cyder": copies already installed update through them.
; Build: powershell flutter_app\tool\build-windows.ps1, then
;   iscc installer\cyder.iss
; Output: installer\Output\cyder-setup-<version>.exe

#define AppName "Waveform"
; A nightly build passes its own: iscc /DAppVersion=0.2.34-nightly.20261110
#ifndef AppVersion
  #define AppVersion "0.17.0"
#endif
#define AppExe "cyder.exe"
#define BinDir "..\flutter_app\dist"

[Setup]
AppId={{6F1B2C4E-8A3D-4F7B-9C21-5D8E0A7B3C19}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=GabrielSantos23
AppPublisherURL=https://github.com/GabrielSantos23/Waveform
AppSupportURL=https://github.com/GabrielSantos23/Waveform/issues
DefaultDirName={autopf}\cyder
DefaultGroupName={#AppName}
UsePreviousGroup=no
DisableProgramGroupPage=yes
; Per-user install by default (no UAC prompt); the user can pick all-users instead.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputBaseFilename=cyder-setup-{#AppVersion}
Compression=lzma2/ultra
SolidCompression=yes
WizardStyle=modern
SetupIconFile=..\flutter_app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
CloseApplications=yes

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#BinDir}\{#AppExe}"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\README.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion

[InstallDelete]
; Shortcuts under the old name.
Type: files; Name: "{autoprograms}\cyder\cyder.lnk"
Type: files; Name: "{autoprograms}\cyder\Uninstall cyder.lnk"
Type: dirifempty; Name: "{autoprograms}\cyder"
Type: files; Name: "{autodesktop}\cyder.lnk"

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{group}\Uninstall {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Registry]
; Cyder 0.14 wrote this value to open at sign-in; it goes with the app.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "cyder"; Flags: uninsdeletevalue dontcreatekey

[UninstallDelete]
; Installers downloaded by the in-app updater.
Type: filesandordirs; Name: "{userappdata}\cyder\data\updates"
; The app's own Start menu shortcut on an all-users install, for a custom app icon.
Type: files; Name: "{userprograms}\cyder\cyder.lnk"
Type: dirifempty; Name: "{userprograms}\cyder"

[Run]
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
