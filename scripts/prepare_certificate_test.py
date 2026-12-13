"""Create throwaway certificate and plug-in fixtures in an isolated CI simulator."""
from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import uuid
from zipfile import ZIP_DEFLATED, ZipFile


def prepare(simulator, plugins_only=False):
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise SystemExit("Use a disposable GitHub Actions simulator.")
    os.umask(0o077)
    bundle = "com.hamizdev.signdock"
    app = Path("DerivedData/Build/Products/Debug-iphonesimulator/SignDock.app")
    subprocess.run(["xcrun", "simctl", "install", simulator, str(app)], check=True)
    data = subprocess.check_output(["xcrun", "simctl", "get_app_container", simulator, bundle, "data"], text=True).strip()
    documents = Path(data) / "Documents"
    documents.mkdir(exist_ok=True)
    local_files = documents / "文件"
    local_files.mkdir(exist_ok=True)
    info = {
        "CFBundleIdentifier": "com.example.signdock.pluginfixture",
        "CFBundleDisplayName": "插件验收示例",
        "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "1",
    }
    with ZipFile(local_files / "Plugin-Fixture.ipa", "x", ZIP_DEFLATED) as fixture:
        fixture.writestr("Payload/Fixture.app/Info.plist", plistlib.dumps(info))
    with ZipFile(local_files / "Plugins.zip", "x", ZIP_DEFLATED) as fixture:
        fixture.writestr("Fixture.bundle/style.txt", "SignDock UI test resource")
    if plugins_only:
        return
    with tempfile.TemporaryDirectory() as directory:
        def openssl(*args):
            return subprocess.check_output(["openssl", *args], cwd=directory, stderr=subprocess.DEVNULL)

        openssl("req", "-new", "-newkey", "rsa:2048", "-x509", "-nodes", "-days", "1",
                "-subj", "/CN=SignDock Test/OU=TESTTEAM01", "-out", "test.crt", "-keyout", "test.key")
        # An empty password is valid. The disposable key is never stored in the
        # repository, DerivedData cache, or uploaded verification artifacts.
        identity = openssl("pkcs12", "-export", "-in", "test.crt", "-inkey", "test.key",
                           "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES",
                           "-macalg", "sha1", "-passout", "pass:")
        der = openssl("x509", "-in", "test.crt", "-outform", "DER")
    profile = {
        "Name": "SignDock 测试应用", "UUID": str(uuid.uuid4()), "TeamIdentifier": ["TESTTEAM01"],
        "ExpirationDate": datetime.now(timezone.utc).replace(tzinfo=None) + timedelta(days=1),
        "DeveloperCertificates": [der],
        "Entitlements": {
            "application-identifier": "TESTTEAM01.com.example.demo",
            "aps-environment": "development",
            "com.apple.security.application-groups": ["group.com.example.demo"],
            "com.apple.developer.associated-domains": ["applinks:example.com"],
            "com.apple.developer.applesignin": ["Default"],
            "keychain-access-groups": ["TESTTEAM01.*"],
            "com.apple.developer.team-identifier": "TESTTEAM01",
            "get-task-allow": False,
        }
    }
    with (documents / "SignDock-Test.P12").open("xb") as f:
        f.write(identity)
    with (documents / "SignDock-Test.mobileprovision").open("xb") as f:
        plistlib.dump(profile, f)


if __name__ == "__main__":
    prepare(os.environ["SIGNDOCK_SIM_ID"], plugins_only="--plugins-only" in sys.argv[1:])
