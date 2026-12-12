#!/usr/bin/env python3
"""SignDock's optional, user-owned IPA installation relay. Python 3.12+, stdlib only."""
from __future__ import annotations

import base64
import hashlib
import hmac
import http.server
import json
import os
import plistlib
import re
import secrets
import shutil
import stat
import tempfile
import threading
import time
import urllib.parse
import uuid
import zipfile
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path


class RequestError(Exception):
    def __init__(self, status: int, message: str):
        self.status, self.message = status, message


@dataclass(frozen=True)
class Settings:
    directory: Path
    public_url: str
    api_token: str
    ttl: int = 900
    maximum: int = 2_000_000_000
    quota: int = 4_000_000_000

    def validate(self):
        url = urllib.parse.urlsplit(self.public_url)
        if (url.scheme != "https" or not url.hostname or url.username or url.password or
                url.path not in ("", "/") or url.query or url.fragment):
            raise ValueError("SIGNDOCK_PUBLIC_URL must be an HTTPS origin")
        if len(self.api_token) < 32 or any(ord(c) < 33 or ord(c) > 126 for c in self.api_token):
            raise ValueError("SIGNDOCK_TOKEN must be at least 32 ASCII characters")
        if not 60 <= self.ttl <= 3600 or not 1 <= self.maximum <= 2_000_000_000 or self.quota < self.maximum:
            raise ValueError("Invalid TTL or storage limits")


def metadata_from_header(value: str | None) -> dict:
    try:
        if value is None or len(value) > 8192:
            raise ValueError()
        data = json.loads(base64.b64decode(value, validate=True))
        if not isinstance(data, dict) or set(data) != {"name", "bundle", "version", "sha256"}:
            raise ValueError()
        if not all(isinstance(v, str) for v in data.values()):
            raise ValueError()
        if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", data["bundle"]) or len(data["bundle"]) > 155:
            raise ValueError()
        if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", data["version"]) or len(data["version"]) > 32:
            raise ValueError()
        if not 1 <= len(data["name"]) <= 128 or any(ord(c) < 32 for c in data["name"]):
            raise ValueError()
        if not re.fullmatch(r"[0-9a-f]{64}", data["sha256"]):
            raise ValueError()
        return data
    except (ValueError, TypeError, KeyError, UnicodeError):
        raise RequestError(400, "Invalid package metadata") from None


def inspect_ipa(path: Path, metadata: dict):
    """Check that upload metadata describes this IPA. Device validates trust on install."""
    try:
        with zipfile.ZipFile(path) as archive:
            entries = archive.infolist()
            if not 1 <= len(entries) <= 150_000 or sum(x.file_size for x in entries) > 8_000_000_000:
                raise ValueError("Archive limits exceeded")
            names = set()
            for entry in entries:
                components = entry.filename.rstrip("/").split("/")
                normalized = entry.filename.rstrip("/").casefold()
                if (len(entry.filename) > 2048 or "\\" in entry.filename or "\0" in entry.filename or
                        any(x in ("", ".", "..") for x in components) or normalized in names or
                        stat.S_ISLNK(entry.external_attr >> 16) or entry.flag_bits & 1):
                    raise ValueError("Unsafe archive")
                names.add(normalized)
            roots = [x for x in entries if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", x.filename)]
            if len(roots) != 1 or roots[0].file_size > 4_000_000:
                raise ValueError("Missing app")
            main = roots[0].filename.removesuffix("Info.plist")
            info = plistlib.loads(archive.read(roots[0]))
            if not isinstance(info, dict):
                raise ValueError("Invalid Info.plist")
            if info.get("CFBundleIdentifier") != metadata["bundle"] or info.get("CFBundleShortVersionString") != metadata["version"]:
                raise ValueError("Metadata mismatch")
            if main + "embedded.mobileprovision" not in archive.namelist() or main + "_CodeSignature/CodeResources" not in archive.namelist():
                raise ValueError("Missing signing resources")
    except (ValueError, KeyError, TypeError, zipfile.BadZipFile, plistlib.InvalidFileException, RuntimeError):
        raise RequestError(422, "Invalid IPA, mismatched metadata or missing signing resources") from None


class Store:
    def __init__(self, settings: Settings):
        settings.validate()
        self.settings = settings
        self.directory = settings.directory
        self.directory.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.lock = threading.RLock()
        self.reserved = 0

    def cleanup(self):
        with self.lock:
            now = time.time()
            for path in self.directory.glob("*.json"):
                try:
                    meta = json.loads(path.read_text())
                    if meta["expiry"] <= now:
                        self.remove(path.stem)
                except (OSError, ValueError, KeyError, TypeError):
                    self.remove(path.stem)
            for path in self.directory.iterdir():
                if path.suffix in (".upload", ".ipa") and path.stat().st_mtime < now - 3600:
                    if path.suffix == ".upload" or not path.with_suffix(".json").exists():
                        path.unlink(missing_ok=True)

    def reserve(self, size: int):
        with self.lock:
            self.cleanup()
            # Active .upload files are covered by their reservations, not counted twice.
            used = sum(p.stat().st_size for p in self.directory.glob("*.ipa"))
            if used + self.reserved + size > self.settings.quota or shutil.disk_usage(self.directory).free < size + 64_000_000:
                raise RequestError(507, "Storage quota exceeded")
            self.reserved += size

    def release(self, size: int):
        with self.lock:
            self.reserved -= size

    def publish(self, file: Path, metadata: dict) -> dict:
        identifier, token = uuid.uuid4().hex, secrets.token_urlsafe(32)
        expiry = time.time() + self.settings.ttl
        record = dict(metadata, expiry=expiry, tokenHash=hashlib.sha256(token.encode()).hexdigest())
        with self.lock:
            target = self.directory / (identifier + ".ipa")
            os.replace(file, target)
            try:
                meta = self.directory / (identifier + ".json")
                with meta.open("x", encoding="utf-8") as stream:
                    json.dump(record, stream)
            except Exception:
                target.unlink(missing_ok=True)
                raise
        return {"id": identifier, "manifestURL": self.url(identifier, "manifest.plist", token),
                "expiresAt": datetime.fromtimestamp(expiry, timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")}

    def url(self, identifier: str, file: str, token: str) -> str:
        return f"{self.settings.public_url.rstrip('/')}/install/{identifier}/{file}?{urllib.parse.urlencode({'token': token})}"

    def authorized(self, identifier: str, token: str) -> dict:
        try:
            record = json.loads((self.directory / (identifier + ".json")).read_text())
            if record["expiry"] <= time.time() or not hmac.compare_digest(record["tokenHash"], hashlib.sha256(token.encode()).hexdigest()):
                raise ValueError()
            return record
        except (OSError, ValueError, KeyError, TypeError):
            raise RequestError(404, "Package unavailable") from None

    def remove(self, identifier: str):
        if not re.fullmatch(r"[a-f0-9]{32}", identifier):
            raise RequestError(404, "Package unavailable")
        with self.lock:
            for suffix in (".ipa", ".json"):
                (self.directory / (identifier + suffix)).unlink(missing_ok=True)


class RelayServer(http.server.ThreadingHTTPServer):
    daemon_threads = True
    def __init__(self, address, store: Store):
        self.store = store
        self.slots = threading.BoundedSemaphore(16)
        super().__init__(address, Handler)

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        super().process_request(request, client_address)

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.slots.release()


class Handler(http.server.BaseHTTPRequestHandler):
    server: RelayServer
    protocol_version = "HTTP/1.1"
    server_version = "SignDock"
    sys_version = ""

    def log_message(self, *args):
        pass  # Installation URLs contain bearer capabilities. Never log them.

    def setup(self):
        super().setup()
        self.connection.settimeout(60)

    def _send(self, status: int, data: bytes, content_type="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def _error(self, error: RequestError):
        self.close_connection = True
        self._send(error.status, json.dumps({"error": error.message}).encode())

    def _auth(self):
        supplied = self.headers.get("Authorization", "")
        expected = "Bearer " + self.server.store.settings.api_token
        if not hmac.compare_digest(supplied.encode(), expected.encode()):
            raise RequestError(401, "Unauthorized")

    def do_POST(self):
        temporary = None
        reserved = 0
        failure = None
        ticket = None
        try:
            if self.path != "/v1/packages":
                raise RequestError(404, "Unknown endpoint")
            self._auth()
            if self.headers.get("Transfer-Encoding") or len(self.headers.get_all("Content-Length", [])) != 1:
                raise RequestError(411, "A single Content-Length is required")
            try:
                size = int(self.headers["Content-Length"])
            except ValueError:
                raise RequestError(400, "Invalid Content-Length") from None
            if not 0 < size <= self.server.store.settings.maximum:
                raise RequestError(413, "Package is too large")
            metadata = metadata_from_header(self.headers.get("X-SignDock-Metadata"))
            self.server.store.reserve(size)
            reserved = size
            fd, path = tempfile.mkstemp(suffix=".upload", dir=self.server.store.directory)
            temporary = Path(path)
            digest = hashlib.sha256()
            deadline = time.monotonic() + 900
            with os.fdopen(fd, "wb") as output:
                remaining = size
                while remaining:
                    if time.monotonic() > deadline:
                        raise RequestError(408, "Upload timed out")
                    chunk = self.rfile.read(min(remaining, 1_048_576))
                    if not chunk:
                        raise RequestError(400, "Incomplete upload")
                    output.write(chunk)
                    digest.update(chunk)
                    remaining -= len(chunk)
            if not hmac.compare_digest(digest.hexdigest(), metadata["sha256"]):
                raise RequestError(422, "Package hash mismatch")
            inspect_ipa(temporary, metadata)
            ticket = self.server.store.publish(temporary, metadata)
        except RequestError as error:
            failure = error
        except (OSError, TimeoutError):
            failure = RequestError(503, "Upload unavailable")
        finally:
            if temporary:
                temporary.unlink(missing_ok=True)
            if reserved:
                self.server.store.release(reserved)
        try:
            if failure:
                self._error(failure)
            else:
                self._send(201, json.dumps(ticket).encode())
        except OSError:
            pass

    def do_DELETE(self):
        try:
            self._auth()
            match = re.fullmatch(r"/v1/packages/([a-f0-9]{32})", self.path)
            if not match:
                raise RequestError(404, "Unknown endpoint")
            self.server.store.remove(match[1])
            self._send(204, b"")
        except RequestError as error:
            self._error(error)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        try:
            parsed = urllib.parse.urlsplit(self.path)
            if parsed.path == "/healthz" and not parsed.query:
                self._send(200, b'{"status":"ok"}')
                return
            match = re.fullmatch(r"/install/([a-f0-9]{32})/(manifest\.plist|app\.ipa)", parsed.path)
            query = urllib.parse.parse_qs(parsed.query, max_num_fields=2)
            if not match or set(query) != {"token"} or len(query["token"]) != 1 or not re.fullmatch(r"[A-Za-z0-9_-]{32,128}", query["token"][0]):
                raise RequestError(404, "Package unavailable")
            identifier, file, token = match[1], match[2], query["token"][0]
            record = self.server.store.authorized(identifier, token)
            if file == "manifest.plist":
                manifest = {"items": [{"assets": [{"kind": "software-package", "url": self.server.store.url(identifier, "app.ipa", token)}],
                                       "metadata": {"bundle-identifier": record["bundle"], "bundle-version": record["version"],
                                                    "kind": "software", "title": record["name"]}}]}
                self._send(200, plistlib.dumps(manifest), "application/xml")
                return
            with (self.server.store.directory / (identifier + ".ipa")).open("rb") as stream:
                size = os.fstat(stream.fileno()).st_size
                start, end = 0, size - 1
                status = 200
                if header := self.headers.get("Range"):
                    requested = re.fullmatch(r"bytes=(\d+)-(\d*)", header)
                    if not requested:
                        raise RequestError(416, "Unsupported range")
                    start, end = int(requested[1]), int(requested[2]) if requested[2] else size - 1
                    if not 0 <= start <= end < size:
                        raise RequestError(416, "Invalid range")
                    status = 206
                self.send_response(status)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(end - start + 1))
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Cache-Control", "no-store")
                self.send_header("X-Content-Type-Options", "nosniff")
                if status == 206:
                    self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
                self.end_headers()
                if self.command != "HEAD":
                    stream.seek(start)
                    remaining = end - start + 1
                    while remaining:
                        data = stream.read(min(remaining, 1_048_576))
                        if not data:
                            break
                        self.wfile.write(data)
                        remaining -= len(data)
        except RequestError as error:
            self._error(error)
        except (ValueError, OSError):
            try:
                self._error(RequestError(404, "Package unavailable"))
            except OSError:
                pass


def main():
    os.umask(0o077)
    settings = Settings(Path(os.environ.get("SIGNDOCK_DATA", "/data")), os.environ["SIGNDOCK_PUBLIC_URL"],
                        os.environ["SIGNDOCK_TOKEN"], ttl=int(os.environ.get("SIGNDOCK_TTL", "900")),
                        quota=int(os.environ.get("SIGNDOCK_QUOTA", "4000000000")))
    store = Store(settings)
    store.cleanup()
    server = RelayServer((os.environ.get("SIGNDOCK_BIND", "127.0.0.1"), int(os.environ.get("PORT", "8080"))), store)
    stop = threading.Event()
    def reap():
        while not stop.wait(60):
            store.cleanup()
    threading.Thread(target=reap, daemon=True).start()
    try:
        server.serve_forever()
    finally:
        stop.set()
        server.server_close()


if __name__ == "__main__":
    main()
