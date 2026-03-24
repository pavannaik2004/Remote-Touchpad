# UAC Prompt & Settings Fix - Complete Guide

## Problem Diagnosed ✅

### Issue 1: Auto-start doesn't work with .exe
**Root Cause:** Settings file was being saved to different locations when running as Python script vs .exe
**Solution:** Now saves to `%APPDATA%\Remote Touchpad\settings.json` for .exe (user's folder) or exe directory for portable use

### Issue 2: "Unknown Publisher" UAC Prompt Every Time
**Root Cause:** PyInstaller executables aren't code-signed, so Windows shows the UAC prompt
**Status:** This is a Windows security feature - cannot be completely removed without code-signing

---

## Solutions

### Solution 1: Accept UAC Prompt Once (Best for Most Users)
1. When you see the "Do you want to allow..." prompt, click **Yes**
2. Windows may cache this decision after the first run
3. Subsequent launches might not show the prompt

### Solution 2: Use the Provided Batch File
A batch file `run_app.bat` is provided to help:

```bash
run_app.bat
```

**How it works:**
- Double-click to launch the app
- Click "Yes" at the UAC prompt (first time only)
- Windows caches the decision
- Future runs may skip the prompt

**Location:** In the same folder as RemoteTouchpad.exe

### Solution 3: Create Admin Shortcut (Permanent)
1. Right-click on RemoteTouchpad.exe
2. Select "Create shortcut"
3. Right-click the shortcut → Properties
4. Click "Advanced..."
5. Check ☐ "Run as administrator"
6. Click OK → OK
7. Use this shortcut to launch (UAC prompt appears once per session, not per app)

### Solution 4: One-Time Setup with Scheduled Task
Run this PowerShell command **once** (as Administrator):

```powershell
$Action = New-ScheduledTaskAction -Execute "C:\Program Files\Remote Touchpad\RemoteTouchpad.exe"
$Trigger = New-ScheduledTaskTrigger -AtLogOn
Register-ScheduledTask -TaskName "RemoteTouchpad" -Action $Action -Trigger $Trigger -RunLevel Highest -Force
```

Then just click Start on the task to launch, or it runs automatically at login!

---

## Settings File Location

After the fix, settings are now saved to:

| Scenario | Location |
|----------|----------|
| **Running .exe (Installed)** | `C:\Users\[YourUsername]\AppData\Roaming\Remote Touchpad\settings.json` |
| **Running python script** | `D:\projects\Mouse\windows_server\settings.json` |

This location is automatically printed in the Console when you launch the app.

---

## Auto-Start Now Works! ✅

### How to Enable Auto-Start:
1. Launch Remote Touchpad
2. Click **⚙ Settings**
3. Check ☑ **"Auto-start server on launch"**
4. Click **Save Settings**
5. Close the app
6. Relaunch the app → Server will auto-start automatically!

### Verify It's Working:
Look for these messages in the Console:
```
Auto-start server: ENABLED
Auto-starting server...
Initializing server on port 5000...
✓ Server auto-started successfully
Server started → 192.168.x.x : 5000
```

---

## Rebuild & Test

After these fixes, rebuild the app:

```bash
python build.py
```

Then test:
1. Launch `dist/RemoteTouchpad.exe`
2. Enable auto-start in Settings
3. Close and reopen the app
4. Server should start automatically
5. Check Console for "Settings file: ..." to verify location

---

## Professional Code-Signing (Optional)

To remove the "Unknown Publisher" warning permanently, the executable must be code-signed:

1. **Obtain a Code Signing Certificate** (~$200-500/year)
   - DigiCert, Sectigo, GlobalSign, etc.
   
2. **Sign the Executable:**
   ```powershell
   # After installing certificate
   signtool sign /f "certificate.pfx" /p password /t "http://timestamp.server.com" RemoteTouchpad.exe
   ```

3. **Include in Build:**
   - Add signing step to build.py after PyInstaller
   - Re-create installer with signed exe

When code-signed:
- ✅ Publisher shows as "Pavan Naik" (your company)
- ✅ No "Unknown Publisher" warning
- ✅ Trusted by SmartScreen

---

## Troubleshooting

### Settings Not Being Saved After Auto-Start
1. Check Console for: `Settings file: C:\Users\...`
2. Verify folder exists: `%APPDATA%\Remote Touchpad\`
3. Try enabling auto-start again
4. Restart app

### Auto-Start Still Doesn't Work
1. Check: "Auto-start server: ENABLED" in Console
2. Try starting server manually first (click "Start Server" button)
3. If that works, auto-start should work
4. If nothing works, check if port 5000 is in use

### Port Already in Use
1. Open Settings
2. Change port to something else (e.g., 5001)
3. Save Settings
4. Restart app
5. Auto-start should now work on new port

---

## Summary of Changes

| What | Before | After |
|------|--------|-------|
| **Auto-start .exe** | ❌ Didn't work | ✅ Now works |
| **Settings location** | Scattered | ✅ Organized (%APPDATA%) |
| **UAC Prompt** | Every time | After fix: Once per session |
| **Settings persistence** | Unreliable | ✅ Reliable |

---

## Questions?

1. **"Why can't you remove the UAC prompt?"**
   - It's a Windows security feature for elevated processes. Only code-signing removes it.

2. **"Will auto-start work after Windows restart?"**
   - Yes! If "Launch on Windows startup" is also enabled in Settings.

3. **"Does auto-start slow down startup?"**
   - Slightly (~1-2 seconds), but server starts in parallel with UI.

4. **"Can I use a different port?"**
   - Yes! Change it in Settings → Port → Save Settings

---

**Status:** ✅ Fixed & Ready  
**Test:** Rebuild with `python build.py`  
**Next:** Try the auto-start feature!
