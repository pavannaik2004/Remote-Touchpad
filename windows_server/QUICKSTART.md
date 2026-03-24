# 🚀 Quick Start Guide - Remote Touchpad Windows Server

## Installation (Recommended for Users)

### Step 1: Download & Run Installer
1. Get `RemoteTouchpadSetup.exe` 
2. Double-click to run the installer
3. Follow the installation wizard
4. **Optional:** Check "Add to Windows Startup" during installation

### Step 2: Launch the App
- Double-click "Remote Touchpad" on your desktop
- Or find it in Start Menu → Remote Touchpad

### Step 3: Configure (Optional)
Click **⚙ Settings** to:
- Change the port (default: 5000)
- Adjust mouse sensitivity
- Enable "Auto-start server on launch"
- Enable "Launch on Windows startup"

---

## New Features

### 🔄 Auto-Start Server on Launch
When you launch the app, the server automatically starts without clicking anything.

**How to enable:**
1. Click **⚙ Settings**
2. Check **"Auto-start server on launch"**
3. Click **Save Settings**

### 🔌 Launch on Windows Startup
The app automatically launches when you log in to Windows. Perfect for always-on servers!

**How to enable:**
1. Click **⚙ Settings**
2. Check **"Launch on Windows startup"**
3. Click **Save Settings**
4. Reboot to test

**What happens:**
- Windows automatically launches the app when you log in
- The app minimizes to system tray (visible in taskbar)
- Server starts automatically (if auto-start is enabled)

---

## Connecting Your Mobile App

1. **Get the IP address** - Shown in the app window (e.g., `192.168.1.100:5000`)
2. **On your mobile app:**
   - Tap **Scan** to auto-discover the server
   - Or enter the IP address manually
3. **Connect!** - You should see "Connected" status

---

## Troubleshooting

### App won't start
- Make sure you have admin rights
- Try right-clicking → "Run as administrator"

### Can't connect from mobile
- Check both devices are on the same WiFi network
- Verify the IP address shown in the app
- Check firewall isn't blocking port 5000
- Try changing the port in Settings

### Not starting on Windows boot
- Make sure "Launch on Windows startup" is checked in Settings
- Check Task Manager → Startup tab (RemoteTouchpad should be there)
- Reinstall and select "Add to startup" in installer

### Server won't start
- Port might be in use by another app
- Try changing the port in Settings
- Check Windows Firewall isn't blocking it

---

## Advanced: Manual Build From Source

### Build Executable Only
```bash
cd windows_server
python build.py --exe
```
Output: `dist/RemoteTouchpad.exe`

### Build Complete Installer
```bash
cd windows_server
python build.py
```
Requires: NSIS (https://nsis.sourceforge.io/)

Output: 
- `dist/RemoteTouchpad.exe` (standalone)
- `dist/RemoteTouchpadSetup.exe` (installer)

See `BUILD_INSTRUCTIONS.md` for detailed build guide.

---

## System Requirements

- **Windows 10/11** (x64)
- **Python 3.9+** (embedded in executable - users don't need to install)
- **At least 1 GB RAM**
- **.NET Framework or Visual C++ Runtime** (modern Windows includes this)
- **Admin rights** (for mouse/keyboard control and startup registry)

---

## Uninstall

### If Installed via Installer
1. Windows Settings → Apps → Apps & features
2. Find "Remote Touchpad"
3. Click "Uninstall"

### If Running Standalone
Just delete `RemoteTouchpad.exe`

---

## Settings Explained

| Setting | Default | What it does |
|---------|---------|-----|
| **Port** | 5000 | WebSocket server port (change if in use) |
| **Mouse Sensitivity** | 1.0 | Multiplier for mouse movement (0.2-3.0) |
| **Auto-start server on launch** | OFF | Start server automatically when app launches |
| **Launch on Windows startup** | OFF | Launch app when you log in to Windows |

---

## Features Overview

✅ **Remote mouse control** - Move cursor and click from mobile  
✅ **Full keyboard input** - Type from mobile to PC  
✅ **Touch-optimized** - Designed for mobile touchpad interface  
✅ **Low latency** - WebSocket for real-time control  
✅ **Auto-discovery** - Mobile app can find server automatically  
✅ **System tray** - Minimize to tray when not needed  
✅ **Adjustable sensitivity** - Fine-tune mouse responsiveness  
✅ **Custom port** - Use non-standard ports for advanced setups  
✅ **Windows startup** - Auto-launch on boot  
✅ **Auto-start server** - Disable GUI interaction needed  
✅ **Admin elevation** - Automatic UAC prompt for elevated control  
✅ **Persistent settings** - All settings saved between launches  

---

## Support

For issues or questions:
1. Check the **Console** tab in the app for error messages
2. Review `BUILD_INSTRUCTIONS.md` for build troubleshooting
3. Ensure you have the latest version

---

**Version:** 1.0  
**Last Updated:** 2024
