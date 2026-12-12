#!/usr/bin/env python3
"""Extract Messenger/Facebook session cookies from macOS browsers or an isolated web login."""

from __future__ import annotations

import argparse
import base64
import ctypes
import ctypes.util
import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from typing import Dict, Iterable, List, Optional, Tuple

TARGET_COOKIE_NAMES = ("c_user", "xs", "datr", "sb", "fr")
DOMAIN_PRIORITY = (
    ".messenger.com",
    "www.messenger.com",
    "messenger.com",
    ".facebook.com",
    "www.facebook.com",
    "facebook.com",
)


@dataclass(frozen=True)
class ChromiumBrowser:
    name: str
    keychain_service: str
    user_data_dir: str
    executable_path: str


CHROMIUM_BROWSERS: Tuple[ChromiumBrowser, ...] = (
    ChromiumBrowser(
        name="Microsoft Edge",
        keychain_service="Microsoft Edge Safe Storage",
        user_data_dir=os.path.expanduser("~/Library/Application Support/Microsoft Edge"),
        executable_path="/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    ),
    ChromiumBrowser(
        name="Google Chrome",
        keychain_service="Chrome Safe Storage",
        user_data_dir=os.path.expanduser("~/Library/Application Support/Google/Chrome"),
        executable_path="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    ),
    ChromiumBrowser(
        name="Brave",
        keychain_service="Brave Safe Storage",
        user_data_dir=os.path.expanduser("~/Library/Application Support/BraveSoftware/Brave-Browser"),
        executable_path="/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
    ),
    ChromiumBrowser(
        name="Arc",
        keychain_service="Arc Safe Storage",
        user_data_dir=os.path.expanduser("~/Library/Application Support/Arc/User Data"),
        executable_path="/Applications/Arc.app/Contents/MacOS/Arc",
    ),
)


# CommonCrypto constants on macOS
_KCC_DECRYPT = 1
_KCC_ALGORITHM_AES = 0
_KCC_OPTION_PKCS7_PADDING = 1
_KCC_SUCCESS = 0

_LIBSYSTEM_PATH = ctypes.util.find_library("System") or "/usr/lib/libSystem.B.dylib"
_LIBSYSTEM = ctypes.CDLL(_LIBSYSTEM_PATH)
_LIBSYSTEM.CCCrypt.argtypes = [
    ctypes.c_uint32,  # op
    ctypes.c_uint32,  # alg
    ctypes.c_uint32,  # options
    ctypes.c_void_p,  # key
    ctypes.c_size_t,  # keyLength
    ctypes.c_void_p,  # iv
    ctypes.c_void_p,  # dataIn
    ctypes.c_size_t,  # dataInLength
    ctypes.c_void_p,  # dataOut
    ctypes.c_size_t,  # dataOutAvailable
    ctypes.POINTER(ctypes.c_size_t),  # dataOutMoved
]
_LIBSYSTEM.CCCrypt.restype = ctypes.c_int32

_KEY_CACHE: Dict[str, bytes] = {}


def get_chromium_aes_key(keychain_service: str) -> bytes:
    """Derives the 16-byte AES-128 key from macOS Keychain Safe Storage."""
    if keychain_service in _KEY_CACHE:
        return _KEY_CACHE[keychain_service]

    password_bytes = b"peanuts"
    try:
        proc = subprocess.run(
            ["security", "find-generic-password", "-wa", keychain_service],
            capture_output=True,
            text=True,
            timeout=5,
        )
        if proc.returncode == 0:
            secret = proc.stdout.strip()
            if secret:
                password_bytes = secret.encode("utf-8")
    except Exception:
        pass

    key = hashlib.pbkdf2_hmac("sha1", password_bytes, b"saltysalt", 1003, 16)
    _KEY_CACHE[keychain_service] = key
    return key


def decrypt_chromium_cookie_value(encrypted_value: bytes, key: bytes) -> str:
    """Decrypts a Chromium v10/v11 AES-128-CBC cookie value on macOS."""
    if not encrypted_value:
        return ""

    if not (encrypted_value.startswith(b"v10") or encrypted_value.startswith(b"v11")):
        return encrypted_value.decode("utf-8", errors="ignore")

    ciphertext = encrypted_value[3:]
    if not ciphertext:
        return ""

    iv = b" " * 16
    out_buf = ctypes.create_string_buffer(len(ciphertext) + 16)
    out_moved = ctypes.c_size_t(0)

    status = _LIBSYSTEM.CCCrypt(
        _KCC_DECRYPT,
        _KCC_ALGORITHM_AES,
        _KCC_OPTION_PKCS7_PADDING,
        key,
        len(key),
        iv,
        ciphertext,
        len(ciphertext),
        out_buf,
        len(out_buf),
        ctypes.byref(out_moved),
    )
    if status != _KCC_SUCCESS:
        return ""

    decrypted = out_buf.raw[: out_moved.value]
    if not decrypted:
        return ""

    # Chromium v24+ prepends a 32-byte SHA-256 domain hash before the cookie value.
    if len(decrypted) > 32:
        prefix = decrypted[:32]
        rest = decrypted[32:]
        has_non_printable = any(b < 0x20 or b > 0x7E for b in prefix)
        try:
            decoded_rest = rest.decode("utf-8")
            if has_non_printable or decoded_rest:
                return decoded_rest
        except UnicodeDecodeError:
            pass

    return decrypted.decode("utf-8", errors="ignore")


def _copy_sqlite_to_temp(db_path: str, tmp_dir: str) -> str:
    dst = os.path.join(tmp_dir, "cookies.sqlite")
    shutil.copy2(db_path, dst)
    for suffix in ("-wal", "-shm", "-journal"):
        sidecar = db_path + suffix
        if os.path.exists(sidecar):
            try:
                shutil.copy2(sidecar, dst + suffix)
            except OSError:
                pass
    return dst


def _domain_rank(host: str) -> int:
    h = host.lower()
    for idx, candidate in enumerate(DOMAIN_PRIORITY):
        if h == candidate:
            return idx
    if "messenger.com" in h:
        return len(DOMAIN_PRIORITY)
    if "facebook.com" in h:
        return len(DOMAIN_PRIORITY) + 1
    return len(DOMAIN_PRIORITY) + 2


def _select_best_cookies(rows: Iterable[Tuple[str, str, str]]) -> List[Dict[str, str]]:
    """Selects best Messenger/Facebook cookies keyed by name, preferring .messenger.com."""
    best_by_name: Dict[str, Tuple[int, str]] = {}
    for host, name, value in rows:
        if name not in TARGET_COOKIE_NAMES or not value:
            continue
        rank = _domain_rank(host)
        prev = best_by_name.get(name)
        if prev is None or rank < prev[0]:
            best_by_name[name] = (rank, value)

    if "c_user" not in best_by_name or "xs" not in best_by_name:
        return []

    return [
        {"name": name, "value": best_by_name[name][1]}
        for name in TARGET_COOKIE_NAMES
        if name in best_by_name
    ]


def read_chromium_cookies_db(db_path: str, keychain_service: str) -> List[Dict[str, str]]:
    """Reads and decrypts target cookies from a Chromium Cookies SQLite database."""
    if not os.path.isfile(db_path):
        return []

    with tempfile.TemporaryDirectory(prefix="mn_cookies_") as tmp_dir:
        try:
            copied_db = _copy_sqlite_to_temp(db_path, tmp_dir)
        except OSError:
            return []

        conn = None
        try:
            conn = sqlite3.connect(copied_db)
            cur = conn.cursor()
            placeholders = ",".join("?" for _ in TARGET_COOKIE_NAMES)
            query = (
                "SELECT host_key, name, value, encrypted_value "
                "FROM cookies "
                f"WHERE name IN ({placeholders}) "
                "AND (host_key LIKE '%messenger.com%' OR host_key LIKE '%facebook.com%')"
            )
            cur.execute(query, TARGET_COOKIE_NAMES)
            raw_rows = cur.fetchall()
        except sqlite3.Error:
            return []
        finally:
            if conn is not None:
                conn.close()

    if not raw_rows:
        return []

    aes_key: Optional[bytes] = None
    parsed_rows: List[Tuple[str, str, str]] = []
    for host_key, name, value, encrypted_value in raw_rows:
        cookie_val = value or ""
        if not cookie_val and encrypted_value:
            if aes_key is None:
                aes_key = get_chromium_aes_key(keychain_service)
            if isinstance(encrypted_value, memoryview):
                encrypted_value = encrypted_value.tobytes()
            cookie_val = decrypt_chromium_cookie_value(encrypted_value, aes_key)
        if cookie_val:
            parsed_rows.append((host_key or "", name, cookie_val))

    return _select_best_cookies(parsed_rows)


def _chromium_profile_cookie_paths(user_data_dir: str) -> List[str]:
    if not os.path.isdir(user_data_dir):
        return []
    candidates: List[str] = []
    profiles = [os.path.join(user_data_dir, "Default")]
    try:
        for entry in sorted(os.listdir(user_data_dir)):
            if entry.startswith("Profile "):
                profiles.append(os.path.join(user_data_dir, entry))
    except OSError:
        pass

    # Chromium moved the cookie database from <profile>/Cookies to
    # <profile>/Network/Cookies. Check the newer location first, then retain
    # support for older browser versions.
    for profile_dir in profiles:
        for relative_path in (os.path.join("Network", "Cookies"), "Cookies"):
            db_path = os.path.join(profile_dir, relative_path)
            if os.path.isfile(db_path):
                candidates.append(db_path)
    return candidates


def read_firefox_cookies() -> List[Dict[str, str]]:
    """Reads plaintext Messenger/Facebook cookies from Firefox profiles."""
    profiles_dir = os.path.expanduser("~/Library/Application Support/Firefox/Profiles")
    if not os.path.isdir(profiles_dir):
        return []

    try:
        profile_entries = sorted(os.listdir(profiles_dir))
    except OSError:
        return []

    for entry in profile_entries:
        db_path = os.path.join(profiles_dir, entry, "cookies.sqlite")
        if not os.path.isfile(db_path):
            continue
        with tempfile.TemporaryDirectory(prefix="mn_ff_cookies_") as tmp_dir:
            try:
                copied_db = _copy_sqlite_to_temp(db_path, tmp_dir)
            except OSError:
                continue

            conn = None
            try:
                conn = sqlite3.connect(copied_db)
                cur = conn.cursor()
                placeholders = ",".join("?" for _ in TARGET_COOKIE_NAMES)
                query = (
                    "SELECT host, name, value "
                    "FROM moz_cookies "
                    f"WHERE name IN ({placeholders}) "
                    "AND (host LIKE '%messenger.com%' OR host LIKE '%facebook.com%')"
                )
                cur.execute(query, TARGET_COOKIE_NAMES)
                rows = [(r[0] or "", r[1], r[2] or "") for r in cur.fetchall()]
            except sqlite3.Error:
                continue
            finally:
                if conn is not None:
                    conn.close()

        cookies = _select_best_cookies(rows)
        if cookies:
            return cookies

    return []


def grab_from_existing_browsers() -> Tuple[List[Dict[str, str]], Optional[str]]:
    """Scans installed macOS browsers for an active Messenger/Facebook session."""
    for browser in CHROMIUM_BROWSERS:
        for db_path in _chromium_profile_cookie_paths(browser.user_data_dir):
            cookies = read_chromium_cookies_db(db_path, browser.keychain_service)
            if cookies:
                return cookies, browser.name

    ff_cookies = read_firefox_cookies()
    if ff_cookies:
        return ff_cookies, "Firefox"

    return [], None


def find_installed_chromium_browser() -> Optional[ChromiumBrowser]:
    for browser in CHROMIUM_BROWSERS:
        if os.path.isfile(browser.executable_path) and os.access(browser.executable_path, os.X_OK):
            return browser
    return None


def grab_via_browser_login(timeout_sec: int = 180) -> Tuple[List[Dict[str, str]], Optional[str]]:
    """Launches an isolated Chromium app window to messenger.com and captures c_user + xs."""
    browser = find_installed_chromium_browser()
    if browser is None:
        raise RuntimeError(
            "No supported Chromium browser (Microsoft Edge, Google Chrome, Brave, or Arc) was found in /Applications."
        )

    profile_dir = os.path.expanduser("~/Library/Application Support/MessengerNative/BrowserAuthProfile")
    os.makedirs(profile_dir, exist_ok=True)
    cookies_db = os.path.join(profile_dir, "Default", "Cookies")

    cmd = [
        browser.executable_path,
        f"--user-data-dir={profile_dir}",
        "--app=https://www.messenger.com/",
        "--no-first-run",
        "--no-default-browser-check",
    ]
    proc = subprocess.Popen(
        cmd,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )

    deadline = time.monotonic() + timeout_sec
    try:
        while time.monotonic() < deadline:
            cookies = read_chromium_cookies_db(cookies_db, browser.keychain_service)
            if cookies:
                return cookies, browser.name
            if proc.poll() is not None:
                # Give SQLite a brief moment to flush on exit, then check once more.
                time.sleep(0.3)
                cookies = read_chromium_cookies_db(cookies_db, browser.keychain_service)
                if cookies:
                    return cookies, browser.name
                raise RuntimeError("Browser window was closed before Messenger sign-in completed.")
            time.sleep(1.0)
        raise RuntimeError("Timed out waiting for Messenger sign-in in browser.")
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()


def emit_cookies(cookies: List[Dict[str, str]], print_only: bool) -> None:
    payload = json.dumps(cookies, separators=(",", ":"))
    if print_only:
        print(payload)
        return

    encoded = base64.urlsafe_b64encode(payload.encode("utf-8")).decode("ascii")
    url = f"messengernative://import?data={encoded}"
    subprocess.run(["open", url], check=True)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Extract Messenger/Facebook session cookies for MessengerNative."
    )
    mode_group = parser.add_mutually_exclusive_group(required=True)
    mode_group.add_argument(
        "--from-browser",
        action="store_true",
        help="Read existing Messenger/Facebook cookies from Edge, Chrome, Brave, Arc, or Firefox.",
    )
    mode_group.add_argument(
        "--login",
        action="store_true",
        help="Open an isolated browser window to messenger.com and capture session cookies after sign-in.",
    )
    parser.add_argument(
        "--print-only",
        action="store_true",
        help="Print JSON cookies to stdout instead of opening messengernative://import.",
    )
    args = parser.parse_args()

    try:
        if args.from_browser:
            cookies, _source = grab_from_existing_browsers()
            if not cookies:
                print(
                    "No active Messenger session (c_user + xs) found in Edge, Chrome, Brave, Arc, or Firefox. "
                    "Sign in to messenger.com in your browser or use 'Open Web Login & Auto-Capture'.",
                    file=sys.stderr,
                )
                return 1
        else:
            cookies, _source = grab_via_browser_login(timeout_sec=180)

        emit_cookies(cookies, print_only=args.print_only)
        return 0
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
