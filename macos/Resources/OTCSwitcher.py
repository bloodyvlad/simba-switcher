"""Local editor adapter for Simba Switcher, installed in Packages/OTCSwitcher/."""
import ctypes
import fcntl
import json
import os
import plistlib
import socket
import stat
import struct
import threading
import time
import uuid

import sublime
import sublime_plugin


_instance = uuid.uuid4().hex
_server = None
_lock = None
_path = None
_commands = {}
_focused_view = None
_carbon = None
_MAX_UTF16 = 65536
# JSON may hex-escape every unit of both the saved and replacement selections.
_MAX_FRAME = 12 * _MAX_UTF16 + 8192


def _owns_focus():
    if _carbon is None:
        return False
    serial = (ctypes.c_uint32 * 2)()
    pid = ctypes.c_int()
    return (_carbon.GetFrontProcess(ctypes.byref(serial)) == 0
            and _carbon.GetProcessPID(ctypes.byref(serial), ctypes.byref(pid)) == 0
            and pid.value == os.getppid())


def _editor():
    if not _owns_focus():
        return None
    window = sublime.active_window()
    view = window.active_view() if window else None
    if (view is None or not view.is_valid() or view.is_read_only() or view.element()
            or not view.sheet() or window.active_panel() or len(view.sel()) != 1
            or (_focused_view is not None and _focused_view != view.id())):
        return None
    return view


def _focus(view):
    selection = view.sel()[0]
    caret = selection.b
    fresh = (selection.empty() and (caret == 0 or view.substr(sublime.Region(caret - 1, caret)).isspace())
             and (caret == view.size() or view.substr(sublime.Region(caret, caret + 1)).isspace()))
    return {"pid": os.getppid(), "instance": _instance, "window": view.window().id(),
            "view": view.id(), "revision": view.change_count(),
            "anchor": selection.a, "caret": caret, "freshBoundary": fresh}


def _fits_selection(text):
    return (isinstance(text, str) and 0 < len(text) <= _MAX_UTF16
            and len(text.encode("utf-16-le")) <= 2 * _MAX_UTF16)


def _word(view, allow_selection=True, expected_text=None):
    selection = view.sel()[0]
    start, end = selection.begin(), selection.end()
    if not selection.empty():
        if not allow_selection or end - start > _MAX_UTF16:
            return None
        text = view.substr(selection)
        if not _fits_selection(text):
            return None
        return {"focus": _focus(view), "start": start, "text": text, "trailing": ""}
    # Never take a suffix of a larger token or step over line breaks.
    before = view.substr(sublime.Region(max(0, end - 113), end))
    head = before.rstrip(" ")
    trailing = before[len(head):]
    if not head or head[-1].isspace() or len(trailing) > 16:
        return None
    boundary = end == view.size() or view.substr(sublime.Region(end, end + 1)).isspace()
    if not trailing and not boundary:
        return None
    if isinstance(expected_text, str) and " " in expected_text:
        # A pair may span a conjunction, never a partial word or line break.
        if (trailing != " " or len(expected_text) > 96 or not head.endswith(expected_text)
                or not all(expected_text.split(" ")) or expected_text.count(" ") > 2
                or any(not ch.isprintable() or (ch.isspace() and ch != " ") for ch in expected_text)
                or (len(head) > len(expected_text) and not head[-len(expected_text) - 1].isspace())):
            return None
        return {"focus": _focus(view), "start": end - len(trailing) - len(expected_text),
                "text": expected_text, "trailing": trailing, "nextIsBoundary": boundary}
    start_index = len(head) - 1
    while start_index > 0 and not head[start_index - 1].isspace():
        start_index -= 1
    text = head[start_index:]
    if not text or len(text) > 96 or any(ch.isspace() or not ch.isprintable() for ch in text):
        return None
    return {"focus": _focus(view), "start": end - len(trailing) - len(text),
            "text": text, "trailing": trailing, "nextIsBoundary": boundary}


def _matches(view, saved):
    # Check the identity and revision before reading the original range. Older
    # clients omit the optional boundary hints; both are derived from this revision.
    if not isinstance(saved, dict) or not isinstance(saved.get("focus"), dict):
        return False
    focus = _focus(view)
    if any(saved["focus"].get(key) != focus[key]
           for key in ("pid", "instance", "window", "view", "revision", "anchor", "caret")):
        return False
    now = _word(view, expected_text=saved.get("text"))
    return now and all(saved.get(key) == now[key] for key in ("start", "text", "trailing"))


def _kept(view, saved):
    if not isinstance(saved, dict) or not isinstance(saved.get("focus"), dict):
        return False
    before = saved["focus"]
    now = _focus(view)
    text, start = saved.get("text"), saved.get("start")
    if (not isinstance(text, str) or not 0 < len(text) <= 96 or not isinstance(start, int)
            or start < 0 or saved.get("trailing") != " " or before.get("anchor") != before.get("caret")
            or start + len(text) + 1 != before.get("caret")
            or any(before.get(key) != now[key] for key in ("pid", "instance", "window", "view"))
            or before.get("revision") != now["revision"] - 1
            or now["anchor"] != now["caret"] or now["caret"] != before["caret"] + 1):
        return False
    span = view.substr(sublime.Region(start, now["caret"]))
    return len(span) == len(text) + 2 and span[:-1] == text + " " and span[-1].isalpha()


class OtcSwitcherFocusListener(sublime_plugin.EventListener):
    def on_activated(self, view):
        global _focused_view
        _focused_view = view.id()

    def on_deactivated(self, view):
        global _focused_view
        if _focused_view is None or _focused_view == view.id():
            _focused_view = 0


class OtcSwitcherReplaceCommand(sublime_plugin.TextCommand):
    def run(self, edit, ticket):
        job = _commands.pop(ticket, None)
        if not job:
            return
        request, finish = job
        view = _editor()
        saved = request["expected"]
        if (not view or view.id() != self.view.id() or not _matches(view, saved)
                or time.time() > request["deadline"]):
            finish(None)
            return
        text = request["replacement"]
        start = saved["start"]
        old = sublime.Region(start, start + len(saved["text"]))
        selection = view.sel()[0]
        view.replace(edit, old, text)
        end = start + len(text)
        if selection.empty():
            end += len(saved["trailing"])
            updated = sublime.Region(end, end)
        else:
            updated = sublime.Region(start, end) if selection.a < selection.b else sublime.Region(end, start)
        view.sel().clear()
        view.sel().add(updated)

        def committed():
            current = _editor()
            word = _word(current, expected_text=text) if current and current.id() == view.id() else None
            matches = (word and word["text"] == text and word["start"] == start
                       and word["trailing"] == saved["trailing"]
                       and word["focus"]["window"] == saved["focus"]["window"]
                       and word["focus"]["revision"] == saved["focus"]["revision"] + 1
                       and word["focus"]["anchor"] == updated.a and word["focus"]["caret"] == updated.b)
            finish(word if matches else None)

        # Sublime commits the Edit and its change_count when this command returns.
        sublime.set_timeout(committed, 0)


def _dispatch(request, finish):
    view = _editor()
    if (not view or request.get("pid") != os.getppid()
            or time.time() > request["deadline"]):
        finish(None)
    elif request["op"] == "focus":
        finish(_focus(view))
    elif request["op"] in ("word", "caretWord"):
        finish(_word(view, allow_selection=request["op"] == "word"))
    elif request["op"] == "kept":
        finish(_kept(view, request.get("expected")))
    elif request["op"] == "matches":
        finish(bool(_matches(view, request.get("expected"))))
    elif request["op"] == "replace":
        text = request.get("replacement")
        saved = request.get("expected")
        if not _fits_selection(text) or not _matches(view, saved):
            finish(None)
            return
        if view.sel()[0].empty():
            parts, original = text.split(" "), saved["text"].split(" ")
            if (len(text) > 96 or not all(parts) or len(parts) != len(original) or parts[1:-1] != original[1:-1]
                    or any(not ch.isprintable() or (ch.isspace() and ch != " ") for ch in text)):
                finish(None)
                return
        ticket = uuid.uuid4().hex
        _commands[ticket] = (request, finish)
        # No document text enters Sublime's command history.
        view.run_command("otc_switcher_replace", {"ticket": ticket})
        sublime.set_timeout(lambda: _commands.pop(ticket, None), 200)
    else:
        finish(None)


def _trusted_client(conn):
    # LOCAL_PEERPID and getpeereid are populated by the macOS kernel.
    libc = ctypes.CDLL(None)
    uid, gid = ctypes.c_uint(), ctypes.c_uint()
    if libc.getpeereid(conn.fileno(), ctypes.byref(uid), ctypes.byref(gid)) or uid.value != os.geteuid():
        return False
    pid = struct.unpack("i", conn.getsockopt(0, 2, 4))[0]
    path = ctypes.create_string_buffer(4096)
    if pid <= 0 or libc.proc_pidpath(pid, path, len(path)) <= 0:
        return False
    exe = os.fsdecode(path.value)
    if not exe.endswith("/Contents/MacOS/OTCSwitcher"):
        return False
    info = os.path.join(os.path.dirname(os.path.dirname(exe)), "Info.plist")
    with open(info, "rb") as stream:
        plist = plistlib.load(stream) if hasattr(plistlib, "load") else plistlib.readPlist(stream)
    return plist.get("CFBundleIdentifier") == "com.otcsoft.switcher"


def _exchange(conn):
    if not _trusted_client(conn):
        return
    end = time.monotonic() + 0.18
    payload = bytearray()
    while len(payload) < _MAX_FRAME:
        remaining = end - time.monotonic()
        if remaining <= 0:
            return
        conn.settimeout(remaining)
        chunk = conn.recv(min(16384, _MAX_FRAME - len(payload)))
        if not chunk:
            return
        payload.extend(chunk)
        newline = chunk.find(b"\n")
        if newline != -1:
            if newline != len(chunk) - 1:
                return
            break
    if not payload.endswith(b"\n"):
        return
    request = json.loads(payload.decode("utf-8"))
    now = time.time()
    if (not isinstance(request, dict) or not isinstance(request.get("deadline"), (int, float))
            or not now < request["deadline"] <= now + 0.25):
        return
    done = threading.Event()
    result = [None]

    def finish(value):
        result[0] = value
        done.set()

    def dispatch():
        try:
            _dispatch(request, finish)
        except (KeyError, TypeError, ValueError, RuntimeError):
            finish(None)

    sublime.set_timeout(dispatch, 0)
    done.wait(max(0, end - time.monotonic()))
    response = json.dumps({"result": result[0]}, ensure_ascii=False).encode("utf-8") + b"\n"
    remaining = end - time.monotonic()
    if remaining > 0 and len(response) <= _MAX_FRAME:
        conn.settimeout(remaining)
        conn.sendall(response)


def _serve(server):
    while server is _server:
        try:
            conn, _ = server.accept()
        except socket.timeout:
            continue
        except OSError:
            return
        try:
            _exchange(conn)
        except (OSError, ValueError, TypeError, KeyError):
            pass
        finally:
            conn.close()


def plugin_loaded():
    global _carbon, _server, _lock, _path
    if sublime.platform() != "osx":
        return
    _carbon = ctypes.CDLL("/System/Library/Frameworks/Carbon.framework/Carbon")
    directory = "/tmp/otc-switcher-{}".format(os.geteuid())
    os.makedirs(directory, mode=0o700, exist_ok=True)
    attrs = os.lstat(directory)
    if not stat.S_ISDIR(attrs.st_mode) or attrs.st_uid != os.geteuid() or attrs.st_mode & 0o077:
        return
    path = os.path.join(directory, "st4-{}.sock".format(os.getppid()))
    lock = open(path + ".lock", "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        lock.close()
        return
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        if os.path.lexists(path):
            if not stat.S_ISSOCK(os.lstat(path).st_mode):
                raise OSError("Unexpected non-socket at bridge path")
            os.unlink(path)
        server.bind(path)
        os.chmod(path, 0o600)
        server.listen(4)
        server.settimeout(0.3)
    except OSError:
        server.close()
        lock.close()
        raise
    _server, _lock, _path = server, lock, path
    thread = threading.Thread(target=_serve, args=(server,))
    thread.daemon = True
    thread.start()


def plugin_unloaded():
    global _server, _lock, _path
    if _server is not None:
        server, _server = _server, None
        server.close()
        try:
            os.unlink(_path)
        except OSError:
            pass
        _lock.close()
    _commands.clear()
