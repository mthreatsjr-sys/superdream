"""Play a tiny generated cartridge through the real session and core in an iOS simulator.

Run ./setup simulator first. The test uses a booted simulator or starts one.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

IOS = Path(__file__).resolve().parents[1]
LOCAL = IOS.parent / ".local"
CORE = LOCAL / "iphonesimulator"


def cartridge(kind=3):
    """Each new press of A or B adds one to a counter. Only A saves it in battery RAM.

    The counter lives in work RAM. Starting the game loads it from battery RAM,
    which is 255 when new, so the first press saves zero.
    """
    rom = bytearray(0x8000)
    rom[0x100:0x108] = bytes.fromhex("00c35001 ceed6666")  # Entry and a recognized header.
    rom[0x134:0x13B] = b"COUNTER"
    rom[0x147:0x14A] = bytes([kind, 0, 2])  # 3 is MBC1 and 16 is MBC3 with a clock.
    code = bytes.fromhex(
        "f3 3e0a ea0000"  # Enable battery RAM.
        "2100c0 fa00a0 77 0600"  # counter = saved, held = 0
        "f044 fe90 20fa"  # Wait for the vertical blank.
        "3e10 e000 f000 f000 2f e603"  # Read A and B.
        "b8 280d 47 a7 2809"  # Continue only on a new press.
        "34 7e cb48 2003 ea00a0"  # counter += 1, and saved = counter unless B is down
        "f044 fe90 28fa 18d7"  # Wait for the next frame.
    )
    rom[0x150 : 0x150 + len(code)] = code
    for byte in rom[0x134:0x14D]:
        rom[0x14D] = (rom[0x14D] - byte - 1) & 255
    return bytes(rom)


def advance_cartridge():
    """Do nothing. The core gives Emerald's game code 128 KiB of flash and a clock."""
    rom = bytearray(0x400)
    rom[0x00:0x04] = bytes.fromhex("2e0000ea")  # Jump to 0xC0.
    rom[0xAC:0xB0] = b"BPEE"
    rom[0xB2] = 0x96  # A recognized header.
    rom[0xC0:0xC4] = bytes.fromhex("feffffea")  # Stay here.
    return bytes(rom)


def simulator():
    listing = subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "--json"]
    )
    devices = [
        device
        for runtime, group in json.loads(listing)["devices"].items()
        if "iOS" in runtime
        for device in group
    ]
    if not devices:
        raise unittest.SkipTest("No iOS simulator is installed")
    device = next((d for d in devices if d["state"] == "Booted"), devices[-1])
    subprocess.run(["xcrun", "simctl", "bootstatus", device["udid"], "-b"], check=True)
    return device["udid"]


@unittest.skipUnless((CORE / "libmgba.a").is_file(), "Run ./setup simulator first")
class Session(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        work = tempfile.TemporaryDirectory()
        cls.addClassCleanup(work.cleanup)
        cls.work = Path(work.name)
        target = ["-target", "arm64-apple-ios18.0-simulator"]
        sdk = ["xcrun", "--sdk", "iphonesimulator"]
        core = IOS / "Platform/Core"
        include = [LOCAL / "mgba-0.10.5/include", CORE / "include"]
        subprocess.run(
            [*sdk, "clang", *target, "-O2", "-c", IOS / "Console/Core.c"]
            + [f"@{CORE / 'defines.rsp'}", "-o", cls.work / "core.o"]
            + [f"-I{path}" for path in (core, *include)],
            check=True,
        )
        subprocess.run(
            [*sdk, "swiftc", *target, "-I", core, "-module-name", "PlatformKit"]
            + ["-module-cache-path", cls.work / "modules"]
            + sorted((IOS / "Platform/Engine").glob("*.swift"))
            + [IOS / "Tests/SessionProbe.swift", cls.work / "core.o", CORE / "libmgba.a"]
            + ["-framework", "CoreFoundation", "-lz", "-o", cls.work / "check"],
            check=True,
        )
        cls.device = simulator()

    def setUp(self):
        self.storage = Path(tempfile.mkdtemp(dir=self.work))
        self.rom = self.storage / "Counter.gb"
        self.rom.write_bytes(cartridge())

    def play(self, *steps):
        run = subprocess.run(
            ["xcrun", "simctl", "spawn", self.device, self.work / "check"]
            + [self.storage, self.rom, *steps],
            text=True,
            capture_output=True,
            timeout=300,  # The first launch after a boot can take over a minute.
        )
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        return run.stdout

    def file(self, suffix):
        (path,) = self.storage.glob("*" + suffix)
        return path

    @property
    def counter(self):
        return self.file(".sav").read_bytes()[0] & 15  # MBC2 stores four bits.

    def test_quick_resume_continues_without_an_in_game_save(self):
        self.play("60", "press", "60", "change", "60", "close")
        self.assertEqual(self.counter, 0)
        self.assertEqual(self.play("press", "60", "close"), "")
        self.assertEqual(self.counter, 2)

    def test_crash_after_an_in_game_save_keeps_that_progress(self):
        # The resume is replaced about 300 frames after the last one.
        for kind, size in ((3, 8192), (6, 256)):  # MBC1 and MBC2.
            for frames, outdated in (("0", True), ("60", True), ("250", True), ("400", False)):
                with self.subTest(size=size, frames=frames):
                    self.setUp()
                    self.rom.write_bytes(cartridge(kind))
                    self.play("60", "press", "60", "save", "press", "press", frames, "crash")
                    self.assertEqual(self.file(".sav").stat().st_size, size)
                    self.assertEqual(self.counter, 2)
                    notice = self.play("60", "press", "60", "close")
                    self.assertEqual(self.counter, 3)
                    self.assertEqual("older than your in-game save" in notice, outdated)

    def test_clock_changes_keep_the_quick_resume(self):
        self.rom.write_bytes(cartridge(16))
        # The core adds the clock to the battery file a few frames after this resume.
        self.play("60", "press", "save", "60", "crash")
        self.assertGreater(self.file(".sav").stat().st_size, 8192)
        self.assertEqual(self.play("close"), "")

    def test_only_battery_changes_outdate_the_quick_resume(self):
        for name, rom, size, clock in (
            ("MBC2", cartridge(0x06), 256, 0),
            ("MBC7", cartridge(0x22), 256, 0),
            ("TAMA5", cartridge(0xFD), 32, 40),
            ("MBC3", cartridge(0x10), 8192, 48),
            ("HuC3", cartridge(0xFE), 8192, 136),
            ("GBA", advance_cartridge(), 131072, 16),
        ):
            with self.subTest(name):
                self.setUp()
                self.rom = self.storage / ("Counter.gba" if name == "GBA" else "Counter.gb")
                self.rom.write_bytes(rom)
                self.play("60", "close")
                save = self.file(".sav")
                battery = save.read_bytes()[:size]
                self.assertEqual(len(battery), size)
                if clock:
                    for value in (0, 1):
                        save.write_bytes(battery + bytes([value]) * clock)
                        self.assertEqual(self.play("close"), "")
                # Only the contents differ. The dates say that the resume is newer.
                save.write_bytes(battery[:-1] + bytes([battery[-1] ^ 1]) + bytes([1]) * clock)
                made = self.file("-v1.state").stat().st_mtime
                os.utime(save, (made - 60, made - 60))
                self.assertIn("older than your in-game save", self.play("close"))

    def test_marked_package_resume_detects_same_second_save(self):
        self.play("60", "press", "60", "marked", "crash")
        self.play("handover")
        made = self.file("-v1.state").stat().st_mtime
        save = self.file(".sav")
        data = bytearray(save.read_bytes())
        data[0] ^= 1
        save.write_bytes(data)
        os.utime(save, (made, made))
        self.play("handover")
        self.assertFalse(list(self.storage.glob("*-v1.state")))

    def test_packaged_player_gets_no_outdated_quick_resume(self):
        def resumes():
            self.play("handover")
            return len(list(self.storage.glob("*-v1.state")))

        self.play("60", "press", "60", "close")
        self.assertEqual(resumes(), 1)
        # The packaged player replaces a resume from Classic after another in-game save.
        self.play("60", "press", "packaged", "crash")
        made = self.file("-v1.state").stat().st_mtime
        for age, expected in ((-60, 1), (60, 0)):
            os.utime(self.file(".sav"), (made + age, made + age))
            self.assertEqual(resumes(), expected)
        # Classic stops right after an in-game save, and the packaged player opens next.
        self.play("60", "save", "press", "crash")
        self.assertEqual(resumes(), 0)

    def test_resume_from_an_earlier_version(self):
        # Seconds from the resume to the battery save, and the counter after one more press.
        for age, expected in ((-60, 2), (0.5, 2), (60, 1)):
            with self.subTest(age=age):
                self.setUp()
                self.play("60", "press", "60", "change", "60", "close")
                resume = self.file("-v1.state")
                subprocess.run(["xattr", "-c", resume], check=True)
                made = resume.stat().st_mtime
                os.utime(self.file(".sav"), (made + age, made + age))
                self.play("60", "press", "60", "close")
                self.assertEqual(self.counter, expected)

    def test_unusable_quick_resume_starts_from_the_battery_save(self):
        self.play("60", "press", "press", "60", "close")
        resume = self.file("-v1.state")
        valid = resume.read_bytes()
        for damaged in (b"", valid[:-1], bytes(len(valid))):
            with self.subTest(bytes=len(damaged)):
                before = self.counter
                resume.write_bytes(damaged)
                self.assertIn("couldn’t be opened", self.play("60", "press", "60", "close"))
                self.assertEqual(self.counter, before + 1)
                self.assertEqual(self.play("close"), "")


if __name__ == "__main__":
    unittest.main()
