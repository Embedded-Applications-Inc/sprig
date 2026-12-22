; Inno Setup script for the Windows installer. scripts\package_windows.ps1 compiles it, and passes
;   AppVersion   0.4.0
;   Build        commits since the last release tag
;   SourceDir    the packaged app folder (dist\sprig-<version>-windows-x64)
;   OutputDir    where the installer goes
;   OutputName   its file name, without .exe
; Needs Inno Setup 6.3 or later.
;
; Like install.sh on Linux, it installs for the current user without admin rights:
;   %LOCALAPPDATA%\Programs\Sprig   the app
;   Start menu entry, and optionally a desktop shortcut and a PATH entry for the sprig command

#ifndef AppVersion
  #error Run scripts\package_windows.ps1, which passes the version and folders
#endif

; Registry key that holds the user's PATH. Another key can be given to test the PATH code.
#ifndef EnvKey
  #define EnvKey "Environment"
#endif

#define FullVersion (Build == "0" ? AppVersion : AppVersion + "+" + Build)

[Setup]
; Identifies Sprig to later installers and the uninstaller. Never change it.
AppId={{6E0B3C52-8F5D-4C1B-9A47-2D7C1E9B5F30}
AppName=Sprig
AppVersion={#FullVersion}
AppVerName=Sprig {#FullVersion}
AppPublisher=Embedded Inc
VersionInfoVersion={#AppVersion}.{#Build}
PrivilegesRequired=lowest
DefaultDirName={autopf}\Sprig
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Flutter needs Windows 10
MinVersion=10.0
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\sprig.exe
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
; An open Sprig locks its files: offer to close it before replacing them.
CloseApplications=yes
RestartApplications=no
; Tells running programs, such as Explorer, that PATH changed
ChangesEnvironment=yes
OutputDir={#OutputDir}
OutputBaseFilename={#OutputName}

[Tasks]
Name: "addtopath"; Description: "Add Sprig to PATH, to run ""sprig [folder]"" from a terminal"
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[InstallDelete]
; Assets that the new version no longer has
Type: filesandordirs; Name: "{app}\data\flutter_assets"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Sprig"; Filename: "{app}\sprig.exe"; Comment: "Browse git history and commit, branch, pull and push"
Name: "{autodesktop}\Sprig"; Filename: "{app}\sprig.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\sprig.exe"; Description: "{cm:LaunchProgram,Sprig}"; Flags: nowait postinstall skipifsilent

[Code]
const
  EnvKey = '{#EnvKey}';

{ Path without the entries that are Dir; the other entries stay as they were. Found tells whether there were any. }
function WithoutDir(Path, Dir: String; var Found: Boolean): String;
var
  Entry: String;
  P: Integer;
  First: Boolean;
begin
  Result := '';
  Found := False;
  First := True;
  while Path <> '' do begin
    P := Pos(';', Path);
    if P = 0 then P := Length(Path) + 1;
    Entry := Copy(Path, 1, P - 1);
    Delete(Path, 1, P);
    if CompareText(RemoveBackslashUnlessRoot(Trim(Entry)), Dir) = 0 then
      Found := True
    else begin
      if not First then Result := Result + ';';
      Result := Result + Entry;
      First := False;
    end;
  end;
end;

procedure UpdatePath(Add: Boolean);
var
  Old, New, Dir: String;
  Found: Boolean;
begin
  Dir := RemoveBackslashUnlessRoot(ExpandConstant('{app}'));
  if not RegQueryStringValue(HKCU, EnvKey, 'Path', Old) then begin
    { There, but unreadable: leave it alone rather than overwrite it. }
    if RegValueExists(HKCU, EnvKey, 'Path') then begin
      Log('PATH is not a string value; not changed');
      exit;
    end;
    Old := '';
  end;
  New := WithoutDir(Old, Dir, Found);
  if Found = Add then exit;
  if Add then begin
    New := Old;
    if (New <> '') and (New[Length(New)] <> ';') then New := New + ';';
    New := New + Dir;
  end;
  if not RegWriteExpandStringValue(HKCU, EnvKey, 'Path', New) then Log('Could not write PATH');
end;

function GitInstalled: Boolean;
begin
  Result := (FileSearch('git.exe', GetEnv('PATH')) <> '')
    or RegKeyExists(HKLM64, 'SOFTWARE\GitForWindows') or RegKeyExists(HKCU, 'SOFTWARE\GitForWindows');
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep <> ssPostInstall then exit;
  UpdatePath(WizardIsTaskSelected('addtopath'));
  if not WizardSilent and not GitInstalled then
    MsgBox('Git was not found on this PC. Sprig needs Git for Windows: install it from https://git-scm.com before you start Sprig.', mbInformation, MB_OK);
end;

{ A running program's file can't be opened for writing. }
function SprigRunning: Boolean;
var
  Exe: String;
  F: TFileStream;
begin
  Result := False;
  Exe := ExpandConstant('{app}\sprig.exe');
  if not FileExists(Exe) then exit;
  try
    F := TFileStream.Create(Exe, fmOpenReadWrite);
    F.Free;
  except
    Result := True;
  end;
end;

function InitializeUninstall: Boolean;
begin
  Result := True;
  while Result and SprigRunning do
    Result := SuppressibleMsgBox('Sprig is running. Close it, then choose Retry.', mbError, MB_RETRYCANCEL, IDCANCEL) = IDRETRY;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then UpdatePath(False);
end;
