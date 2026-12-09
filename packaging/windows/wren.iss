; Windows installer for Wren, made with Inno Setup 6 (free).
;
; Build the app first (flutter build windows --release), then from the repo
; root:
;
;   iscc /DAppVersion=1.2.3 packaging\windows\wren.iss
;
; The installer lands in dist\Wren-1.2.3-windows-x64-setup.exe.
;
; It installs for the current person only (no admin rights needed), into
; %LOCALAPPDATA%\Programs\Wren. People can pick "for all users" in the first
; step if they have admin rights.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\app\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif

#define AppName "Wren"
#define AppExe "wren.exe"

[Setup]
; Never change AppId: Windows uses it to find the installed copy on updates.
AppId={{A005321F-2C95-4734-A119-D9CD57C1E8D9}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=The Wren authors
VersionInfoVersion={#AppVersion}
VersionInfoProductName={#AppName}
VersionInfoDescription={#AppName} installer
AppCopyright=Copyright (C) 2026 The Wren authors. MIT license.
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
LicenseFile=..\..\LICENSE
SetupIconFile=..\..\app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
UninstallDisplayName={#AppName}
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir={#OutputDir}
OutputBaseFilename={#AppName}-{#AppVersion}-windows-x64-setup
; Close a running Wren before files are replaced, and open it again after.
CloseApplications=yes
RestartApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[InstallDelete]
; Drop files an older version had, so old libraries are never mixed in.
Type: filesandordirs; Name: "{app}\data"

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
; Wren updating itself runs this installer with /SILENT /relaunch=1 after it
; quits (app/lib/updates/installer.dart). Open Wren again when done.
Filename: "{app}\{#AppExe}"; Flags: nowait runasoriginaluser; Check: RelaunchAfterUpdate

[Code]
function RelaunchAfterUpdate(): Boolean;
begin
  Result := WizardSilent and (ExpandConstant('{param:relaunch|0}') = '1');
end;

// Flutter apps need Microsoft's Visual C++ runtime. Most PCs have it. If this
// one does not, say where to get it (it is free, from Microsoft).
function VCRuntimeInstalled(): Boolean;
var
  Installed: Cardinal;
begin
  Result := RegQueryDWordValue(HKLM64, 'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64', 'Installed', Installed) and (Installed = 1);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  ErrorCode: Integer;
begin
  if (CurStep = ssPostInstall) and (not WizardSilent) and (not VCRuntimeInstalled()) and
     (not FileExists(ExpandConstant('{app}\vcruntime140.dll'))) then
  begin
    if MsgBox('Wren needs the Microsoft Visual C++ Redistributable (x64), and this PC does not seem to have it.' + #13#10 + #13#10 +
              'Open Microsoft''s download page now?', mbConfirmation, MB_YESNO) = IDYES then
      ShellExec('open', 'https://aka.ms/vs/17/release/vc_redist.x64.exe', '', '', SW_SHOWNORMAL, ewNoWait, ErrorCode);
  end;
end;
