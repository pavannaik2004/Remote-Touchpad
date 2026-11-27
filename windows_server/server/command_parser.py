# ─────────────────────────────────────────────
# server/command_parser.py  –  JSON protocol dispatcher
# ─────────────────────────────────────────────
"""
CommandParser accepts pre-parsed JSON dicts (from ws_server.py)
and dispatches each packet to the correct ActionExecutor method.

Packets only reach this parser AFTER the connection has authenticated.
The handshake frames (server→client "challenge"/"auth_ok"/"auth_fail",
client→server "pair"/"hello") are handled by ws_server.py + server/auth.py
and are documented there.

Supported packet types
----------------------
  {"type":"move",         "dx":<float>,  "dy":<float>}
  {"type":"click",        "button":"left"|"right"|"double"}
  {"type":"scroll",       "dx":<float>,  "dy":<float>}
  {"type":"scroll_fling", "vx":<float>,  "vy":<float>}
  {"type":"zoom",         "phase":"start"|"update"|"end", "scale":<float>}
  {"type":"key",          "text":<str>}
  {"type":"action",       "name":"alt_tab"|"win_d"|"enter"|"backspace"|
                                   "volume_up"|"volume_down"|"mute"|
                                   "app_prev"|"app_next"|"task_view"|
                                   "desktop_prev"|"desktop_next"|
                                   "media_play_pause"|"media_next"|
                                   "media_prev"|"media_stop"}
  {"type":"drag",         "state":"start"|"end"}
  {"type":"present",      "action":"next"|"prev"|"start"|"end"|"black"}
  {"type":"laser",        "on":<bool>}
  {"type":"hotkey",       "keys":[<str>, ...]}  // 1–4 distinct names from
                                     // server/keys.py:KEYS; pressed in
                                     // order, released in reverse
  {"type":"key_down",     "key":<str>}   // hold a KEYS name; the phone repeats
  {"type":"key_up",       "key":<str>}   // it every 0.5 s while held, and the
                                         // PC releases a key not refreshed
                                         // for 1.5 s
  {"type":"clipboard_set",   "text":<str>}   // phone text → PC clipboard
  {"type":"clipboard_get"}                   // reply: one "clipboard" frame
  {"type":"clipboard_watch", "on":<bool>}    // push PC changes to this session

  {"type":"file_start",  "id":<str>, "name":<str>, "size":<int>}
  {"type":"file_chunk",  "id":<str>, "seq":<int>, "data":<base64>}
  {"type":"file_end",    "id":<str>}
  {"type":"file_cancel", "id":<str>}
     // id: 1–64 chars; size: 0..2 GiB; seq: 0, 1, 2…; data: ≤ 32 KB raw.
     // Saved by server/file_receiver.py to Downloads\\RemoteTouchpad.

Replies (PC → phone), sent through the Session:
  {"type":"clipboard", "text":<str>, "truncated":<bool>}   // "" = no text
  {"type":"file_ack",   "id":<str>, "seq":<int>}           // chunk on disk
  {"type":"file_saved", "id":<str>, "name":<str>, "path":<str>}
  {"type":"file_error", "id":<str>, "reason":"bad_request"|"too_large"|
       "no_space"|"busy"|"bad_sequence"|"size_mismatch"|"write_failed"}

The clipboard and file packets need the sending Session (to reply, or to
watch), so parse_and_execute() takes it as a second argument;
session_closed() ends that session's watch and deletes its partial files.

Design notes
------------
* parse_and_execute() is pure Python - no I/O, no blocking.
* Unknown packet types log a warning but do NOT raise.
* Malformed arguments log an error but do NOT raise.
* All type coercion happens here; ActionExecutor receives typed values.
* Method is called directly from the asyncio event loop; it must never
  block for meaningful time.
"""

from __future__ import annotations

from typing import Any, Callable, Optional

from server.action_executor import HOTKEY_MAX_KEYS, PRESENT_ACTIONS, ActionExecutor
from server.file_receiver import MAX_CHUNK_B64
from server.keys import KEYS
from utils.logger import get_logger


class CommandParser:
    def __init__(self, executor: ActionExecutor,
                 clipboard: Optional[Any] = None,
                 files: Optional[Any] = None) -> None:
        self._executor = executor
        self._clipboard = clipboard   # server.clipboard.ClipboardService
        self._files = files           # server.file_receiver.FileReceiver
        self._log = get_logger(self.__class__.__name__)

        ex = self._executor

        # Primary dispatch: packet["type"] -> handler(packet)
        self._handlers: dict[str, Callable[[dict], None]] = {
            "move":         self._handle_move,
            "click":        self._handle_click,
            "scroll":       self._handle_scroll,
            "scroll_fling": self._handle_scroll_fling,
            "zoom":         self._handle_zoom,
            "key":          self._handle_key,
            "action":       self._handle_action,
            "drag":         self._handle_drag,
            "present":      self._handle_present,
            "laser":        self._handle_laser,
            "hotkey":       self._handle_hotkey,
            "key_down":     self._handle_key_down,
            "key_up":       self._handle_key_up,
        }

        # Packets that need the sending Session: handler(packet, session)
        self._session_handlers: dict[str, Callable[[dict, Any], None]] = {
            "clipboard_set":   self._handle_clipboard_set,
            "clipboard_get":   self._handle_clipboard_get,
            "clipboard_watch": self._handle_clipboard_watch,
            "file_start":      self._handle_file_start,
            "file_chunk":      self._handle_file_chunk,
            "file_end":        self._handle_file_end,
            "file_cancel":     self._handle_file_cancel,
        }

        # Named system actions dispatched through {"type":"action","name":"..."}
        self._actions: dict[str, Callable[[], None]] = {
            "alt_tab":     ex.alt_tab,
            "win_d":       ex.win_d,
            "enter":       ex.enter,
            "backspace":   ex.backspace,
            "volume_up":   ex.volume_up,
            "volume_down": ex.volume_down,
            "mute":        ex.mute,
            "app_prev":     ex.app_prev,
            "app_next":     ex.app_next,
            "task_view":    ex.task_view,
            "desktop_prev": ex.desktop_prev,
            "desktop_next": ex.desktop_next,
            "media_play_pause": ex.media_play_pause,
            "media_next":       ex.media_next,
            "media_prev":       ex.media_prev,
            "media_stop":       ex.media_stop,
        }

        self._log.info(
            "CommandParser ready. %d packet types, %d named actions.",
            len(self._handlers) + len(self._session_handlers),
            len(self._actions),
        )

    # -- Public API ------------------------------------------------------------

    def parse_and_execute(self, packet: dict, session: Optional[Any] = None) -> None:
        """
        Dispatch a single pre-parsed JSON dict to the appropriate
        ActionExecutor method or, for clipboard and file packets, to that
        service along with the sending ``session``.  Never raises; all
        errors are logged.
        """
        ptype = str(packet.get("type", "")).lower()
        if not ptype:
            self._log.warning("Packet missing 'type': %r", packet)
            return

        session_handler = self._session_handlers.get(ptype)
        if session_handler is not None:
            self._dispatch_session(ptype, session_handler, packet, session)
            return

        handler = self._handlers.get(ptype)
        if handler is None:
            self._log.warning("Unknown packet type: %r", ptype)
            return

        try:
            handler(packet)
        except (KeyError, ValueError, TypeError) as exc:
            self._log.error("Argument error for %r: %s", packet, exc)
        except Exception as exc:
            self._log.error("Unexpected parse error for %r: %s", packet, exc)

    def _dispatch_session(self, ptype: str, handler: Callable[[dict, Any], None],
                          packet: dict, session: Optional[Any]) -> None:
        # These packets carry clipboard text or file bytes: log the type,
        # never the packet.
        service = self._files if ptype.startswith("file_") else self._clipboard
        if service is None or session is None:
            self._log.warning("Dropped %s: no service or session", ptype)
            return
        try:
            handler(packet, session)
        except Exception as exc:
            self._log.error("Error handling %s: %s", ptype, type(exc).__name__)

    def session_closed(self, session: Any) -> None:
        """End ``session``'s clipboard watch and delete its partial files.
        Called for every closing connection; never raises."""
        for name, service in (("clipboard", self._clipboard), ("files", self._files)):
            if service is None:
                continue
            try:
                service.drop(session)
            except Exception as exc:
                self._log.error("%s drop failed: %s", name, exc)

    def on_client_disconnected(self, keep_device_state: bool = False) -> None:
        """Release held inputs when a client goes away.

        Called from the WebSocket handler's finally block. Without it, a
        client dropping mid-drag or mid-pinch leaves the mouse button or
        Ctrl held down indefinitely.

        ``keep_device_state`` is set when the same phone still has another
        live session (it reconnected while this socket was timing out), so
        the laser it turned back on stays on and the keys it holds stay down.
        """
        try:
            if keep_device_state:
                self._executor.release_all(keep_device_state=True)
            else:
                self._executor.release_all()
        except Exception as exc:
            self._log.error("release_all() failed: %s", exc)

    # -- Private handlers ------------------------------------------------------

    def _handle_move(self, p: dict) -> None:
        """{"type":"move","dx":<float>,"dy":<float>}"""
        self._executor.move(float(p["dx"]), float(p["dy"]))

    def _handle_click(self, p: dict) -> None:
        """{"type":"click","button":"left"|"right"|"double"}"""
        self._executor.click(str(p["button"]))

    def _handle_scroll(self, p: dict) -> None:
        """{"type":"scroll","dx":<float>,"dy":<float>}

        +dy scrolls the view up, +dx scrolls it right. Units are 1/120 notch.
        """
        self._executor.scroll(float(p["dx"]), float(p["dy"]))

    def _handle_scroll_fling(self, p: dict) -> None:
        """{"type":"scroll_fling","vx":<float>,"vy":<float>}  (0,0) cancels"""
        self._executor.scroll_fling(float(p["vx"]), float(p["vy"]))

    def _handle_zoom(self, p: dict) -> None:
        """{"type":"zoom","phase":"start"|"update"|"end","scale":<float>}

        `scale` is a per-tick ratio (d_now / d_prev), not cumulative.
        """
        phase = str(p.get("phase", "")).lower()
        if phase == "start":
            self._executor.zoom_start()
        elif phase == "update":
            self._executor.zoom_update(float(p["scale"]))
        elif phase == "end":
            self._executor.zoom_end()
        else:
            self._log.warning("Unknown zoom phase: %r", phase)

    def _handle_key(self, p: dict) -> None:
        """{"type":"key","text":<str>}"""
        self._executor.key(str(p["text"]))

    def _handle_action(self, p: dict) -> None:
        """{"type":"action","name":"alt_tab"|"win_d"|"enter"|...}"""
        name = str(p.get("name", "")).lower()
        fn = self._actions.get(name)
        if fn is not None:
            fn()
        else:
            self._log.warning("Unknown action name: %r", name)

    def _handle_drag(self, p: dict) -> None:
        """{"type":"drag","state":"start"|"end"}"""
        state = str(p.get("state", "")).lower()
        if state == "start":
            self._executor.drag_start()
        elif state == "end":
            self._executor.drag_end()
        else:
            self._log.warning("Unknown drag state: %r", state)

    def _handle_present(self, p: dict) -> None:
        """{"type":"present","action":"next"|"prev"|"start"|"end"|"black"}"""
        action = str(p.get("action", "")).lower()
        if action in PRESENT_ACTIONS:
            self._executor.present(action)
        else:
            self._log.warning("Unknown present action: %r", action)

    def _handle_laser(self, p: dict) -> None:
        """{"type":"laser","on":<bool>} — strictly a JSON bool."""
        on = p.get("on")
        if isinstance(on, bool):
            self._executor.set_laser(on)
        else:
            self._log.warning("Bad laser packet (on must be a bool): %r", p)

    def _handle_hotkey(self, p: dict) -> None:
        """{"type":"hotkey","keys":[<str>, ...]} — 1–HOTKEY_MAX_KEYS distinct
        names, each exactly as spelled in server/keys.py:KEYS."""
        names = p.get("keys")
        if (
            isinstance(names, list)
            and 1 <= len(names) <= HOTKEY_MAX_KEYS
            and all(isinstance(n, str) and n in KEYS for n in names)
            and len(set(names)) == len(names)
        ):
            self._executor.hotkey(list(names))
        else:
            self._log.warning("Bad hotkey packet: %r", p)

    def _held_key(self, p: dict) -> str | None:
        key = p.get("key")
        if isinstance(key, str) and key in KEYS:
            return key
        self._log.warning("Bad %s packet: %r", p.get("type"), p)
        return None

    def _handle_key_down(self, p: dict) -> None:
        """{"type":"key_down","key":<str>} — press, or refresh a held key."""
        key = self._held_key(p)
        if key is not None:
            self._executor.key_down(key)

    def _handle_key_up(self, p: dict) -> None:
        """{"type":"key_up","key":<str>}"""
        key = self._held_key(p)
        if key is not None:
            self._executor.key_up(key)

    def _handle_clipboard_set(self, p: dict, session: Any) -> None:
        """{"type":"clipboard_set","text":<str>}"""
        text = p.get("text")
        if isinstance(text, str):
            self._clipboard.set(text)
        else:
            self._log.warning("Bad clipboard_set packet: text must be a string")

    def _handle_clipboard_get(self, p: dict, session: Any) -> None:
        """{"type":"clipboard_get"}"""
        self._clipboard.get(session)

    def _handle_clipboard_watch(self, p: dict, session: Any) -> None:
        """{"type":"clipboard_watch","on":<bool>} — strictly a JSON bool."""
        on = p.get("on")
        if isinstance(on, bool):
            self._clipboard.watch(session, on)
        else:
            self._log.warning("Bad clipboard_watch packet (on must be a bool): %r", p)

    # File packets: field types are checked here; sizes, sequence and base64
    # on the receiver's worker thread.

    @staticmethod
    def _file_id(p: dict) -> Optional[str]:
        fid = p.get("id")
        if isinstance(fid, str) and 1 <= len(fid) <= 64:
            return fid
        return None

    @staticmethod
    def _is_int(v: Any) -> bool:
        return isinstance(v, int) and not isinstance(v, bool)

    def _handle_file_start(self, p: dict, session: Any) -> None:
        """{"type":"file_start","id":<str>,"name":<str>,"size":<int>}"""
        fid = self._file_id(p)
        if fid is None:
            self._log.warning("Bad file_start packet: bad id")
            return
        name, size = p.get("name"), p.get("size")
        if not isinstance(name, str) or not self._is_int(size) or size < 0:
            self._log.warning("Bad file_start packet: bad name or size")
            # The id is good, so tell the phone rather than leave it waiting.
            session.send({"type": "file_error", "id": fid, "reason": "bad_request"})
            return
        self._files.start(session, fid, name, size)

    def _handle_file_chunk(self, p: dict, session: Any) -> None:
        """{"type":"file_chunk","id":<str>,"seq":<int>,"data":<base64>}"""
        fid, seq, data = self._file_id(p), p.get("seq"), p.get("data")
        if (fid is None or not self._is_int(seq) or seq < 0
                or not isinstance(data, str) or len(data) > MAX_CHUNK_B64):
            self._log.warning("Bad file_chunk packet dropped")
            return
        self._files.chunk(session, fid, seq, data)

    def _handle_file_end(self, p: dict, session: Any) -> None:
        """{"type":"file_end","id":<str>}"""
        fid = self._file_id(p)
        if fid is None:
            self._log.warning("Bad file_end packet: bad id")
            return
        self._files.end(session, fid)

    def _handle_file_cancel(self, p: dict, session: Any) -> None:
        """{"type":"file_cancel","id":<str>}"""
        fid = self._file_id(p)
        if fid is None:
            self._log.warning("Bad file_cancel packet: bad id")
            return
        self._files.cancel(session, fid)
