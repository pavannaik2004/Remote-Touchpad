# ─────────────────────────────────────────────────────────────
# test_server.py  –  Manual integration test for the TCP server
#
# Run AFTER starting main.py in a separate terminal:
#   python main.py
#
# Then in another terminal:
#   python test_server.py
# ─────────────────────────────────────────────────────────────

import socket
import time

HOST = "127.0.0.1"
PORT = 5000
DELAY = 0.15   # seconds between commands (gives pyautogui time to act)

PASS = "\033[92m[PASS]\033[0m"
FAIL = "\033[91m[FAIL]\033[0m"

results: list[tuple[str, bool]] = []


def send(sock: socket.socket, command: str) -> None:
    """Send a single newline-terminated command."""
    sock.sendall((command + "\n").encode())
    time.sleep(DELAY)


def test(label: str, sock: socket.socket, command: str) -> None:
    """Send a command and record it as passed (no exception = pass)."""
    try:
        send(sock, command)
        results.append((label, True))
        print(f"  {PASS} {label:<30} → sent: {command!r}")
    except Exception as exc:
        results.append((label, False))
        print(f"  {FAIL} {label:<30} → {exc}")


def main() -> None:
    print("\n" + "=" * 60)
    print("  Remote Touchpad – Server Integration Test")
    print("=" * 60)

    try:
        sock = socket.create_connection((HOST, PORT), timeout=5)
        print(f"\n[OK] Connected to {HOST}:{PORT}\n")
    except ConnectionRefusedError:
        print(f"\n[ERROR] Cannot connect to {HOST}:{PORT}")
        print("        Is main.py running?\n")
        return

    with sock:
        # ── Cursor movement ──────────────────────────────────────────────
        test("MOVE positive",       sock, "MOVE:30:30")
        test("MOVE negative",       sock, "MOVE:-30:-30")
        test("MOVE zero",           sock, "MOVE:0:0")
        test("MOVE large",          sock, "MOVE:200:200")

        # ── Click ────────────────────────────────────────────────────────
        test("CLICK LEFT",          sock, "CLICK:LEFT")
        time.sleep(0.2)
        test("CLICK RIGHT",         sock, "CLICK:RIGHT")

        # ── Scroll ───────────────────────────────────────────────────────
        test("SCROLL up (+5)",      sock, "SCROLL:5")
        test("SCROLL down (-5)",    sock, "SCROLL:-5")

        # ── Keyboard ─────────────────────────────────────────────────────
        test("ENTER",               sock, "ENTER")
        test("BACKSPACE",           sock, "BACKSPACE")
        test("KEY text",            sock, "KEY:hi")

        # ── System shortcuts ─────────────────────────────────────────────
        test("ALT_TAB",             sock, "ALT_TAB")
        time.sleep(0.3)
        test("WIN_D",               sock, "WIN_D")
        time.sleep(0.3)

        # ── Media ────────────────────────────────────────────────────────
        test("VOLUME_UP",           sock, "VOLUME_UP")
        test("VOLUME_DOWN",         sock, "VOLUME_DOWN")
        test("MUTE",                sock, "MUTE")

        # ── Drag ─────────────────────────────────────────────────────────
        test("DRAG_START",          sock, "DRAG_START")
        test("MOVE during drag",    sock, "MOVE:50:0")
        test("DRAG_END",            sock, "DRAG_END")

        # ── Robustness (invalid / malformed) ─────────────────────────────
        test("Unknown command",     sock, "FOOBAR")
        test("MOVE missing dy",     sock, "MOVE:10")
        test("MOVE non-integer",    sock, "MOVE:abc:xyz")
        test("SCROLL non-integer",  sock, "SCROLL:hello")
        test("CLICK empty",         sock, "CLICK:")
        test("Empty line",          sock, "")

    # ── Summary ───────────────────────────────────────────────────────────
    total  = len(results)
    passed = sum(1 for _, ok in results if ok)
    failed = total - passed

    print("\n" + "=" * 60)
    print(f"  Results: {passed}/{total} passed", end="")
    print(f"  |  {failed} failed" if failed else "  |  all passed ✓")
    print("=" * 60 + "\n")


if __name__ == "__main__":
    main()
