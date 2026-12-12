"""One-shot disposable Simulator verification of the pinned public candidate."""
import hashlib, json, os, platform, plistlib, re, shutil, subprocess, sys, tempfile, time, uuid
from pathlib import Path
HERE=Path(__file__).resolve().parent
BASE="478449e66d80ebc9596bf8bea9f54bbb873d584f"
HEAD="5055f20f7f331864fe61d5adab9cba8a078c7db6"
TREE="9e308307798b0ee320ab3fe77d88a115d965408c"
EXACT="26396c4acb2ac22328b0f72f84af28f460e73c75"
IMAGE="20261123.0387.2"
DEVICE="iPad Pro 11-inch (M5)"
RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-0"
BUNDLE="com.lukebrevoort.folio"
DIAG=HERE/"support/host/diagnostics.py"
FIX=HERE/"folio-handoff.test.contract"
phase="configuration"
def check(ok):
    if not ok: raise ValueError()
def sha(p): return hashlib.sha256(p.read_bytes()).hexdigest()
def verify_files():
    check(sha(DIAG)=="93036ad7f8d434fc1adf5e1b94032fad966ac2c1eacb9c1bcf8d9d360f07c4a0")
    check(sha(FIX)=="142e33cc4592be6148f8c135e44e6d1a883f6551fbce4a0c3f25119ed99db9e9")
def select(xcode,sdk,swift,devices,runtimes):
    check(xcode.splitlines()==["Xcode 27.1","Build version 27A9275"] and sdk=="27.1")
    match=re.search(r"Swift version (\d+)\.(\d+)",swift)
    check(match and tuple(map(int,match.groups())) >= (6,4))
    d,=[v["identifier"] for v in devices["devicetypes"] if v["name"]==DEVICE]
    check(d.startswith("com.apple.CoreSimulator.SimDeviceType.iPad-"))
    r,=[v for v in runtimes["runtimes"] if v["identifier"]==RUNTIME and v["isAvailable"] is True]
    check(any(t["identifier"]==d for t in r["supportedDeviceTypes"]))
    return d
def live_result(result):
    check([result["passed"],result["failed"],result["skipped"],result.get("cached",0)]==[1,0,0,0])
    row,=result["results"]
    check(row["name"]==FIX.read_text().split('"')[1] and row["failures"]==[] and not row.get("skipped") and not row.get("cached"))
def stage(repo,dst,env):
    def git(*a):
        return subprocess.check_output(["git","-C",repo,*a],env=env,stderr=subprocess.DEVNULL,timeout=30).decode().strip()
    check(git("merge-tree","--write-tree",BASE,HEAD)==TREE)
    git("diff","--exit-code",HEAD,TREE,"--","app.contract","app.ts","app.json","toolbar.contract","library.contract","modules/apple","Storage","assets","scripts")
    dst.mkdir()
    env=env|{"GIT_INDEX_FILE":str(dst.parent/"private.index")}
    git("read-tree",TREE)
    git("checkout-index","--all","--prefix",str(dst)+"/")
    check(git("write-tree")==TREE)
def begin(p):
    global phase
    phase=p
    print("START",p,flush=True)
def run(repo,work,log):
    verify_files()
    from support.host import diagnostics as diag
    check(os.access(DIAG,os.X_OK))
    check(platform.system()=="Darwin" and platform.machine()=="arm64" and sys.version_info>=(3,13))
    check(os.environ.get("GITHUB_REPOSITORY")=="lukebrevoort/folio" and os.environ.get("RUNNER_ENVIRONMENT")=="github-hosted")
    check(os.environ.get("ImageVersion")==IMAGE and os.environ.get("FOLIO_PUBLIC_STANDARD")=="yes")
    check(all(hasattr(os,k) for k in ("waitid","WNOWAIT","killpg")))
    env={k:v for k,v in os.environ.items() if k in ("PATH","HOME","TMPDIR","LANG","USER","LOGNAME","RUSTUP_HOME","CARGO_HOME")}
    env.update(DEVELOPER_DIR="/Applications/Xcode_27.1.app/Contents/Developer",EXACT_FEEDBACK="0")
    source=work/"source"
    exact=work/"exact"
    output=work/"output"
    begin("candidate-tree")
    stage(repo,source,env)
    def cmd(*args,sec=15,cwd=work,merge=False):
        return diag.run_command(args,cwd=cwd,env=env,log=log,seconds=sec,merge=merge)
    def sim(*args,sec=15): return cmd("xcrun","simctl",*args,sec=sec)
    begin("inventory")
    d=select(cmd("xcodebuild","-version"),cmd("xcrun","--sdk","iphonesimulator","--show-sdk-version"),
             cmd("xcrun","swift","--version"),json.loads(sim("list","devicetypes","--json")),json.loads(sim("list","runtimes","--json")))
    begin("create")
    device=str(uuid.UUID(sim("create","Folio-private-"+uuid.uuid4().hex,d,RUNTIME,sec=30))).upper()
    failed=False
    try:
        begin("boot")
        sim("boot",device,sec=45)
        begin("boot-status")
        sim("bootstatus",device,"-b",sec=210)
        check(any(x["udid"].upper()==device and x["state"]=="Booted" and x["deviceTypeIdentifier"]==d for x in json.loads(sim("list","devices","--json"))["devices"][RUNTIME]))
        begin("pins")
        cmd("bash",source/"scripts/fetch-exact.sh",exact,sec=180)
        check(cmd("git","rev-parse","HEAD",cwd=exact)==EXACT)
        tools=work/"tools"
        begin("bun")
        cmd("npm","install","--prefix",tools,"--no-audit","--no-fund","bun@1.4.2",sec=90)
        guard=work/"guard"
        guard.mkdir()
        (guard/"codesign").symlink_to(DIAG)
        env.update(PATH=f"{guard}:{tools}/node_modules/.bin:{env['PATH']}",EXACT_SIM=device,EXACT_ROOT=str(exact),
                   EXACT_APPLE_OUTPUT=str(output),FOLIO_ADHOC_ROOT=str(work),EXACT_IOS_SIM_ARCH="arm64",
                   EXACT_UPDATE_TRUST="development",HERMES_LEAN_SYS_MIRROR="https://github.com/expo/ibex2/releases/download")
        check(cmd("bun","--version")=="1.4.2")
        begin("rust")
        cmd("rustup","toolchain","install","1.100.1","--profile","minimal","--component","llvm-tools,rustfmt,clippy","--target","aarch64-apple-ios-sim,wasm32-unknown-unknown","--no-self-update",sec=240)
        begin("rust-version")
        check(cmd("cargo","--version",cwd=exact).startswith("cargo 1.100.1 "))
        begin("dependencies")
        cmd("bun","install","--frozen-lockfile",sec=120,cwd=exact)
        begin("cargo-fetch")
        cmd("cargo","+1.100.1","fetch","--locked",sec=180,cwd=exact)
        begin("hermes")
        cmd("cargo","+1.100.1","run","--locked","--manifest-path","vendor/ibex/crates/hermes-lean-sys-installer/Cargo.toml","--","--target","aarch64-apple-ios-sim",sec=600,cwd=exact)
        begin("host-bake-tool")
        end=time.monotonic()+2400
        diag.run_folio_build(["cargo","+1.100.1","build","--locked","--profile","host-dev","-p","exact-js-bake-tool","--target","aarch64-apple-darwin"],
            cwd=exact,env={k:v for k,v in env.items() if k!="FOLIO_ADHOC_ROOT"}|{"MACOSX_DEPLOYMENT_TARGET":"14.0","IPHONEOS_DEPLOYMENT_TARGET":"17.0"},log=log,seconds=720)
        begin("exact-build")
        diag.run_folio_build(["bash",source/"scripts/run-ios.sh","--build-only"],cwd=source,env=env,log=log,seconds=int(end-time.monotonic()))
        begin("binary")
        app,=[p.parent for p in output.rglob("*.app/Info.plist") if plistlib.loads(p.read_bytes()).get("CFBundleIdentifier")==BUNDLE]
        info=plistlib.loads((app/"Info.plist").read_bytes())
        check(info["CFBundleSupportedPlatforms"]==["iPhoneSimulator"] and not list(app.rglob("embedded.mobileprovision")))
        check("Signature=adhoc" in cmd("/usr/bin/codesign","-dv","--verbose=4",app,merge=True).splitlines())
        binary=info["CFBundleExecutable"]
        digest=sha(app/binary)
        begin("contract-compiler")
        diag.run_folio_build(["cargo","+1.100.1","build","--locked","-p","contract","--bin","contract"],cwd=exact,
            env={k:v for k,v in env.items() if k!="FOLIO_ADHOC_ROOT"},log=log,seconds=360)
        begin("install")
        sim("install",device,app,sec=60)
        def same(): check(sha(Path(sim("get_app_container",device,BUNDLE,"app"))/binary)==digest)
        same()
        begin("page-two-platform")
        target=source/".exact/folio-ios"
        fixture=target/FIX.name
        shutil.copyfile(FIX,fixture)
        env.update(EXACT_APP_DIR=str(target))
        record=cmd("bun",exact/"scripts/agent.mjs","ios","--json","--app",target,"--touch","platform","--storage","folio-"+uuid.uuid4().hex,"--reset-storage","--test",fixture,cwd=target,sec=180)
        live_result(json.loads(record))
        same()
        begin("live-cold-reopen")
        result=cmd("bash",source/"scripts/check-ipad-reopen.sh","--live",sec=240,cwd=source)
        check("Reopened the same mounted page with 1 visible stroke(s) and the selected tool." in result.splitlines())
        same()
    except Exception:
        if isinstance(sys.exc_info()[1],subprocess.TimeoutExpired): print("TIMEOUT",phase,flush=True)
        print("FAIL",phase,flush=True)
        failed=True
    finally:
        for action in ("shutdown","delete"):
            begin(action)
            try: sim(action,device,sec=45)
            except Exception:
                print("FAIL",action,flush=True)
                failed=True
    return not failed
if __name__=="__main__":
    os.umask(0o077)
    try:
        check(len(sys.argv)==2)
        with tempfile.TemporaryDirectory(prefix="folio-only-") as tmp:
            work=Path(tmp).resolve()
            with (work/"commands").open("w+b") as log:
                passed=run(Path(sys.argv[1]).resolve(),work,log)
            begin("workspace-cleanup")
        if not passed: sys.exit(1)
        print("PASS page-two-and-independent-live-reopen")
    except Exception:
        print("FAIL",phase)
        sys.exit(1)
