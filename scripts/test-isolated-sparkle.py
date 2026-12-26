"""Offline checks for false positives in the isolated macOS restart test."""
import base64
import hashlib
from xml.etree import ElementTree as ET
import plistlib
import runpy
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path


probe = runpy.run_path(str(Path(__file__).with_name("verify-isolated-sparkle.py")))
check = probe["check_reopened"]


release = runpy.run_path(str(Path(__file__).with_name("prepare-update-feed.py")))


class DraftFeedTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.archive = Path(folder.name) / "Lenta-0.5.47-macOS.zip"
        data = b"fixture"
        self.archive.write_bytes(data)
        self.asset = dict(id=14, url=release["ASSETS"] + "14", name=self.archive.name, size=len(data),
                          state="uploaded", digest="sha256:" + hashlib.sha256(data).hexdigest())

    def test_asset_receipt_is_bound_to_zip_and_repository(self):
        check = release["checked_asset"]
        check(self.archive, self.asset, "0.5.47")
        for field, value in dict(id=15, url="https://example.org/", size=1, digest="", state="new").items():
            with self.subTest(field=field), self.assertRaises(ValueError):
                check(self.archive, dict(self.asset, **{field: value}), "0.5.47")

    def test_legacy_enclosure_and_new_bundle_id(self):
        signature = base64.b64encode(bytes(64)).decode()
        content = release["document"](self.asset, signature, "0.5.47", 67, [("ru", "Тест & проверка")])
        channel = ET.fromstring(content).find("channel")
        ns = "{" + release["NS"] + "}"
        self.assertEqual(channel.findtext(ns + "bundleIdentifier"), "org.lenta.clipboard")
        self.assertEqual(channel.findtext("item/" + ns + "version"), "67")
        enclosure = channel.find("item/enclosure")
        self.assertEqual(enclosure.get("url"), self.asset["url"])
        self.assertEqual(enclosure.get(ns + "edSignature"), signature)
        for malformed in [content, content + b"<!-- sparkle-signatures:\n-->\n", content.replace(b"67", b"66")]:
            with self.assertRaises(ValueError):
                release["verify_feed"](malformed, content)


class ReopenTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.case = Path(folder.name)
        (self.case / "launched.pid").write_text("123\n")
        self.windows = [self.case / name for name in ("reopened.png", "settings-lifecycle.png")]
        for path in self.windows:
            path.write_bytes(b"\x89PNG\r\n\x1a\n" + bytes(2000))
        self.report = dict(result="LENTA_NORMAL_LAUNCH_OK", version=probe["CONFIG"]["version"],
                           pid=123, settingsCycles=9, panelVisible=True, hotKeyRegistered=True,
                           runLoopResponsive=True, menuReady=True, settingsWindowReused=True,
                           editingCommandsVerified=True)

    def test_receipt(self):
        check(self.case, self.report, 122)

    def test_external_panel_belongs_to_the_reopened_app(self):
        observed = dict(result="LENTA_UPDATE_INSTALL_RELAUNCH_OK", version=self.report["version"],
                        newPID=123, oldPID=122, windowVisible=True, panelMatched=True, width=1408, height=313)
        validate = probe["check_observation"]
        validate(observed, self.report, {"pid": 122})
        for field, value in dict(newPID=121, oldPID=123, version="0", windowVisible=False, panelMatched=False,
                                 width=True, height=0, result="window").items():
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                validate(dict(observed, **{field: value}), self.report, {"pid": 122})
        with self.assertRaises(RuntimeError):
            validate(dict(observed, oldPID=123), self.report, {"pid": 123})

    def test_incomplete_or_wrong_receipt(self):
        fields = dict(result="opened", version="0.0.0", pid=125, settingsCycles=8)
        fields.update({key: False for key, value in self.report.items() if value is True})
        for key, value in fields.items():
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                check(self.case, {**self.report, key: value}, 122)

    def test_same_process(self):
        with self.assertRaises(RuntimeError):
            check(self.case, self.report, 123)

    def test_missing_receipt_marker(self):
        (self.case / "launched.pid").unlink()
        with self.assertRaises(FileNotFoundError):
            check(self.case, self.report, 122)

    def test_wrong_window_output(self):
        for path in self.windows:
            original = path.read_bytes()
            for data in (bytes(3000), original[:64]):
                path.write_bytes(data)
                with self.subTest(path=path.name, size=len(data)), self.assertRaises(RuntimeError):
                    check(self.case, self.report, 122)
            path.write_bytes(original)


class HistoryMigrationTests(unittest.TestCase):
    def test_requires_an_intact_legacy_journal_and_complete_new_generation(self):
        failures = ("legacy", "pending", "wrong key", "missing operation", "old ciphertext", "old cache")
        for failure in (None, *failures):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                legacy, active = root / "Journal", root / "Journal-v3"
                legacy.mkdir()
                active.mkdir()
                key = root / "vault-key.secret"
                key.write_bytes(b"synthetic legacy key record")
                for name in ("insert.bin", "favorite.bin"):
                    (legacy / name).write_bytes(b"legacy " + name.encode())
                    (active / name).write_bytes(b"migrated " + name.encode())
                original = probe["journal_files"](root)
                original_key = probe["history_key_digest"](root)
                if failure != "wrong key":
                    key.write_bytes(b"synthetic migrated key record")
                if failure == "legacy":
                    (legacy / "favorite.bin").write_bytes(b"changed")
                elif failure == "pending":
                    (root / "vault-key-migration.secret").touch()
                elif failure == "missing operation":
                    (active / "favorite.bin").unlink()
                elif failure == "old ciphertext":
                    (active / "favorite.bin").write_bytes((legacy / "favorite.bin").read_bytes())
                elif failure == "old cache":
                    (active / ".lenta-cloud-revisions-v1").touch()
                if failure is None:
                    check = probe["check_history_migration"](root, original, original_key)
                    self.assertEqual(list(sorted(check)), ["favorite.bin", "insert.bin"])
                else:
                    with self.assertRaises(RuntimeError):
                        probe["check_history_migration"](root, original, original_key)


class MigratedHistoryTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.case = Path(folder.name)
        self.local = self.case / "smoke-storage/Local"
        self.key = self.local / "vault-key.secret"
        self.old = self.local / "Journal"
        self.live = self.local / "Journal-v3"
        self.old.mkdir(parents=True)
        self.live.mkdir()
        self.key.write_bytes(b"fixture v3 key")
        for name in ("insert", "favorite"):
            (self.old / name).write_bytes(b"original")
            (self.live / name).write_bytes(b"migrated")
            (self.live / ("added-" + name)).write_bytes(b"new")
        self.snapshot = (probe["journal_files"](self.local), probe["history_key_digest"](self.local),
                         probe["journal_files"](self.local, "Journal-v3"))

    def test_exact_key_archive_and_v3_contents(self):
        check = probe["check_preserved_history"]
        check(self.local, *self.snapshot)
        for file in (self.key, self.old / "insert", self.live / "favorite", self.live / "added-insert",
                     self.local / "vault-key-migration.secret", self.live / "extra", self.old / ".hidden"):
            saved = file.read_bytes() if file.exists() else None
            file.write_bytes(b"changed")
            with self.subTest(file=file.name), self.assertRaises(RuntimeError):
                check(self.local, *self.snapshot)
            if saved is None:
                file.unlink()
            else:
                file.write_bytes(saved)
        (self.live / "added-favorite").unlink()
        with self.assertRaises(RuntimeError):
            check(self.local, *self.snapshot)

    def test_both_favorites_reopened_from_private_copy(self):
        binary = self.case / "Lenta.app/Contents/MacOS/Lenta"
        binary.parent.mkdir(parents=True)
        binary.write_bytes(b"fixture executable")
        verify = probe["check_history"]
        calls = []

        def observe(app, env, seed, code):
            self.assertEqual(app, binary)
            home = Path(env["CFFIXED_USER_HOME"])
            self.assertEqual(str(home), env["HOME"])
            self.assertEqual(home.parent, self.case.resolve())
            probe["check_preserved_history"](home / "Library/Application Support/Lenta/Local", *self.snapshot)
            calls.append((seed, code))

        with patch.dict(verify.__globals__, verify_clip=observe), patch("builtins.print"):
            verify(self.case, {}, ("original", "added"), hashlib.sha256(binary.read_bytes()).digest(),
                   self.snapshot[2])
        self.assertEqual(len(calls), 3)
        self.assertEqual(calls[0][1], 1)
        self.assertEqual(calls[1:], [("original", 0), ("added", 0)])


class NativeEntryTests(unittest.TestCase):
    def setUp(self):
        self.digest = bytes(range(32))
        self.version = probe["CONFIG"]["version"]
        self.resumed = dict(pid=333, version=self.version)
        self.event = dict(previous=111, probe=222, host=333, version=self.version,
                          binary=base64.b64encode(self.digest).decode("ascii"))

    def test_exact_native_handoff(self):
        probe["check_handoff"](self.event, 111, self.resumed, self.digest)

    def test_history_only_handoff_requires_exact_diagnostic_and_favorite(self):
        with tempfile.TemporaryDirectory() as folder:
            case = Path(folder)
            launched = case / "launched.pid"
            launched.write_text("333")
            event = dict(self.event, result="LENTA_UPDATE_HISTORY_PRESERVED", favorite="added")
            check = probe["check_history_handoff"]
            self.assertEqual(check(case, event, 111, self.digest, "added"), self.resumed)
            for key, value in [("favorite", "original"), ("result", "LENTA_NORMAL_LAUNCH_OK"),
                               ("host", 444), ("previous", 222), ("probe", 111), ("binary", "changed")]:
                with self.subTest(key=key), self.assertRaises(RuntimeError):
                    check(case, {**event, key: value}, 111, self.digest, "added")
            launched.write_text("999")
            with self.assertRaises(RuntimeError):
                check(case, event, 111, self.digest, "added")
            launched.write_text("333")
            (case / "reopened.json").touch()
            with self.assertRaises(RuntimeError):
                check(case, event, 111, self.digest, "added")

    def test_history_only_requires_separate_native_host(self):
        with self.assertRaises(RuntimeError):
            probe["exercise"](None, None, None, native_entry=True, history_only=True)
        with self.assertRaises(RuntimeError):
            probe["exercise"](None, None, None, hosts=["old", "new"], history_only=True)

    def test_wrong_version_process_or_binary(self):
        for key, value in [("previous", 999), ("probe", 111), ("probe", 333), ("probe", 0),
                           ("probe", 222.0), ("host", 111), ("host", 444), ("version", "0.0.0"),
                           ("binary", "unrelated")]:
            with self.subTest(key=key, value=value), self.assertRaises(RuntimeError):
                probe["check_handoff"]({**self.event, key: value}, 111, self.resumed, self.digest)

    def test_only_the_installed_executable(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Lenta.app"
            folder = app / "Contents/MacOS"
            folder.mkdir(parents=True)
            binary, helper = folder / "Lenta", folder / "SmokeLauncher"
            binary.write_bytes(b"fixture")
            info = app / "Contents/Info.plist"
            native = dict(CFBundleExecutable="Lenta", SURelaunchHostBundle=False)
            for preset in (dict(CFBundleExecutable="Lenta"),
                           dict(native, SURelaunchHostBundle=True),
                           dict(native, CFBundleExecutable="SmokeLauncher")):
                info.write_bytes(plistlib.dumps(preset))
                with self.assertRaises(RuntimeError):
                    probe["check_entry"](app)
            info.write_bytes(plistlib.dumps(native))
            probe["check_entry"](app)
            helper.touch()
            with self.assertRaises(RuntimeError):
                probe["check_entry"](app)
            helper.unlink()
            target = app / "Contents/Other"
            binary.rename(target)
            binary.symlink_to(target)
            with self.assertRaises(RuntimeError):
                probe["check_entry"](app)


if __name__ == "__main__":
    unittest.main()
