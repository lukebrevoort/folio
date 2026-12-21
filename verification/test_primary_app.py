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
    def test_fixed_supervisor_delegation(self):
        with patch.object(gate, "run_rehearsal", return_value=({"status":"blocked"},"")) as run:
            self.assertEqual(gate.run_primary("candidate")[0]["status"], "blocked")
            run.assert_called_once_with("candidate")

if __name__ == "__main__":
    unittest.main()
