import base64
import hashlib
import http.client
import io
import json
import plistlib
import tempfile
import threading
import time
import unittest
import urllib.parse
import zipfile
from pathlib import Path

from relay import RelayServer, Settings, Store


def package(bundle="com.example.fixture", extra=None):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("Payload/Fixture.app/Info.plist", plistlib.dumps({"CFBundleIdentifier": bundle, "CFBundleShortVersionString": "1.0"}))
        archive.writestr("Payload/Fixture.app/embedded.mobileprovision", b"test profile")
        archive.writestr("Payload/Fixture.app/_CodeSignature/CodeResources", b"test resource envelope")
        if extra:
            archive.writestr(extra, b"bad")
    return data.getvalue()


class RelayTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.token = "local-test-only-" + "x" * 40
        self.store = Store(Settings(Path(self.temp.name), "https://install.example.test", self.token, maximum=100_000, quota=200_000))
        self.server = RelayServer(("127.0.0.1", 0), self.store)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.temp.cleanup()

    def request(self, method, path, data=None, headers=None):
        connection = http.client.HTTPConnection(*self.server.server_address, timeout=3)
        connection.request(method, path, body=data, headers=headers or {})
        response = connection.getresponse()
        result = response.status, dict(response.getheaders()), response.read()
        connection.close()
        return result

    def upload(self, payload=None, authenticated=True, changes=None):
        data = package() if payload is None else payload
        metadata = {"name": "Fixture <&> 测试", "bundle": "com.example.fixture", "version": "1.0", "sha256": hashlib.sha256(data).hexdigest()}
        metadata.update(changes or {})
        headers = {"X-SignDock-Metadata": base64.b64encode(json.dumps(metadata).encode()).decode()}
        if authenticated:
            headers["Authorization"] = "Bearer " + self.token
        return self.request("POST", "/v1/packages", data, headers)

    def get_ticket(self):
        status, _, body = self.upload()
        self.assertEqual(status, 201, body)
        return json.loads(body)

    @staticmethod
    def path(url):
        parsed = urllib.parse.urlsplit(url)
        return parsed.path + "?" + parsed.query

    def test_upload_manifest_range_and_delete(self):
        ticket = self.get_ticket()
        self.assertTrue(ticket["manifestURL"].startswith("https://install.example.test/install/"))
        self.assertNotIn(self.token, ticket["manifestURL"])
        status, headers, body = self.request("GET", self.path(ticket["manifestURL"]))
        self.assertEqual(status, 200)
        self.assertEqual(headers["Cache-Control"], "no-store")
        manifest = plistlib.loads(body)["items"][0]
        self.assertEqual(manifest["metadata"]["title"], "Fixture <&> 测试")
        download = self.path(manifest["assets"][0]["url"])
        status, headers, data = self.request("GET", download, headers={"Range": "bytes=0-9"})
        self.assertEqual(status, 206)
        self.assertEqual(len(data), 10)
        self.assertTrue(headers["Content-Range"].startswith("bytes 0-9/"))
        status, _, _ = self.request("DELETE", "/v1/packages/" + ticket["id"], headers={"Authorization": "Bearer " + self.token})
        self.assertEqual(status, 204)
        self.assertEqual(self.request("GET", download)[0], 404)

    def test_unauthorized_and_oversized_do_not_store(self):
        self.assertEqual(self.upload(authenticated=False)[0], 401)
        self.assertEqual(self.upload(payload=b"x" * 100_001)[0], 413)
        self.assertEqual(list(Path(self.temp.name).iterdir()), [])

    def test_hash_metadata_and_zip_path_rejected(self):
        self.assertEqual(self.upload(changes={"sha256": "0" * 64})[0], 422)
        self.assertEqual(self.upload(payload=package("com.example.wrong"))[0], 422)
        self.assertEqual(self.upload(payload=package(extra="../escape"))[0], 422)
        self.assertEqual(list(Path(self.temp.name).iterdir()), [])
        self.assertEqual(self.store.reserved, 0)

    def test_invalid_download_tokens_and_range(self):
        ticket = self.get_ticket()
        path = self.path(ticket["manifestURL"])
        self.assertEqual(self.request("GET", path.replace("token=", "token=wrong"))[0], 404)
        self.assertEqual(self.request("GET", path + "&token=duplicate")[0], 404)
        ipa = path.replace("manifest.plist", "app.ipa")
        self.assertEqual(self.request("GET", ipa, headers={"Range": "bytes=999999-"})[0], 416)

    def test_expiry_and_cleanup(self):
        ticket = self.get_ticket()
        record = Path(self.temp.name) / (ticket["id"] + ".json")
        data = json.loads(record.read_text())
        data["expiry"] = time.time() - 1
        record.write_text(json.dumps(data))
        self.assertEqual(self.request("GET", self.path(ticket["manifestURL"]))[0], 404)
        self.store.cleanup()
        self.assertEqual(list(Path(self.temp.name).iterdir()), [])

    def test_invalid_configuration_and_metadata(self):
        with self.assertRaises(ValueError):
            Settings(Path(self.temp.name), "http://example.test", self.token).validate()
        with self.assertRaises(ValueError):
            Settings(Path(self.temp.name), "https://example.test/path", self.token).validate()
        self.assertEqual(self.upload(changes={"bundle": "../../bad"})[0], 400)
        self.assertEqual(self.upload(changes={"name": "bad\nheader"})[0], 400)


if __name__ == "__main__":
    unittest.main()
