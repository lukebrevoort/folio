"""Offline boundary checks; these do not execute or prove the product."""
import unittest
from unittest.mock import patch, MagicMock
import primary_observer as observer

class ObserverTests(unittest.TestCase):
    def test_clean_identity(self):
        with patch.object(observer, "git", side_effect=[b"",b"a"*40,b"b"*40]):
            self.assertEqual(observer.identity("root"),("a"*40,"b"*40))
        with patch.object(observer, "git", return_value=b"?? candidate-runner"):
            with self.assertRaises(ValueError):
                observer.identity("root")

    def test_regular_pinned_source_only(self):
        path="Navigation/Tests/Linux/run.sh"
        for mode,kind,blob in (("120000","blob","a"*40),("100644","blob","b"*40),("040000","tree","a"*40)):
            with patch.object(observer,"git",return_value=(mode+" "+kind+" "+blob+"\t"+path).encode()):
                with self.assertRaises(ValueError):
                    observer.source_bytes("trusted","a"*40,path,"a"*40)
        with patch.object(observer,"git",side_effect=[("100644 blob "+"a"*40+"\t"+path).encode(),b"trusted"]):
            self.assertEqual(observer.source_bytes("trusted","a"*40,path,"a"*40),b"trusted")

    def test_candidate_scripts_excluded_and_origins_bound(self):
        stage=MagicMock()
        with patch.object(observer,"source_bytes",return_value=b"source") as read:
            manifest=observer.stage_sources("candidate","c"*40,"trusted",stage)
        self.assertEqual(len(read.call_args_list),len(observer.PRODUCTION)+len(observer.FIXTURES))
        self.assertEqual(set(manifest),set(observer.PRODUCTION)|set(observer.FIXTURES))
        for call in read.call_args_list:
            root,sha,path,pin=call.args
            if root=="candidate":
                self.assertIn(path,observer.PRODUCTION)
                self.assertNotIn(path,observer.FIXTURES)
                self.assertIsNone(pin)
            else:
                self.assertEqual(sha,observer.HARNESS_SHA)
                self.assertEqual(pin,observer.FIXTURES[path])
        self.assertEqual(manifest["Navigation/Tests/Linux/run.sh"]["origin"],"harness")

    def test_zero_cannot_grant_missing_observers(self):
        self.assertEqual(observer.completion(0,True)[0],"blocked")
        for gap in observer.GAPS:
            self.assertIn(gap,observer.completion(0,True)[1])
        self.assertEqual(observer.completion(1,True)[0],"failed")
        self.assertEqual(observer.completion(0,False)[0],"blocked")
        self.assertEqual(observer.completion(1,False)[0],"blocked")

    def test_missing_trusted_checkout_never_launches(self):
        with patch.object(observer.Path,"resolve",return_value=observer.Path("/candidate")), patch.object(observer,"identity",side_effect=OSError("missing trusted checkout")), patch.object(observer.subprocess,"Popen") as launch:
            result,log=observer.run_rehearsal("/candidate")
        self.assertEqual(result["status"],"blocked")
        self.assertIsNone(result["exit_code"])
        self.assertEqual(log,"")
        launch.assert_not_called()

    def test_changed_harness_never_launches(self):
        with patch.object(observer.Path,"resolve",return_value=observer.Path("/candidate")), patch.object(observer,"identity",side_effect=[("a"*40,"b"*40),("c"*40,"d"*40)]), patch.object(observer.subprocess,"Popen") as launch:
            result,_=observer.run_rehearsal("/candidate")
        self.assertIn("differs from pin",result["reason"])
        launch.assert_not_called()

if __name__ == "__main__":
    unittest.main()
