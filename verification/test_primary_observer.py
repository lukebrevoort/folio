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


    def exercise_inert_process(self, changed=False, timeout=False):
        # Mock every filesystem/process boundary; no product proof or disk writes.
        candidate=observer.Path("/candidate")
        exact=observer.Path("/exact")
        c=("a"*40,"b"*40); h=(observer.HARNESS_SHA,"c"*40)
        e=(observer.EXACT_SHA,"d"*40); stage=("e"*40,"f"*40)
        child=MagicMock(); child.wait.return_value=0
        if timeout:
            child.wait.side_effect=observer.subprocess.TimeoutExpired("observer",1800)
        with patch.object(observer.Path,"resolve",lambda self,**kw:self), \
             patch.object(observer.Path,"read_bytes",return_value=b"executable"), \
             patch.object(observer.Path,"mkdir"), \
             patch.object(observer.Path,"write_text"), \
             patch.object(observer.Path,"write_bytes"), \
             patch.object(observer,"source_bytes",return_value=b"trusted supplement"), \
             patch.object(observer,"dependency_identity",return_value="observed dependencies"), \
             patch.object(observer.Path,"open",return_value=MagicMock()), \
             patch.object(observer,"identity",side_effect=[c,h,e,stage,("0"*40,c[1]) if changed else c,h,e,stage]), \
             patch.object(observer,"stage_sources",return_value={"source":"inert"}), \
             patch.object(observer.tempfile,"mkdtemp",return_value="/inert/output"), \
             patch.object(observer.shutil,"which",return_value="/inert/tool"), \
             patch.object(observer.subprocess,"check_output",side_effect=["1.4.2","Swift version 6.2.3 (release)","v24.22.3","Chrome151"]), \
             patch.object(observer.subprocess,"run"), \
             patch.object(observer.subprocess,"Popen",return_value=child) as launch, \
             patch.object(observer,"stop_group",return_value=True) as cleanup, \
             patch.dict(observer.os.environ,{"EXACT_ROOT":str(exact),"CHROME":"/chrome"}):
            result,log=observer.run_rehearsal(candidate)
        self.assertEqual(result["status"],"blocked")
        self.assertEqual(result["exit_code"],None if timeout else 0)
        self.assertEqual(log,"")
        self.assertEqual(result["environment"]["sha"],c[0])
        self.assertEqual(result["environment"]["stage"],stage)
        self.assertEqual(len(result["environment"]["nonce"]),64)
        self.assertEqual(launch.call_args.args[0],["bash","Navigation/Tests/Linux/run.sh","/inert/output"])
        self.assertTrue(launch.call_args.kwargs["start_new_session"])
        child.wait.assert_called_once_with(timeout=1800)
        if timeout:
            cleanup.assert_called_once_with(child)
            self.assertIn("owned process group absent",result["reason"])
        elif changed:
            self.assertIn("Inputs changed",result["reason"])
        else:
            self.assertIn("missing observers",result["reason"])

    def test_inert_complete_process_remains_blocked(self):
        self.exercise_inert_process()

    def test_inert_post_run_changed_identity(self):
        self.exercise_inert_process(changed=True)

    def test_inert_timeout_uses_group_cleanup(self):
        self.exercise_inert_process(timeout=True)

    def test_exited_leader_still_kills_descendants(self):
        child=MagicMock(); child.pid=123; child.wait.return_value=0
        with patch.object(observer.os,"killpg",side_effect=[None,None,ProcessLookupError()]) as kill:
            self.assertTrue(observer.stop_group(child))
        self.assertEqual([call.args for call in kill.call_args_list],
                         [(123,observer.signal.SIGTERM),(123,observer.signal.SIGKILL),(123,0)])

    def test_live_group_cleanup_not_confirmed(self):
        child=MagicMock();child.pid=123;child.wait.return_value=0
        with patch.object(observer.os,"killpg"):
            self.assertFalse(observer.stop_group(child))



class CompatibilityTests(unittest.TestCase):
    def test_swift_and_fixture_rejections(self):
        self.assertEqual(observer.swift_fixture("Swift version 6.2.3 (release)"),b"")
        for version,data in [("Swift version 6.1.2",None),("Swift version 6.1.2",b"x"*170+b"\n"),
                             ("Swift version 6.2.3",b"fixture"),("Swift version 6.1.3",None)]:
            with self.assertRaises(ValueError):
                observer.swift_fixture(version,data)

    def test_tool_drift(self):
        records={"Swift":{"invocation":"swiftc","path":"/tool","sha256":"old"}}
        with patch.object(observer.Path,"read_bytes",return_value=b"changed"), patch.object(observer.shutil,"which",return_value="/tool"), patch.object(observer.Path,"resolve",lambda self,**kw:self):
            self.assertNotEqual(observer.tool_identity(records),records)


    def test_alias_retarget_same_bytes(self):
        digest=observer.hashlib.sha256(b"same").hexdigest()
        records={"Swift":{"invocation":"swiftc","path":"/old","sha256":digest}}
        with patch.object(observer.shutil,"which",return_value="/new"), patch.object(observer.Path,"resolve",lambda self,**kw:self), patch.object(observer.Path,"read_bytes",return_value=b"same"):
            self.assertNotEqual(observer.tool_identity(records),records)

    def test_dependency_drift(self):
        records={"inert":"identity"}
        with patch.object(observer,"tool_identity",return_value=records), patch.object(observer,"dependency_identity",return_value="changed"):
            self.assertFalse(observer.runtime_matches(records,observer.Path("/deps"),"original"))


class WorkspaceDependencyTests(unittest.TestCase):
    def test_only_literal_known_workspace_link(self):
        observer.validate_workspace_link("@exact/actions","../../packages/actions")
        for relative,literal in [("@exact/other","../../packages/actions"),
                                  ("@exact/actions","/exact/packages/actions"),
                                  ("@exact/actions","../../packages/other"),
                                  ("@exact/actions","../../packages/actions/../actions")]:
            with self.assertRaises(ValueError):
                observer.validate_workspace_link(relative,literal)

    def test_tracked_closure_and_drift(self):
        tracked={"packages/actions/package.json":b"pinned"}
        first=observer.validate_workspace_files(tracked,dict(tracked))
        self.assertEqual(first,observer.validate_workspace_files(tracked,dict(tracked)))
        for observed in [{}, {**tracked,"packages/actions/untracked":b"extra"},
                         {"packages/actions/package.json":b"changed"}]:
            with self.assertRaises(ValueError):
                observer.validate_workspace_files(tracked,observed)

if __name__ == "__main__":
    unittest.main()
