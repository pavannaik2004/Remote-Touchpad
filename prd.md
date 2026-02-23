# Product Requirements Document (PRD)

## Product Name: Remote Touchpad

---

# 1. Product Overview

**Remote Touchpad** is a lightweight system that allows an Android phone to function as a modern laptop-style touchpad for a Windows PC over WiFi.

The system will consist of:

* A Windows background server (Python-based)
* A Flutter Android mobile app (controller)

The goal is to provide a smooth, minimal, modern touchpad experience with gesture support similar to a laptop precision touchpad.

---

# 2. Objectives

* Turn Android phone into wireless touchpad for Windows
* Achieve low latency and smooth cursor movement
* Maintain ultra-minimal UI design
* Keep application lightweight and efficient
* Provide gesture-based control (like modern laptop touchpads)

---

# 3. Target Users

* Students and developers
* Laptop users wanting remote control
* Presentation users
* Personal productivity users

Primary use case:
Single user controlling their own PC via same WiFi network.

---

# 4. Core Features (MVP)

## 4.1 Connection

* Connect via WiFi (same network)
* Manual IP entry from mobile
* Persistent TCP socket connection
* Single device connection
* Reconnect support if connection drops

## 4.2 Cursor Control

* Real-time cursor movement
* Smooth and responsive tracking
* Adjustable sensitivity
* Drag support

## 4.3 Click Actions

* Single tap → left click
* Two-finger tap → right click
* Long press → drag

## 4.4 Scroll

* Two-finger vertical scroll
* Smooth scrolling behavior

## 4.5 Gesture Actions

* 3 finger swipe → app switch (Alt+Tab)
* 3 finger down → show desktop (Win+D)
* 4 finger up/down → volume control

## 4.6 Keyboard Input

* Send text from phone to PC
* Real-time typing
* Support for enter, backspace, space

## 4.7 Gyro Mode

* Use phone gyroscope for cursor movement
* Left/right click buttons visible in this mode
* Scroll strip available
* Adjustable gyro sensitivity

---

# 5. Non-Functional Requirements

## Performance

* Cursor latency under 40ms
* Smooth continuous movement
* No UI lag
* Efficient command parsing

## Reliability

* Should not crash on invalid commands
* Handle disconnects gracefully
* Auto wait for reconnection
* Stable long-running operation

## Efficiency

* Lightweight background server
* Minimal CPU usage
* Minimal memory usage
* No heavy UI components on Windows

## Size

* Windows server small footprint
* Flutter app minimal assets
* Overall lightweight system

---

# 6. System Architecture

## Overall Architecture

Android Flutter App
↓ WiFi TCP Socket
Windows Python Server
↓
Mouse / Keyboard / System Control

---

## 6.1 Windows Server Responsibilities

* Start socket server
* Listen for incoming commands
* Parse commands
* Execute system actions
* Maintain connection
* Log events/errors

---

## 6.2 Communication Protocol

Text-based commands sent via TCP socket.

Examples:

* MOVE:dx:dy
* CLICK:LEFT
* CLICK:RIGHT
* SCROLL:value
* KEY:text
* ALT_TAB
* WIN_D
* VOLUME_UP
* VOLUME_DOWN
* DRAG_START
* DRAG_END

Commands must be processed instantly.

---

# 7. Technology Stack

## Windows Server

Language:

* Python 3.11+

Libraries:

* socket (network communication)
* pyautogui (mouse and scroll)
* keyboard (keyboard input)
* threading/asyncio (parallel handling)
* logging (debug and stability)

Packaging:

* PyInstaller (to convert into .exe later)

---

## Mobile App

Framework:

* Flutter (Material Design 3)

Communication:

* TCP socket over WiFi

Sensors:

* Gyroscope for air mouse mode

---

# 8. Security (MVP)

* Local network only
* No authentication required initially
* Single-device connection
* Future: pairing code/password

---

# 9. Future Enhancements (Post-MVP)

* Bluetooth connectivity
* Multiple PC profiles
* File transfer
* Media controls
* System tray UI for Windows
* Auto start on boot
* Play Store premium version
* Advanced gesture customization

---

# 10. Success Criteria

MVP considered successful when:

* Phone connects reliably to PC
* Cursor moves smoothly with minimal latency
* Gestures work consistently
* Keyboard typing works
* Gyro mode functions correctly
* System runs stable for long sessions

---

# 11. Development Phases

Phase 1: Windows Python server
Phase 2: Flutter connection
Phase 3: Touchpad gestures
Phase 4: Gyro mode
Phase 5: UI polish and optimization
Phase 6: Packaging and testing

---

**End of PRD — Remote Touchpad**
