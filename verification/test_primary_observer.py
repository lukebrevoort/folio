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

    def test_library_sources_come_from_the_candidate(self):
        expected = {"Library/fileNotebook.ts", "Library/NotebookOrganization.swift",
                    "Library/FilingVisit.swift"}
        self.assertEqual({p for p in observer.PRODUCTION if p.startswith("Library/")}, expected)
        self.assertTrue(expected.isdisjoint(observer.FIXTURES))

    def test_pinned_staging_scripts_consume_the_library_inputs(self):
        # Inspect committed inputs at the harness pin, without running either script.
        root = observer.Path(__file__).resolve().parents[1]
        for script, fragment in (
            ("run.sh", b'cp Library/fileNotebook.ts "$EXACT_APP_DIR/Library/"'),
            ("compile.sh", b"Library/{NotebookOrganization,FilingVisit}.swift"),
        ):
            path = "Navigation/Tests/Linux/" + script
            with self.subTest(script=script):
                data = observer.source_bytes(root, observer.HARNESS_SHA, path, observer.FIXTURES[path])
                self.assertIn(fragment, data)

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


class ComposedWorkspaceTests(unittest.TestCase):
    def dependency(self, failure=None):
        root=observer.Path("/exact/node_modules")
        link=root/"@exact/actions"
        target=observer.Path("/exact/packages/actions")
        tracked=target/"package.json"
        extra=target/".untracked"
        def resolve(path, **kwargs):
            if path==link:
                return observer.Path("/outside") if failure=="outside" else target
            return path
        def glob(path, pattern):
            if path==root:
                return [link]
            if path==target:
                return [tracked,extra] if failure=="untracked" else [tracked]
            raise AssertionError("unexpected directory traversal: "+str(path))
        def git(path,*args):
            self.assertEqual(path,observer.Path("/exact"))
            if args==("rev-parse","HEAD"):
                return observer.EXACT_SHA.encode()
            if args==("rev-parse",observer.EXACT_SHA+"^{tree}"):
                return b"b"*40
            if args==("ls-tree","-r","-z",observer.EXACT_SHA,"--","packages/actions"):
                return b"100644 blob "+b"a"*40+b"\tpackages/actions/package.json\0"
            if args==("show",observer.EXACT_SHA+":packages/actions/package.json"):
                return b"pinned"
            raise AssertionError(args)
        def symlink(path):
            return path==link or (failure=="alias" and path==target)
        literal="../../packages/other" if failure=="retarget" else "../../packages/actions"
        with patch.object(observer.Path,"resolve",resolve), \
             patch.object(observer.Path,"rglob",glob), \
             patch.object(observer.Path,"is_symlink",symlink), \
             patch.object(observer.Path,"is_dir",lambda path:path in (root,target,target.parent)), \
             patch.object(observer.Path,"is_file",lambda path:path in (tracked,extra)), \
             patch.object(observer.Path,"read_bytes",lambda path:b"changed" if failure=="mutation" else b"pinned"), \
             patch.object(observer.Path,"stat",return_value=MagicMock(st_mode=0o100755 if failure=="mode" else 0o100644)), \
             patch.object(observer.os,"readlink",return_value=literal), \
             patch.object(observer,"git",git):
            return observer.dependency_identity(root)

    def test_composed_known_link_and_repeat(self):
        self.assertEqual(self.dependency(),self.dependency())
        self.assertEqual(len(self.dependency()),64)

    def test_composed_rejects_outside_alias_untracked_mode_and_drift(self):
        for failure in ("outside","alias","untracked","mode","retarget","mutation"):
            with self.subTest(failure=failure), self.assertRaises(ValueError):
                self.dependency(failure)

if __name__ == "__main__":
    unittest.main()
