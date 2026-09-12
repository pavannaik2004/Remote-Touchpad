# Windows Server - Remote Touchpad

This folder contains the Windows desktop server for the Remote Touchpad project.

The server receives control commands from the mobile Flutter app and executes mouse/keyboard actions on Windows.

## Quick Links

- [Quick Start](QUICKSTART.md)
- [Getting Started (Build and Deploy)](GETTING_STARTED.md)
- [Build Instructions](BUILD_INSTRUCTIONS.md)
- [New Features](NEW_FEATURES_README.md)
- [Implementation Summary](IMPLEMENTATION_SUMMARY.md)
- [Implementation Complete](IMPLEMENTATION_COMPLETE.md)

## Project Structure

- `main.py` - CLI/server entry point
- `main_gui.py` - Desktop GUI entry point
- `server/` - WebSocket server and command handling
- `gui/` - GUI app and log handling
- `utils/` - Logging and Windows registry helpers
- `build.py` - Build automation (exe and installer)
- `installer.nsi` - NSIS installer script
- `requirements.txt` - Python dependencies
- `requirements-dev.txt` - Additional dependencies for running tests (pytest)

## Run From Source

1. Install dependencies:

   ```bash
   pip install -r requirements.txt
   ```

2. Start GUI app:

   ```bash
   python main_gui.py
   ```

3. Or run server-only mode:

   ```bash
   python main.py
   ```

## Running Tests

Test dependencies (pytest) are kept out of `requirements.txt` so they are not
bundled into the PyInstaller build. Install them separately:

```bash
pip install -r requirements-dev.txt
python -m pytest tests/ -v
```

## Build Artifacts

Build executable only:

```bash
python build.py --exe
```

Build executable and installer:

```bash
python build.py
```

Expected outputs:

- `dist/RemoteTouchpad.exe`
- `dist/RemoteTouchpadSetup.exe`

## Requirements

- Windows 10/11
- Python 3.9+
- NSIS (for installer build)

## Notes

- Settings are persisted in `settings.json`.
- Startup behavior uses Windows registry helpers in `utils/windows_registry.py`.
- If you only need usage steps, start with [Quick Start](QUICKSTART.md).
