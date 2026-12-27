#ifndef ProductVersion
  #error ProductVersion fehlt. Bitte package.ps1 aufrufen.
#endif
#ifndef BundleDir
  #error BundleDir fehlt. Bitte package.ps1 aufrufen.
#endif
#ifndef LauncherDir
  #error LauncherDir fehlt. Bitte package.ps1 aufrufen.
#endif
#ifndef LauncherRuntimeDir
  #error LauncherRuntimeDir fehlt. Bitte package.ps1 aufrufen.
#endif
#ifndef LauncherRuntimeNames
  #error LauncherRuntimeNames fehlt. Bitte package.ps1 aufrufen.
#endif

[Setup]
AppId={{1E3343DC-6899-4DEE-9445-7588A665CCD3}
AppName=Savage Mod Player
AppVersion={#ProductVersion}
AppPublisher=Daniel Müller
DefaultDirName={localappdata}\Programs\SavageModPlayer
DisableDirPage=yes
DefaultGroupName=Savage Mod Player
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.22000
ChangesAssociations=yes
UninstallDisplayName=Savage Mod Player
UninstallDisplayIcon={app}\savage-launcher.exe
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
SetupIconFile=Savage.ico
SetupMutex=Local\SavageModPlayer.Setup
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "german"; MessagesFile: "compiler:Languages\German.isl"

[CustomMessages]
english.ExistingInstallation=Uninstall the existing Savage Mod Player installation first. Your library and settings will be kept.
english.InstallationConflict=Setup found a conflicting file or directory in the installation path.
english.InitializationFailed=The player failed its installation check. See the setup log for details.
english.UpdateRunning=Close Savage Mod Player and wait for any active update before uninstalling.
german.ExistingInstallation=Bitte deinstallieren Sie zuerst die vorhandene Installation von Savage Mod Player. Ihre Bibliothek und Einstellungen bleiben erhalten.
german.InstallationConflict=Im Installationspfad befindet sich eine Datei oder ein Verzeichnis, das Setup nicht überschreiben kann.
german.InitializationFailed=Die Startprüfung ist fehlgeschlagen. Details stehen im Installationsprotokoll.
german.UpdateRunning=Bitte schließen Sie Savage Mod Player und warten Sie laufende Updates ab, bevor Sie deinstallieren.

[Files]
Source: "{#BundleDir}\*"; DestDir: "{app}\versions\{#ProductVersion}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#LauncherDir}\*.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#LauncherRuntimeDir}\*.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#LauncherDir}\*.txt"; DestDir: "{app}\launcher-licenses"; Flags: ignoreversion
Source: "{#LauncherDir}\active.json"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Savage Mod Player"; Filename: "{app}\savage-launcher.exe"; WorkingDir: "{app}"

[Registry]
Root: HKCU; Subkey: "Software\Classes\SavageModPlayer.Module"; ValueType: string; ValueData: "Savage Mod Player"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\SavageModPlayer.Module\DefaultIcon"; ValueType: string; ValueData: """{app}\savage-launcher.exe"",0"
Root: HKCU; Subkey: "Software\Classes\SavageModPlayer.Module\shell\open\command"; ValueType: string; ValueData: """{app}\savage-launcher.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\.mod\OpenWithProgids"; ValueType: string; ValueName: "SavageModPlayer.Module"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.s3m\OpenWithProgids"; ValueType: string; ValueName: "SavageModPlayer.Module"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.xm\OpenWithProgids"; ValueType: string; ValueName: "SavageModPlayer.Module"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.it\OpenWithProgids"; ValueType: string; ValueName: "SavageModPlayer.Module"; ValueData: ""; Flags: uninsdeletevalue

[UninstallDelete]
Type: dirifempty; Name: "{app}\versions"
Type: dirifempty; Name: "{app}\launcher-licenses"

[Code]
const
  InvalidAttributes = $FFFFFFFF;
  InvalidHandle = -1;
  AttributeDirectory = $10;
  AttributeReparsePoint = $400;
  GenericWrite = $40000000;
  DeleteAccess = $10000;
  OpenAlways = 4;
  DeleteOnClose = $04000000;
  OpenReparsePoint = $00200000;

var
  InstallLock, UninstallLock: THandle;

function GetFileAttributesW(Name: string): Cardinal;
  external 'GetFileAttributesW@kernel32.dll stdcall';
function CreateFileW(Name: string; Access, Share: Cardinal; Security: THandle;
  Disposition, Flags: Cardinal; Template: THandle): THandle;
  external 'CreateFileW@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function PathExists(Name: string): Boolean;
begin
  Result := GetFileAttributesW(Name) <> InvalidAttributes;
end;

function CanUseDirectory(Name: string): Boolean;
var
  Attributes: Cardinal;
begin
  Attributes := GetFileAttributesW(Name);
  Result := (Attributes = InvalidAttributes) or
    ((Attributes and (AttributeDirectory or AttributeReparsePoint)) = AttributeDirectory);
end;

function ExistingRuntimeFile(Root: string): Boolean;
var
  Names, Name: string;
  Separator: Integer;
begin
  Result := False;
  Names := '{#LauncherRuntimeNames}|';
  Separator := Pos('|', Names);
  while Separator > 0 do begin
    Name := Copy(Names, 1, Separator - 1);
    if PathExists(Root + '\' + Name) then begin
      Result := True;
      Exit;
    end;
    Delete(Names, 1, Separator);
    Separator := Pos('|', Names);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): string;
var
  Root, Bundle, Staged, Backup: string;
  ExitCode, Suffix: Integer;
begin
  Root := ExpandConstant('{app}');
  Result := '';
  if (CompareText(Root, ExpandConstant('{localappdata}\Programs\SavageModPlayer')) <> 0) or
     not CanUseDirectory(ExpandConstant('{localappdata}\Programs')) or
     not CanUseDirectory(Root) or not CanUseDirectory(Root + '\versions') then
    Result := CustomMessage('InstallationConflict')
  else if PathExists(Root + '\active.json') or PathExists(Root + '\savage-launcher.exe') or
     RegKeyExists(HKCU, 'Software\Classes\SavageModPlayer.Module') then
    Result := CustomMessage('ExistingInstallation')
  else if PathExists(Root + '\savage-cli.exe') or PathExists(Root + '\savage-update.exe') or
     PathExists(Root + '\launcher-licenses') or PathExists(Root + '\update.lock') or
     PathExists(Root + '\install.lock') or
     ExistingRuntimeFile(Root) then
    Result := CustomMessage('InstallationConflict');
  if Result <> '' then Exit;

  { Vor dem Kopieren, dem Startmenü und der Registrierung gegen denselben
    Paketinhalt testen. In ssPostInstall wäre ein Fehler zu spät. }
  ExtractTemporaryFiles('{app}\*');
  Staged := ExpandConstant('{tmp}\') + '{app}';
  if not Exec(Staged + '\savage-launcher.exe', '--setup-check {#ProductVersion}', Staged,
              SW_HIDE, ewWaitUntilTerminated, ExitCode) or (ExitCode <> 0) then begin
    Log(Format('Initialization returned %d', [ExitCode]));
    Result := CustomMessage('InitializationFailed');
    Exit;
  end;

  Bundle := Root + '\versions\{#ProductVersion}';
  if PathExists(Bundle) then begin
    { Nur einen vom Updater markierten Ordner verschieben. Auch fremde
      Dateien darin bleiben erhalten. Einen unbekannten Ordner nie ersetzen. }
    Result := CustomMessage('InstallationConflict') + ' ' + Bundle;
    if not CanUseDirectory(Bundle) or not FileExists(Bundle + '\.savage-stage') then Exit;
    for Suffix := 1 to 100 do begin
      Backup := Bundle + '.previous-' + IntToStr(Suffix);
      if not PathExists(Backup) then begin
        if RenameFile(Bundle, Backup) then begin
          Log('Previous update preserved in ' + Backup);
          Result := '';
        end;
        Exit;
      end;
    end;
  end;
end;

function InitializeUninstall: Boolean;
var
  LockPath: string;
begin
  { Derselbe exklusive Dateigriff wie im Updatehelfer. Eigene Statusdateien
    bleiben bis zum Ende der Deinstallation gegen Updates gesperrt. }
  LockPath := ExpandConstant('{app}\install.lock');
  InstallLock := CreateFileW(LockPath, GenericWrite or DeleteAccess, 0, 0, OpenAlways,
    DeleteOnClose or OpenReparsePoint, 0);
  if InstallLock = InvalidHandle then begin
    Result := False;
    SuppressibleMsgBox(CustomMessage('UpdateRunning'), mbError, MB_OK, IDOK);
    Exit;
  end;
  LockPath := ExpandConstant('{app}\update.lock');
  UninstallLock := CreateFileW(LockPath, GenericWrite or DeleteAccess, 0, 0, OpenAlways,
    DeleteOnClose or OpenReparsePoint, 0);
  Result := UninstallLock <> InvalidHandle;
  if not Result then begin
    CloseHandle(InstallLock);
    InstallLock := 0;
    SuppressibleMsgBox(CustomMessage('UpdateRunning'), mbError, MB_OK, IDOK);
  end;
end;

procedure DeinitializeUninstall;
begin
  if (UninstallLock <> 0) and (UninstallLock <> InvalidHandle) then begin
    CloseHandle(UninstallLock);
  end;
  if (InstallLock <> 0) and (InstallLock <> InvalidHandle) then begin
    CloseHandle(InstallLock);
    RemoveDir(ExpandConstant('{app}'));
  end;
end;
