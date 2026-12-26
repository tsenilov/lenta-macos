#!/usr/bin/env python3
"""Exercise real Sparkle replacement with a disposable bundle and no account."""
import argparse
import base64
from contextlib import contextmanager, ExitStack
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import threading
import time
import uuid
from xml.etree import ElementTree as ET

from launch_report import launch_report, verify_when_idle

ROOT = Path(__file__).resolve().parents[1]
CONFIG = json.loads((ROOT / "Config/Version.json").read_bytes())
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
SIGNER = """
import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
print(key.publicKey.rawRepresentation.base64EncodedString())
fflush(stdout)
for _ in 0..<3 {
    guard let path = readLine() else { exit(2) }
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    print(try key.signature(for: data).base64EncodedString())
    fflush(stdout)
}
"""


def require(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def run(*cmd):
    subprocess.run(cmd, check=True, timeout=120)


def core_objects(products):
    objects = [products / "LentaCore.o"] if (products / "LentaCore.o").is_file() else sorted(
        (products / "LentaCore.build").glob("*.swift.o"))
    require(objects, "missing compiled LentaCore")
    return objects


def compile_probe(products, work, source_root=ROOT):
    sources = ["Diagnostic", "AppUpdateService", "InlineUpdateDriver", "UpdateExercise", "ExerciseArchive",
               "LocalSecretStore", "ArchiveRestoreTransaction", "JournalMigration", "UpdateFeedServer", "Vault"]
    binary = work / "Probe"
    objects = core_objects(products)
    run("xcrun", "swiftc", "-target", "arm64-apple-macosx14.0", "-parse-as-library",
        "-I", products, "-I", products / "Modules", "-F", products, *objects, "-framework", "Sparkle",
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        *(source_root / "Sources/Lenta" / (name + ".swift") for name in sources),
        ROOT / "scripts/SparkleFixture.swift", "-o", binary)
    return binary


def bundle(path, products, binary, identifier, pubkey, version, build, *, separate_host=False,
           app_root=None, launcher=None, native_entry=False, history_only=False):
    contents = path / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "Resources").mkdir()
    name = "Lenta" if app_root else "Probe"
    run("ditto", binary, contents / "MacOS" / name)
    run("ditto", products / "Sparkle.framework", contents / "Frameworks/Sparkle.framework")
    run("ditto", (app_root or ROOT) / "Sources/LentaCore/Resources/LentaLocalizations.json",
        contents / "Resources/LentaLocalizations.json")
    info = dict(CFBundleExecutable=name, CFBundleName=name, CFBundleIdentifier=identifier,
                CFBundlePackageType="APPL", CFBundleShortVersionString=version, CFBundleVersion=str(build),
                LSMinimumSystemVersion="14.0", LSUIElement=True, SUPublicEDKey=pubkey,
                SUVerifyUpdateBeforeExtraction=True, SURequireSignedFeed=True,
                SURequireFeedBundleIdentifier=True, SUSignedFeedFailureExpirationInterval=0.0,
                SUEnableAutomaticChecks=False, SUAutomaticallyUpdate=False, SUSendProfileInfo=False,
                SUEnableInstallerLauncherService=False, NSAppTransportSecurity=dict(NSAllowsLocalNetworking=True),
                FixtureVersion=CONFIG["version"])
    if separate_host:
        info["FixtureSeparateHost"] = True
        info["FixtureNativeEntry"] = native_entry
        info["FixtureHistoryOnly"] = history_only
    if app_root:
        info["SURelaunchHostBundle"] = not native_entry
        if not native_entry:
            info["CFBundleExecutable"] = "SmokeLauncher"
            run("ditto", launcher, contents / "MacOS/SmokeLauncher")
        run("ditto", app_root / "Sources/Lenta/Resources/LentaRibbon.png", contents / "Resources/LentaRibbon.png")
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    run("codesign", "--force", "--deep", "--sign", "-", path)
    run("codesign", "--verify", "--deep", "--strict", path)


@contextmanager
def serve(archive):
    route = "/" + uuid.uuid4().hex + "/Probe.zip"
    hits = []

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != route or self.headers.get("Authorization"):
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(archive)))
            self.end_headers()
            self.wfile.write(archive)
            hits.append(len(archive))

        def log_message(self, *args):
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.timeout = 5
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}{route}", hits
        finally:
            server.shutdown()
            worker.join()


def receipt(file):
    return json.loads(file.read_bytes()) if file.exists() else {}


def host_config(checkout):
    source = (checkout / "Sources/Lenta/LentaApp.swift").read_text()
    require(all(flag in source for flag in ("--smoke-test-output", "--verify-preserved-clip", "smoke-storage",
                                           "LENTA_UPDATE_HISTORY_PRESERVED")), "missing smoke profile support")
    return json.loads((checkout / "Config/Version.json").read_bytes())


def build_hosts(hosts):
    """Build from the two reviewed sources, never an installed app or a release ZIP."""
    versions = [host_config(root) for root in hosts]
    require(versions[1] == CONFIG and versions[0]["build"] < versions[1]["build"], "wrong source versions")
    for root, version in zip(hosts, versions):
        run("git", "-C", root, "diff", "--exit-code", "--quiet", "HEAD", "--",
            "Sources", "Tests", "Config", "Package.swift")
        revision = subprocess.check_output(["git", "-C", root, "rev-parse", "HEAD"], text=True).strip()
        subprocess.run(["xcrun", "swift", "build", "--build-system", "native", "-c", "release",
                        "--build-tests", "-Xswiftc", "-enable-testing", "-Xswiftc", "-gnone", "--skip-update",
                        "--disable-automatic-resolution", "-j", "4"], cwd=root, check=True, timeout=600)
        digest = hashlib.sha256((root / ".build/release/Lenta").read_bytes()).hexdigest()
        print("LENTA_HOST_BUILD", json.dumps(dict(revision=revision, binary=digest, **version)), flush=True)


def verify_clip(binary, env, seed, code):
    result = subprocess.run([binary, "--verify-preserved-clip", seed, "-recordingEnabled", "NO",
                             "-mouse.enabled", "NO", "-updates.automatic", "NO"],
                            env=env, capture_output=True, timeout=20)
    require(result.returncode == code and
            (b"LENTA_UPDATE_HISTORY_PRESERVED" in result.stdout) == (code == 0),
            "unexpected favorite verification")


def seed_migrated_history(case, checkout, env):
    products = checkout / ".build/release"
    helper = case / "SparkleHistoryFixture"
    sources = ["LocalSecretStore", "ArchiveRestoreTransaction", "JournalMigration", "Vault"]
    run("xcrun", "swiftc", "-target", "arm64-apple-macosx14.0", "-parse-as-library",
        "-I", products, "-I", products / "Modules", *core_objects(products),
        *(checkout / "Sources/Lenta" / (name + ".swift") for name in sources),
        ROOT / "scripts/SparkleHistoryFixture.swift", "-o", helper)
    home = case / "seed-home"
    home.mkdir()
    env = dict(env, HOME=str(home), CFFIXED_USER_HOME=str(home))
    local = home / "Library/Application Support/Lenta/Local"
    original, added = str(uuid.uuid4()), str(uuid.uuid4())
    subprocess.run([helper, "legacy", original], env=env, check=True, timeout=20)
    archive, old_key = journal_files(local), history_key_digest(local)
    require(len(archive) == 2, "wrong legacy fixture")
    verify_clip(case / "Lenta.app/Contents/MacOS/Lenta", env, original, 0)
    migrated = check_history_migration(local, archive, old_key)
    key = history_key_digest(local)
    subprocess.run([helper, "append", added], env=env, check=True, timeout=20)
    active = journal_files(local, "Journal-v3")
    require(len(active) == len(migrated) + 2 and migrated.items() <= active.items(),
            "expected one additional v3-only favorite")
    check_preserved_history(local, archive, key, active)
    return home, (original, added)


def prepare_history(case, checkout, already_migrated=False):
    home, temp = case / "home", case / "temp"
    home.mkdir()
    temp.mkdir()
    env = dict(PATH="/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(home), CFFIXED_USER_HOME=str(home),
               TMPDIR=str(temp) + "/", DEVELOPER_DIR=os.environ.get("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer"))
    check = """import Foundation
let env = ProcessInfo.processInfo.environment
let home = URL(fileURLWithPath: env["HOME"]!).resolvingSymlinksInPath().path
for location in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory] {
    let path = FileManager.default.urls(for: location, in: .userDomainMask)[0].resolvingSymlinksInPath().path
    guard path.hasPrefix(home + "/") else { exit(4) }
}
"""
    subprocess.run(["xcrun", "swift", "-e", check], env=env, check=True, timeout=90)
    if already_migrated:
        seed, clips = seed_migrated_history(case, checkout, env)
    else:
        target = case / "lenta-release.fixture"
        target.mkdir()
        subprocess.run(["xcrun", "swift", "test", "--build-system", "native", "-c", "release",
                        "--skip-build", "--disable-automatic-resolution", "--filter",
                        "PortableBackupTests.testFavoriteFixtureSurvivesRestart"], cwd=checkout, timeout=90,
                       env=dict(env, RUNNER_TEMP=str(case), LENTA_EXPORT_SYNTHETIC_PROFILE=str(target)), check=True)
        seed = target / "seed-home"
        clip = str(uuid.UUID((seed / "fixture-id").read_text()))
        clips = (clip,)
    shutil.copytree(seed / "Library/Application Support/Lenta", case / "smoke-storage")
    (case / "smoke-storage").chmod(0o700)
    return env, clips


def check_history(case, environment, clips, expected, migrated_journal=None, *, source=None):
    binary = case / "Lenta.app/Contents/MacOS/Lenta"
    require(hashlib.sha256(binary.read_bytes()).digest() == expected, "wrong executable on disk")
    # Smoke UI startup defers history loading. Use the synchronous verification
    # entry point with a fresh isolated copy of the exact current smoke journal.
    with tempfile.TemporaryDirectory(dir=case) as private:
        home = Path(private).resolve()
        source = source or case / "smoke-storage"
        storage = home / "Library/Application Support/Lenta"
        shutil.copytree(source, storage)
        local = storage / "Local"
        baseline = journal_files(source / "Local")
        require(journal_files(local) == baseline, "fixture copy mismatch")
        if migrated_journal is not None:
            migrated_key = history_key_digest(source / "Local")
            check_preserved_history(local, baseline, migrated_key, migrated_journal)
        env = dict(environment, HOME=str(home), CFFIXED_USER_HOME=str(home))
        for seed, code in [(str(uuid.uuid4()), 1)] + [(clip, 0) for clip in clips]:
            verify_clip(binary, env, seed, code)
            require(journal_files(local) == baseline, "verification changed legacy history")
            if migrated_journal is not None:
                check_preserved_history(local, baseline, migrated_key, migrated_journal)
    print("LENTA_HOST_HISTORY", json.dumps(dict(binary=expected.hex(), favorite=True, favorites=len(clips),
                                                wrong_uuid_rejected=True)), flush=True)
    require(not (case / "smoke.json").exists(), "unexpected normal startup")


def check_archive_signature(case, archive, key, signature):
    # A release asset and its checksum alone do not establish provenance.
    # Exercise the same verifier used by the published-feed check.
    public = case / "fixture-public.txt"
    public.write_text(key + "\n")
    signature_file = case / "fixture-signature.bin"
    verifier = ROOT / "scripts/verify-update-signature.swift"
    for damage, expected in ((True, 1), (False, 0)):
        trial = bytearray(signature)
        if damage:
            trial[0] ^= 1
        signature_file.write_bytes(trial)
        result = subprocess.run(["xcrun", "swift", verifier, archive, public, signature_file],
                                capture_output=True, timeout=60)
        require(result.returncode == expected and
                (b"Published Ed25519 archive signature verified." in result.stdout) == (expected == 0),
                "unexpected result from the archive signature verifier")
    print("LENTA_ARCHIVE_SIGNATURE_OK", hashlib.sha256(archive.read_bytes()).hexdigest(), flush=True)


def sign_fixture(signer, path):
    signer.stdin.write(str(path) + "\n")
    signer.stdin.flush()
    signature = base64.b64decode(signer.stdout.readline().strip(), validate=True)
    require(len(signature) == 64, "fixture signing failed")
    return signature


def fixture_feed(case, identifier, endpoint, data, signature, signer):
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, f"{{{NS}}}bundleIdentifier").text = identifier
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = "Disposable test"
    ET.SubElement(item, f"{{{NS}}}version").text = str(CONFIG["build"])
    ET.SubElement(item, f"{{{NS}}}shortVersionString").text = CONFIG["version"]
    ET.SubElement(item, "enclosure", {"url": endpoint, "length": str(len(data)),
                  "type": "application/octet-stream",
                  f"{{{NS}}}edSignature": base64.b64encode(signature).decode()})
    ET.register_namespace("sparkle", NS)
    content = ET.tostring(rss, encoding="utf-8", xml_declaration=True)
    path = case / "unsigned.xml"
    path.write_bytes(content)
    encoded = base64.b64encode(sign_fixture(signer, path)).decode("ascii")
    return content + f"<!-- sparkle-signatures:\nedSignature: {encoded}\nlength: {len(content)}\n-->\n".encode("ascii")


def exercise(products, work, binary, hosts=None, *, native_entry=False,
             expect_history_migration=False, already_migrated=False, history_only=False):
    require(not history_only or (hosts and native_entry), "history-only requires separate native hosts")
    with ExitStack() as stack:
        exercise_with_server(products, work, binary, hosts, native_entry, stack, expect_history_migration, already_migrated, history_only)


def exercise_with_server(products, work, binary, hosts, native_entry, stack, expect_history_migration, already_migrated, history_only):
    identifier = "org.lenta.qa.sparkle." + uuid.uuid4().hex
    case = work / identifier
    old, new = case / "Probe.app", case / "candidate/Probe.app"
    previous = None
    archive = case / "Probe.zip"
    with subprocess.Popen(["xcrun", "swift", "-e", SIGNER], text=True,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as signer:
        try:
            key = signer.stdout.readline().strip()
            require(len(base64.b64decode(key, validate=True)) == 32, "missing disposable public key")
            bundle(old, products, binary, identifier, key, "0.0.0", 1, separate_host=bool(hosts),
                   native_entry=native_entry, history_only=history_only)
            if hosts:
                launcher = None
                if not native_entry:
                    launcher = work / "SmokeLauncher"
                    run("xcrun", "clang", "-Wall", "-Wextra", "-Werror", "-DCASE=" + json.dumps(str(case.resolve())),
                        ROOT / "scripts/SparkleSmokeLauncher.c", "-o", launcher)
                previous = host_config(hosts[0])
                require(host_config(hosts[1]) == CONFIG and previous["build"] < CONFIG["build"],
                        "wrong source versions")
                identifier += ".host"
                old, new = case / "Lenta.app", case / "candidate/Lenta.app"
                for target, checkout, version in ((old, hosts[0], previous), (new, hosts[1], CONFIG)):
                    build = checkout / ".build/release"
                    bundle(target, build, build / "Lenta", identifier, key, version["version"],
                           version["build"], app_root=checkout, launcher=launcher, native_entry=native_entry)
                before, after = [hashlib.sha256((app / "Contents/MacOS/Lenta").read_bytes()).digest()
                                 for app in (old, new)]
                require(before != after, "identical fixture binaries")
                if native_entry:
                    for app in (old, new):
                        check_entry(app)
                    (case / "installed.sha256").write_bytes(after)
            else:
                bundle(new, products, binary, identifier, key, CONFIG["version"], CONFIG["build"])
            run("ditto", "-c", "-k", "--keepParent", new, archive)
            signature = sign_fixture(signer, archive)
            data = archive.read_bytes()
            endpoint, hits = stack.enter_context(serve(data))
            damaged = bytearray(signature)
            damaged[0] ^= 1
            invalid_zip_feed = fixture_feed(case, identifier, endpoint, data, damaged, signer)
            valid_feed = fixture_feed(case, identifier, endpoint, data, signature, signer)
            require(signer.wait(timeout=15) == 0, "fixture signing failed")
        finally:
            if signer.poll() is None:
                signer.kill()
    check_archive_signature(case, archive, key, signature)
    if hosts:
        env, clips = prepare_history(case, hosts[0], already_migrated)
        if history_only:
            (case / "history-id").write_text(clips[-1])
        local = case / "smoke-storage/Local"
        initial = journal_files(local)
        require(len(initial) == 2, "unexpected seeded journal")
        initial_key = history_key_digest(local)
        active = journal_files(local, "Journal-v3") if already_migrated else None
        check_history(case, env, clips, before, active)
    (case / "endpoint").write_text(endpoint)
    exercise_one(case, identifier, key, data, hits, invalid_zip_feed, reject=True, previous=previous,
                 native_digest=after if native_entry else None)
    if hosts:
        check_preserved_history(local, initial, initial_key, active)
        check_history(case, env, clips, before, active)
    original = journal_files(case)
    require(len(original) == 2, "expected one insertion and a favorite")
    with observe_panel(case, old, enabled=bool(hosts) and not history_only) as observation:
        exercise_one(case, identifier, key, data, hits, valid_feed, reject=False, previous=previous,
                     native_digest=after if native_entry else None, observation=observation,
                     history_id=clips[-1] if history_only else None)
    require(journal_files(case) == original, "replacement changed the encrypted journal")
    print("LENTA_SPARKLE_JOURNAL_OK", len(original), flush=True)
    if hosts:
        source = case / "smoke-storage"
        if history_only:
            check_preserved_history(local, initial, initial_key, active)
            source = case / "home/Library/Application Support/Lenta"
            local = source / "Local"
        if expect_history_migration:
            active = check_history_migration(local, initial, initial_key)
            print("LENTA_SPARKLE_HISTORY_MIGRATION_OK", len(active), flush=True)
        else:
            check_preserved_history(local, initial, initial_key, active)
        check_history(case, env, clips, after, active, source=source)
        if already_migrated:
            print("LENTA_SPARKLE_MIGRATED_HISTORY_OK", len(active), flush=True)
        marker = "LENTA_HISTORY_HOST_OK" if history_only else "LENTA_FULL_HOST_OK"
        print(marker, json.dumps(dict(previous=previous, current=CONFIG, ui_verified=not history_only,
              before=before.hex(), after=after.hex(), journal_files=len(initial),
              history_migration=expect_history_migration, already_migrated=already_migrated,
              relaunched="Probe then Lenta" if native_entry else "Lenta via SmokeLauncher",
              verified_by="Lenta", distribution_signature=False)), flush=True)


def journal_files(case, name="Journal"):
    directory = case / name
    require(directory.is_dir() and not directory.is_symlink(), "invalid fixture journal directory")
    files = {}
    for path in directory.iterdir():
        require(path.is_file() and not path.is_symlink(), "invalid fixture journal entry")
        files[path.name] = hashlib.sha256(path.read_bytes()).hexdigest()
    return files


def history_key_digest(local):
    key = local / "vault-key.secret"
    require(key.is_file() and not key.is_symlink(), "invalid fixture history key")
    return hashlib.sha256(key.read_bytes()).digest()


def check_preserved_history(local, archive, key, active):
    require(journal_files(local) == archive, "legacy journal changed")
    require(history_key_digest(local) == key, "history key changed")
    require(not os.path.lexists(local / "vault-key-migration.secret"), "pending migration")
    if active is not None:
        require(journal_files(local, "Journal-v3") == active, "active journal changed")
    else:
        require(not os.path.lexists(local / "Journal-v3"), "unexpected migration")


def check_history_migration(local, initial, initial_key):
    require(journal_files(local) == initial, "migration modified the legacy journal")
    require(history_key_digest(local) != initial_key, "migration did not commit a new key record")
    require(not os.path.lexists(local / "vault-key-migration.secret"), "migration still has a pending key record")
    require(not (local / "Journal-v3/.lenta-cloud-revisions-v1").exists(),
            "migration kept obsolete revision cache")
    active = journal_files(local, "Journal-v3")
    require(active.keys() == initial.keys() and all(active[name] != initial[name] for name in initial),
            "active records do not match a complete migration")
    return active


def check_reopened(case, resumed, previous_pid):
    require(resumed.get("result") == "LENTA_NORMAL_LAUNCH_OK" and
            resumed.get("version") == CONFIG["version"] and
            resumed["pid"] != previous_pid and type(resumed["pid"]) is int and
            resumed["pid"] == int((case / "launched.pid").read_text()) > 1 and
            resumed["settingsCycles"] == 9 and all(resumed[k] is True for k in
            ("panelVisible", "runLoopResponsive", "menuReady", "settingsWindowReused",
             "hotKeyRegistered", "editingCommandsVerified")),
            "installed Lenta did not reopen its UI")
    for name in ("reopened.png", "settings-lifecycle.png"):
        image = case / name
        with image.open("rb") as stream:
            require(stream.read(8) == b"\x89PNG\r\n\x1a\n" and image.stat().st_size > 2000, "missing rendered window")


def check_entry(app):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    executables = app / "Contents/MacOS"
    require(info.get("CFBundleExecutable") == "Lenta" and info.get("SURelaunchHostBundle") is False
            and set(executables.iterdir()) == {executables / "Lenta"}
            and (executables / "Lenta").is_file() and not (executables / "Lenta").is_symlink(),
            "expected Lenta as sole host executable")


def check_handoff(event, previous_pid, resumed, digest):
    pids = (previous_pid, event["probe"], event["host"])
    require(all(type(pid) is int and pid > 1 for pid in pids) and len(set(pids)) == 3
            and event["previous"] == previous_pid and event["host"] == resumed["pid"]
            and event["version"] == resumed["version"] == CONFIG["version"]
            and event["binary"] == base64.b64encode(digest).decode("ascii"),
            "unexpected Probe to Lenta handoff")


@contextmanager
def observe_panel(case, app, *, enabled):
    if not enabled:
        yield None
        return
    observer = case / "UpdateRelaunchObserver"
    source = ROOT / "scripts/UpdateRelaunchObserver.swift"
    run("xcrun", "swift", "-D", "LENTA_TEST_PANEL", source)
    run("xcrun", "swiftc", "-D", "LENTA_OBSERVE_ONLY", source, "-o", observer)
    output = case / "observed-panel.json"
    require(not output.exists(), "stale panel observation")
    # Start with the probe PID, before the installer can reopen the application.
    processes = []

    def start(pid):
        processes.append(subprocess.Popen([observer, app, CONFIG["version"], str(pid), output]))

    try:
        yield start
        require(len(processes) == 1 and processes[0].wait(timeout=3) == 0, "panel not observed")
        observed = receipt(output)
        check_observation(observed, receipt(case / "reopened.json"), receipt(case / "receipt.json"))
        print("LENTA_PANEL_OBSERVED", json.dumps(observed), flush=True)
    finally:
        for process in processes:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=5)


def check_observation(observed, reopened, initial):
    require(observed.get("result") == "LENTA_UPDATE_INSTALL_RELAUNCH_OK"
            and observed.get("version") == reopened["version"] == CONFIG["version"]
            and observed.get("oldPID") == initial["pid"] != reopened["pid"] == observed.get("newPID")
            and observed.get("panelMatched") is True and observed.get("windowVisible") is True
            and all(type(observed.get(k)) in (int, float) and observed[k] > 0 for k in ("width", "height")),
            "panel observation does not match the relaunched process")


def check_history_handoff(case, event, previous_pid, digest, history_id):
    require(not (case / "reopened.json").exists() and event.get("result") == "LENTA_UPDATE_HISTORY_PRESERVED"
            and event.get("favorite") == history_id, "missing installed history verification")
    resumed = dict(pid=int((case / "launched.pid").read_text()), version=CONFIG["version"])
    check_handoff(event, previous_pid, resumed, digest)
    return resumed


def exercise_one(case, identifier, key, data, hits, feed, reject, *, previous=None,
                 native_digest=None, observation=None, history_id=None):
    launcher = case / "Probe.app"
    old = case / "Lenta.app" if previous else launcher
    initial = previous or {"version":"0.0.0", "build":1}
    hits.clear()
    (case / "appcast.xml").write_bytes(feed)
    for artifact in ("reopened.json", "launched.pid", "reopened.png", "settings-lifecycle.png", "handoff.json"):
        require(not (case / artifact).exists(), "unexpected prior relaunch")
    with subprocess.Popen([launcher / "Contents/MacOS/Probe"]) as process:
        try:
            if observation:
                observation(process.pid)
            code = process.wait(timeout=110)
        finally:
            if process.poll() is None:
                process.terminate()
    result = receipt(case / "receipt.json")
    print(json.dumps(result), flush=True)
    require(result.get("pid") == process.pid and result["version"] == initial["version"], "wrong starting app")
    require(hits == [len(data)] and result["bytes"] == len(data), "expected exactly one fixture download")
    relaunch = case / "reopened.json"
    if reject:
        # Sparkle's out-of-process installer nests SUValidationError in
        # SUInstallationError. A download or unrelated install error fails.
        require(code != 0 and result["state"] == "aborted" and "ready" not in result["stages"]
                and {"SUSparkleErrorDomain:3001", "SUSparkleErrorDomain:3002"}.intersection(result["detail"].split()),
                "incorrect signature did not cause a Sparkle signature error")
        require(not relaunch.exists() and not (case / "launched.pid").exists()
                and not (case / "handoff.json").exists(), "invalid archive caused relaunch")
    else:
        require(code == 0 and result["state"] == "installing" and "ready" in result["stages"],
                "installer not ready")
        end = time.monotonic() + 45
        completion = case / "handoff.json" if native_digest else relaunch
        while not completion.exists() and time.monotonic() < end:
            time.sleep(0.1)
        if history_id is not None:
            check_entry(old)
            event = receipt(completion)
            resumed = check_history_handoff(case, event, process.pid, native_digest, history_id)
            print("LENTA_HISTORY_HANDOFF", json.dumps(event), flush=True)
        elif previous:
            resumed = launch_report(relaunch, "replacement")
            print("LENTA_REOPEN_UI", json.dumps(resumed), flush=True)
            check_reopened(case, resumed, process.pid)
            if native_digest:
                check_entry(old)
                event = receipt(completion)
                check_handoff(event, process.pid, resumed, native_digest)
                print("LENTA_NATIVE_HANDOFF", json.dumps(event), flush=True)
            for _ in range(100):
                try:
                    os.kill(resumed["pid"], 0)
                except ProcessLookupError:
                    break
                time.sleep(0.1)
            else:
                raise RuntimeError("reopened Lenta did not exit")
        else:
            resumed = receipt(relaunch)
            require(resumed.get("state") == "reopened" and resumed["pid"] != process.pid
                    and resumed["version"] == CONFIG["version"], "new process did not reopen history")
    run("codesign", "--verify", "--deep", "--strict", old)
    info = plistlib.loads((old / "Contents/Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == identifier and info["SUPublicEDKey"] == key
            and info["CFBundleShortVersionString"] == (initial["version"] if reject else CONFIG["version"])
            and int(info["CFBundleVersion"]) == (initial["build"] if reject else CONFIG["build"]), "unexpected installation")
    summary = {"result": "signature-rejected" if reject else "replaced-and-reopened",
               "archive_sha256": hashlib.sha256(data).hexdigest(), "stages": result["stages"],
               "bytes": len(data), "version": info["CFBundleShortVersionString"]}
    if not reject:
        summary["new_pid"] = resumed["pid"]
    print("LENTA_SPARKLE_FIXTURE", json.dumps(summary), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("products", type=Path, help="arm64 release build containing LentaCore.o and Sparkle.framework")
    parser.add_argument("--host-checkouts", nargs=2, type=Path, metavar=("PREVIOUS", "CANDIDATE"),
                        help="also install and run full, locally built Lenta executables in separate test bundles")
    parser.add_argument("--native-entry", action="store_true",
                        help="restart Probe via Sparkle and run installed Lenta directly with a private profile")
    parser.add_argument("--history-only", action="store_true",
                        help="after Sparkle relaunch run installed Lenta's history diagnostic without testing its UI")
    history = parser.add_mutually_exclusive_group()
    history.add_argument("--expect-migrated-history", action="store_true",
                         help="migrate with the previous host, add a v3-only favorite and preserve both journals")
    history.add_argument("--expect-history-migration", action="store_true",
                        help="require the installed binary to migrate the legacy fixture and preserve both journals")
    args = parser.parse_args()
    if args.history_only and not args.native_entry:
        parser.error("--history-only requires --native-entry and --host-checkouts")
    if args.native_entry and not args.host_checkouts:
        parser.error("--native-entry requires --host-checkouts")
    if args.expect_migrated_history and not args.host_checkouts:
        parser.error("--expect-migrated-history requires --host-checkouts")
    if args.expect_history_migration and not args.host_checkouts:
        parser.error("--expect-history-migration requires --host-checkouts")
    os.umask(0o077)
    # A disposable updater should never request access to the user's Documents.
    with tempfile.TemporaryDirectory(prefix="sparkle-probe-") as directory:
        work = Path(directory).resolve()
        hosts = [p.resolve(strict=True) for p in args.host_checkouts] if args.host_checkouts else None
        if hosts:
            require(args.products.resolve() == (hosts[1] / ".build/release").resolve(), "wrong candidate products")
            build_hosts(hosts)
        products = args.products.resolve(strict=True)
        binary = compile_probe(products, work, hosts[1] if hosts else ROOT)
        def verify():
            exercise(products, work, binary, hosts, native_entry=args.native_entry,
                     expect_history_migration=args.expect_history_migration, already_migrated=args.expect_migrated_history,
                     history_only=args.history_only)

        if hosts and not args.history_only:
            verify_when_idle(verify)
        else:
            verify()


if __name__ == "__main__":
    main()
