; ─────────────────────────────────────────────────────────────────────────────
; Remote Touchpad - NSIS Installer Script
; ─────────────────────────────────────────────────────────────────────────────
; Usage:
;   makensis installer.nsi
; Requires:
;   - NSIS (https://nsis.sourceforge.io/)
;   - The RemoteTouchpad.exe and related files in build/app/ directory
; ─────────────────────────────────────────────────────────────────────────────

!include "MUI2.nsh"
!include "x64.nsh"
!include "LogicLib.nsh"

; ── Basic settings ────────────────────────────────────────────────────────────
Name "Remote Touchpad"
OutFile "dist/RemoteTouchpadSetup.exe"
InstallDir "$PROGRAMFILES\Remote Touchpad"

; ── Icon settings ─────────────────────────────────────────────────────────────
!define MUI_ICON "icon.ico"
!define MUI_UNICON "icon.ico"

; ── MUI2 Settings ─────────────────────────────────────────────────────────────
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_LANGUAGE "English"

; ── Version information ───────────────────────────────────────────────────────
VIProductVersion "1.0.0.0"
VIAddVersionKey "ProductName" "Remote Touchpad"
VIAddVersionKey "CompanyName" "Pavan Naik"
VIAddVersionKey "FileDescription" "Remote Touchpad - Windows Server"
VIAddVersionKey "FileVersion" "1.0"
VIAddVersionKey "ProductVersion" "1.0"
VIAddVersionKey "LegalCopyright" "2024"

; ── Install section ───────────────────────────────────────────────────────────
Section "Install"
    SetOutPath "$INSTDIR"
    
    ; Copy main executable and all files from build directory
    File "dist\RemoteTouchpad.exe"
    File /r "dist\*.*"
    
    ; Create shortcuts
    CreateDirectory "$SMPROGRAMS\Remote Touchpad"
    CreateShortCut "$SMPROGRAMS\Remote Touchpad\Remote Touchpad.lnk" "$INSTDIR\RemoteTouchpad.exe"
    CreateShortCut "$DESKTOP\Remote Touchpad.lnk" "$INSTDIR\RemoteTouchpad.exe"
    
    ; Windows start menu
    CreateShortCut "$SMPROGRAMS\Remote Touchpad\Uninstall.lnk" "$INSTDIR\Uninstall.exe"
    
    ; Create uninstaller
    WriteUninstaller "$INSTDIR\Uninstall.exe"
    
    ; Write registry entries for Add/Remove Programs
    WriteRegStr HKLM `Software\Microsoft\Windows\CurrentVersion\Uninstall\RemoteTouchpad` \
        "DisplayName" "Remote Touchpad"
    WriteRegStr HKLM `Software\Microsoft\Windows\CurrentVersion\Uninstall\RemoteTouchpad` \
        "UninstallString" "$INSTDIR\Uninstall.exe"
    WriteRegStr HKLM `Software\Microsoft\Windows\CurrentVersion\Uninstall\RemoteTouchpad` \
        "DisplayIcon" "$INSTDIR\RemoteTouchpad.exe"
    WriteRegStr HKLM `Software\Microsoft\Windows\CurrentVersion\Uninstall\RemoteTouchpad` \
        "Publisher" "Pavan Naik"
    WriteRegStr HKLM `Software\Microsoft\Windows\CurrentVersion\Uninstall\RemoteTouchpad` \
        "DisplayVersion" "1.0"
    
    MessageBox MB_YESNO "Do you want to add Remote Touchpad to Windows startup?" IDNO skip_startup
        WriteRegStr HKCU `Software\Microsoft\Windows\CurrentVersion\Run` \
            "RemoteTouchpad" "$INSTDIR\RemoteTouchpad.exe"
    skip_startup:
    
    ; Show completion message
    MessageBox MB_OK "Remote Touchpad has been installed successfully!"
SectionEnd

; ── Uninstall section ─────────────────────────────────────────────────────────
Section "Uninstall"
    ; Remove from startup
    DeleteRegValue HKCU `Software\Microsoft\Windows\CurrentVersion\Run` "RemoteTouchpad"
    
    ; Remove shortcuts
    RMDir /r "$SMPROGRAMS\Remote Touchpad"
    Delete "$DESKTOP\Remote Touchpad.lnk"
    
    ; Remove files
    RMDir /r "$INSTDIR"
    
    ; Remove registry entries
    DeleteRegKey HKLM `Software\Microsoft\Windows\CurrentVersion\Uninstall\RemoteTouchpad`
SectionEnd
