# Remote Touchpad

Remote Touchpad lets you use your Android phone as a wireless touchpad and keyboard for your Windows PC.

This project has two apps that work together:

1. `windows_server` (Windows app): runs on your PC and receives control commands.
2. `flutter_app` (Android app): runs on your phone and sends touch/keyboard/gyro input.

Both devices must be on the same Wi-Fi network.

## Download Apps

Use release builds from your shared artifacts location.

Recommended file names:

- Windows installer: `RemoteTouchpadSetup.exe`
- Windows standalone app: `RemoteTouchpad.exe`
- Android app: `app-release.apk`

If you are storing builds in this repo, place them in `attach/`:

- `attach/RemoteTouchpadSetup.exe`
- `attach/RemoteTouchpad.exe`
- `attach/app-release.apk`

## Install On Windows PC

1. Download `RemoteTouchpadSetup.exe`.
2. Run the installer.
3. Finish setup and launch the app from Desktop or Start Menu.
4. In the app window, note the server address (example: `192.168.1.100:5000`).

If you do not want to install, you can run `RemoteTouchpad.exe` directly.

## Install On Android Phone

1. Download `app-release.apk` to your phone.
2. Open the APK and allow installation from unknown sources if prompted.
3. Launch the Remote Touchpad app.

## Connect And Use (Both Devices)

1. Make sure PC and phone are connected to the same Wi-Fi.
2. Start the Windows server app and click **Start server**. The Home page shows the PC's
   address, a 6-digit pairing PIN and a QR code. Closing the window keeps it running in the
   tray (right-click the tray icon to quit); paired phones are listed under **Devices**.
3. Open the Android app.
4. Connect by either:
	- **Scan QR code**: point the phone at the QR on the PC's Home page. It connects and pairs
	  in one step, with nothing to type (allow camera access when asked), or
	- Auto-discovery: tap your PC in the list of nearby servers, or
	- Enter the PC IP and port manually.
5. The first time (unless you scanned the QR), the phone asks for a **6-digit PIN** — type the PIN shown in the Windows
   app. The phone is remembered after that and reconnects on its own. Use **Devices** in the
   Windows app to disconnect or forget a phone.
6. After connection, use:
	- Touchpad gestures for mouse movement/clicks
	- Keyboard input from phone to PC
	- Gyro mode if enabled

## First-Time Tips

- Default port is `5000`.
- If connection fails, check Windows Firewall allows the server app/port.
- If IP changes after router restart, reconnect using the new IP shown in the Windows app.

## For Developers (Build From Source)

### Windows Server

```bash
cd windows_server
pip install -r requirements.txt
python main_gui.py
```

Build executable only:

```bash
python build.py --exe
```

Build installer + executable:

```bash
python build.py
```

### Flutter Android App

```bash
cd flutter_app
flutter pub get
flutter build apk
```

APK output path:

- `flutter_app/build/app/outputs/flutter-apk/app-release.apk`

## More Documentation

- `windows_server/QUICKSTART.md`
- `windows_server/GETTING_STARTED.md`
- `windows_server/BUILD_INSTRUCTIONS.md`
