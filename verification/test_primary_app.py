import unittest
from unittest.mock import patch
import primary_app as gate

class BoundaryTests(unittest.TestCase):
    def binding(self):
        return dict(sha="a"*40,tree="b"*40,exact=gate.EXACT,nonce="c"*64,
                    toolchain={"bun":"1.4.2"},fixtures={"seed":"observed synthetic seed"})
    def reply(self, binding):
        return dict(binding=binding,assertions={k:"passed" for k in gate.ASSERTIONS},
                    captures={k:b"fresh observed bytes" for k in gate.ASSERTIONS})
    def test_shape_only_not_authentication(self):
        b=self.binding()
        self.assertIsNone(gate.validate_result(self.reply(b),b))
    def test_bindings_and_replay(self):
        b=self.binding()
        for key in b:
            stale=dict(b);stale[key]="old"
            self.assertIsNotNone(gate.validate_result(self.reply(stale),b))
    def test_missing_assertions_captures_and_failure(self):
        b=self.binding()
        for field in ("assertions","captures"):
            r=self.reply(b);r[field].pop(gate.ASSERTIONS[0])
            self.assertIsNotNone(gate.validate_result(r,b))
        r=self.reply(b);r["assertions"][gate.ASSERTIONS[0]]="skipped"
        self.assertIsNotNone(gate.validate_result(r,b))
    def test_no_producer_cannot_pass(self):
        for registry in ((),("caller executable",)):
            with patch.object(gate,"PRODUCERS",registry), patch.object(gate.sys,"platform","linux"), patch.object(gate.subprocess,"check_output",side_effect=["a"*40,"b"*40,""]):
                result,log=gate.run_primary(".")
                self.assertEqual(result["status"],"blocked")
                self.assertIsNone(result["exit_code"])
                self.assertEqual(log,"")
    def test_dirty_and_git_failure(self):
        with patch.object(gate.sys,"platform","linux"), patch.object(gate.subprocess,"check_output",side_effect=["a"*40,"b"*40," M app.contract"]):
            self.assertEqual(gate.run_primary(".")[0]["status"],"blocked")
        with patch.object(gate.sys,"platform","linux"), patch.object(gate.subprocess,"check_output",side_effect=OSError()):
            self.assertEqual(gate.run_primary(".")[0]["status"],"blocked")

if __name__ == "__main__":
    unittest.main()
