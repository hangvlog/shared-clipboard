Unicode true
!ifndef VERSION
!define VERSION "1.1.17"
!endif
Name "Shared Clipboard"
OutFile "SharedClipboard-${VERSION}-windows-x64-setup.exe"
InstallDir "$LOCALAPPDATA\Programs\SharedClipboard"
InstallDirRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\SharedClipboard" "InstallLocation"
RequestExecutionLevel user
!include "MUI2.nsh"
!define MUI_ICON "..\assets\app.ico"
!define MUI_UNICON "..\assets\app.ico"
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"
Section
 nsExec::ExecToStack 'taskkill /IM shared-clipboard.exe /F'
 Pop $0
 Pop $1
 Sleep 300
 SetOutPath "$INSTDIR"
 File "..\target\release\shared-clipboard.exe"
 WriteUninstaller "$INSTDIR\Uninstall.exe"
 CreateShortcut "$SMPROGRAMS\Shared Clipboard.lnk" "$INSTDIR\shared-clipboard.exe" "" "$INSTDIR\shared-clipboard.exe" 0
 WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "SharedClipboard" '"$INSTDIR\shared-clipboard.exe" --background'
 WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\SharedClipboard" "DisplayName" "Shared Clipboard"
 WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\SharedClipboard" "DisplayVersion" "${VERSION}"
 WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\SharedClipboard" "DisplayIcon" "$INSTDIR\shared-clipboard.exe,0"
 WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\SharedClipboard" "InstallLocation" "$INSTDIR"
 WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\SharedClipboard" "Publisher" "ClawKit"
 WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\SharedClipboard" "UninstallString" '"$INSTDIR\Uninstall.exe"'
 System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0, i 0, i 0)'
SectionEnd
Section "Uninstall"
 nsExec::ExecToStack 'taskkill /IM shared-clipboard.exe /F'
 Pop $0
 Pop $1
 Sleep 300
 Delete "$INSTDIR\shared-clipboard.exe"
 Delete "$INSTDIR\Uninstall.exe"
 Delete "$SMPROGRAMS\Shared Clipboard.lnk"
 DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "SharedClipboard"
 RMDir "$INSTDIR"
 DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\SharedClipboard"
 System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0, i 0, i 0)'
SectionEnd
