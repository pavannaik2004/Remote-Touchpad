# ─────────────────────────────────────────────
# config.py  –  Central server configuration
# ─────────────────────────────────────────────

# Network
HOST: str = "0.0.0.0"   # Listen on all interfaces
PORT: int = 5000         # TCP port the server binds to

# Discovery broadcast (UDP) – mobile app scans this port to find the server
BROADCAST_PORT: int = 5001          # UDP port for LAN discovery beacons
BROADCAST_INTERVAL: float = 2.0     # seconds between each beacon

# Socket I/O
BUFFER_SIZE: int = 4096  # Bytes read per recv() call

# Mouse
MOVE_DURATION: float = 0   # pyautogui moveRel duration (0 = instant)

# Failsafe  –  keep False so rapid moves don't abort pyautogui
PYAUTOGUI_FAILSAFE: bool = False

# Logging
LOG_LEVEL: str = "DEBUG"   # DEBUG | INFO | WARNING | ERROR
LOG_FORMAT: str = "[%(asctime)s] [%(levelname)s] [%(name)s] %(message)s"
LOG_DATE_FORMAT: str = "%Y-%m-%d %H:%M:%S"
