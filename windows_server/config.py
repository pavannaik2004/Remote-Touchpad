# ─────────────────────────────────────────────
# config.py  –  Central server configuration
# ─────────────────────────────────────────────

# Network
HOST: str = "0.0.0.0"   # Listen on all interfaces
PORT: int = 5000         # WebSocket port  (ws://host:PORT)

# Discovery broadcast (UDP) – mobile app scans this port to find the server
BROADCAST_PORT: int = 5001          # UDP port for LAN discovery beacons
BROADCAST_INTERVAL: float = 2.0     # seconds between each beacon

# Movement engine
# The ActionExecutor background loop runs at this rate; keep in sync with the
# client-side Timer.periodic interval in websocket_service.dart (120 Hz).
MOVEMENT_HZ: int = 120

# Mouse
MOVE_DURATION: float = 0   # pyautogui moveRel duration (0 = instant)

# Failsafe  –  keep False so rapid moves don't abort pyautogui
PYAUTOGUI_FAILSAFE: bool = False

# Logging
LOG_LEVEL: str = "DEBUG"   # DEBUG | INFO | WARNING | ERROR
LOG_FORMAT: str = "[%(asctime)s] [%(levelname)s] [%(name)s] %(message)s"
LOG_DATE_FORMAT: str = "%Y-%m-%d %H:%M:%S"
