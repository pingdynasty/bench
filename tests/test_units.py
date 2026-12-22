"""Unit tests for the pure parts of hil and hil-scan (no hardware, no labgrid). Run: python3 -m unittest discover tests"""
import importlib.machinery, importlib.util, math, pathlib, sys, unittest

SERVER = pathlib.Path(__file__).resolve().parent.parent / "server"
sys.dont_write_bytecode = True

def load(name):
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), str(SERVER / name))
    spec = importlib.util.spec_from_loader(loader.name, loader); mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod); return mod

hil, scan = load("hil"), load("hil-scan")

class Durations(unittest.TestCase):
    def test_parse(self):
        self.assertEqual(hil.parse_dur("90"), 90); self.assertEqual(hil.parse_dur("10m"), 600)
        self.assertEqual(hil.parse_dur("2h"), 7200); self.assertEqual(hil.parse_dur("forever"), math.inf)
        with self.assertRaises(Exception): hil.parse_dur("soon")
    def test_format(self):
        self.assertEqual(hil.fmt_dur(45), "45s"); self.assertEqual(hil.fmt_dur(3725), "1h02m")
        self.assertEqual(hil.fmt_dur(86400 + 7200), "1d2h"); self.assertEqual(hil.fmt_dur(math.inf), "forever")
    def test_seconds(self):
        self.assertEqual(hil.seconds("1.2"), 2); self.assertEqual(hil.seconds("2m"), 120)

class Parsing(unittest.TestCase):
    def parse(self, *argv): return hil.build_parser().parse_args(list(argv))
    def test_run_keeps_command_options(self):
        a = self.parse("run", "--wait", "5m", "a,b", "--", "sh", "-c", "x --wait 1")
        self.assertEqual((a.wait, a.place), (300, "a,b")); self.assertEqual(a.cmd[-3:], ["sh", "-c", "x --wait 1"])
    def test_submit_waits_forever_by_default(self):
        self.assertEqual(self.parse("submit", "p", "--", "true").wait, math.inf)
    def test_command_default_no_wait(self):
        self.assertEqual(self.parse("reset", "p").wait, 0)
    def test_bad_usage_is_64(self):
        with self.assertRaises(hil.Exit) as e: self.parse("lock")
        self.assertEqual(e.exception.code, 64)

class Naming(unittest.TestCase):
    def test_derived_and_sticky_through_bootloader(self):
        names = {}
        self.assertEqual(scan.place_name("317134533037", "OWL-WIZARD", "owl", {}, names), ("owl-wizard-3037", False))
        self.assertEqual(scan.place_name("317134533037", "OWL-BOOT", "owl", {}, names), ("owl-wizard-3037", True))
    def test_first_seen_in_bootloader(self):
        self.assertEqual(scan.place_name("ABCD12343131", "OWL-BOOT", "owl", {}, {}), ("owl-3131", True))
    def test_operator_name_wins(self):
        self.assertEqual(scan.place_name("X1234", "OWL-LICH", "owl", {"X1234": {"name": "Lich A"}}, {}), ("lich-a", False))
    def test_new_product_renames(self):
        names = {"S0001": {"name": "owl-wizard-0001", "product": "OWL-WIZARD"}}
        self.assertEqual(scan.place_name("S0001", "OWL-GENIUS", "owl", {}, names)[0], "owl-genius-0001")
    def test_bootloader_serial_prefix(self):
        names = {"317134533037": {"name": "owl-wizard-3037", "product": "OWL-WIZARD"}}
        ser = scan.canonical_serial("M1317134533037", "OWL-BOOT", set(names))
        self.assertEqual(ser, "317134533037")
        self.assertEqual(scan.place_name(ser, "OWL-BOOT", "owl", {}, names), ("owl-wizard-3037", True))
        self.assertEqual(scan.canonical_serial("M1ABCDEF012345", "OWL-BOOT", set()), "ABCDEF012345")
        self.assertEqual(scan.canonical_serial("M1317134533037", "OWL-WIZARD", set(names)), "M1317134533037")
    def test_virtual_builders_are_not_slots(self):
        self.assertTrue(hil.is_slot({"name": "slot-01", "tags": ["slot"]}))
        self.assertFalse(hil.is_slot({"name": "owl-wizard-3037", "tags": ["slot", "_virtual_"]}))
        self.assertFalse(hil.is_slot({"name": "slot-02", "tags": ["slot", "_virtual_"]}))
    def test_shared_resource(self):
        self.assertEqual(scan.shared_resource("plughw:CARD=PCH,DEV=0"), "audio-pch")
        self.assertIsNone(scan.shared_resource(None))
    def test_owl_serial_from_uid(self):
        self.assertEqual(scan.owl_serial([0x00390021, 0x30375109, 0x31383432]), "317134533037")

if __name__ == "__main__":
    unittest.main()
