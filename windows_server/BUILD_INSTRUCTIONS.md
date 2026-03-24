# Remote Touchpad - Build & Installation Guide

This guide explains how to build and install the Remote Touchpad Windows Server application.

## Quick Start

### Option 1: Build Just the Executable (Fastest)
```bash
cd windows_server
python build.py --exe
```
**Output:** `dist/RemoteTouchpad.exe` - Ready to run standalone

### Option 2: Build the Full Installer (Recommended)
```bash
cd windows_server
python build.py
```
**Output:** 
- `dist/RemoteTouchpad.exe` - Standalone executable
- `dist/RemoteTouchpadSetup.exe` - Windows installer (requires NSIS)

---

## Installation Methods

### Method 1: Run Executable Directly
Simply double-click `RemoteTouchpad.exe` to run the server without installation.

**Admin Rights Note:** The app will automatically request admin elevation on startup (required for mouse control).

### Method 2: Install with Installer (Recommended for Users)
Double-click `RemoteTouchpadSetup.exe` to:
- Install to `C:\Program Files\Remote Touchpad`
- Create desktop shortcut
- Create Start menu shortcut
- Optionally add to Windows startup (during installation)

### Uninstall
Use Windows Settings → Apps → Apps & features → "Remote Touchpad" → Uninstall

Or run `C:\Program Files\Remote Touchpad\Uninstall.exe`

---

## New Features

### Auto-Start Server on Launch
Once the app is running, go to **Settings** → Enable **"Auto-start server on launch"**

This will automatically start the WebSocket server when the GUI launches.

### Launch on Windows Startup
You can enable this in two ways:

#### Option 1: Installer Dialog
The installer offers to add the app to Windows startup during installation.

#### Option 2: GUI Settings
Once the app is running:
1. Click **⚙ Settings** to expand the settings panel
2. Enable **"Launch on Windows startup"**
3. Click **Save Settings**

The app will now automatically launch when you log in to Windows.

---

## Prerequisites for Building

### Required
- **Python 3.9+** - Download from python.org
- **PyInstaller 6.11.1+** - Installed via requirements.txt
- **Visual C++ Build Tools** - For compiling keyboard hooks
  - Download: https://visualstudio.microsoft.com/downloads/
  - Select "Desktop development with C++"

### Optional (for Installer)
- **NSIS 3.09+** - For building the Windows installer
  - Download: https://nsis.sourceforge.io/
  - Install to default location: `C:\Program Files (x86)\NSIS`

---

## Build Setup

### 1. Install Dependencies
```bash
cd windows_server
pip install -r requirements.txt
```

### 2. Install Visual C++ Build Tools (if needed)
If you get errors about `_pyautogui` or module compilation, install Visual C++ Build Tools:
- Download from: https://visualstudio.microsoft.com/downloads/
- Select "Desktop development with C++"
- Restart after installation

### 3. Install NSIS (for Installer)
- Download from: https://nsis.sourceforge.io/
- Run installer, accept default locations
- Add to PATH (optional - script will search common locations)

---

## Build Process Details

### Step 1: PyInstaller Compilation
```
python build.py --exe
```
- Compiles all Python files into a single executable
- Bundles all dependencies and assets
- Creates `dist/RemoteTouchpad.exe` (~150-200 MB)

**Built with:**
- Single-file executable (`--onefile`)
- Admin elevation enabled (UAC)
- Console hidden (windowed app)
- UPX compression enabled (if available)

### Step 2: NSIS Installer Generation
```
python build.py
```
(Installer step runs automatically after PyInstaller)

- Stages all files for installation
- Creates installer executable (~100-150 MB)
- Includes uninstaller
- Registers in Windows Add/Remove Programs

---

## Troubleshooting

### "makensis not found" error
**Solution:** Install NSIS from https://nsis.sourceforge.io/

The build script searches these locations:
- `C:\Program Files\NSIS\makensis.exe`
- `C:\Program Files (x86)\NSIS\makensis.exe`
- Your system PATH

### Build stuck or slow
**Solution:** This is normal. First build takes 2-5 minutes:
- PyInstaller analyzes all imports
- UPX compresses the executable
- NSIS creates the installer

### Admin elevation not working
**Solution:** The UAC manifest is embedded in the executable. If it's not working:
1. Right-click RemoteTouchpad.exe
2. Select "Run as administrator"
3. Check if the app launches

### Windows Startup Registry Not Working
**Solution:** Try manually adding the executable:
1. Press `Win + R`
2. Type `shell:startup`
3. Create shortcut to `RemoteTouchpad.exe`

Or run this PowerShell command (as admin):
```powershell
New-Item -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" `
  -Name "RemoteTouchpad" `
  -Value "C:\Program Files\Remote Touchpad\RemoteTouchpad.exe"
```

---

## Distribution

### For Single Users
Share the **standalone executable**:
- `dist/RemoteTouchpad.exe`

### For Multiple/Many Users
Create the **installer**:
- `dist/RemoteTouchpadSetup.exe`

Users can then install like any other Windows application.

---

## Development Build

For development (runs Python directly without building):
```bash
cd windows_server
python main_gui.py
```

---

## Advanced Options

### Clean Build
Remove all previous build artifacts before building:
```bash
python build.py --clean
```

### Change Installation Directory
Edit `installer.nsi`:
```bash
InstallDir "$PROGRAMFILES\Remote Touchpad"  # Change this line
```

### Change Application Name
Update in multiple files:
- `windows_server/build.spec` → `name="MyAppName"`
- `windows_server/installer.nsi` → `Name "MyAppName"`
- `windows_server/utils/windows_registry.py` → `APP_NAME = "MyAppName"`

---

## File Structure After Build

```
windows_server/
├── build.py                 # Build script
├── build.spec              # PyInstaller configuration
├── installer.nsi           # NSIS installer script
├── requirements.txt        # Python dependencies
│
├── dist/
│   ├── RemoteTouchpad.exe          # Main executable
│   ├── RemoteTouchpadSetup.exe     # Windows installer
│   └── [libraries & assets]
│
└── build/
    ├── app/                         # Staging directory
    └── RemoteTouchpad/              # PyInstaller build temp
```

---

## Performance Tips

1. **First Run:** Startup takes ~2-3 seconds (one-time Python runtime initialization)
2. **Subsequent Runs:** <1 second startup
3. **Memory Usage:** ~150-200 MB (normal for Python apps)
4. **Network:** Uses minimal bandwidth, only broadcasts when server is running

---

## Questions or Issues?

Check the application console output for detailed logs. The console displays:
- Server startup status
- Connection attempts
- Port information
- Any errors or warnings
