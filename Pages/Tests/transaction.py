"""Run each writer or crash in a fresh process under the test's private temporary directory."""
import plistlib as pl
import subprocess as sp
import tempfile
import uuid
from pathlib import Path

if not __debug__:
    raise RuntimeError("Assertions must be enabled")

def run(op, root, fault='none'):
    p=sp.run(['./check',op,root,fault],text=True,capture_output=True)
    assert p.returncode==(0 if fault in ('none','cancel','throw-writer','throw-catalog') else 77), (op,root,fault,p.returncode,p.stderr[:700])
    return p.stdout.strip()
def read(p):
    return pl.loads(p.read_bytes())
def put(p,v):
    p.write_bytes(pl.dumps(v,fmt=pl.FMT_BINARY))
def seed():
    root=Path(tempfile.mkdtemp(dir='.',prefix='fixture-'))
    run('seed',root)
    library=root/'folio-pdfs/library.plist'
    index=read(library)
    child=root/'folio-notebooks'/index['recent']
    book=child/'folio-notebook.plist'
    return root,library,child,book
base='0,2,3,4'
outcomes=dict(move='0,3,2,4',trash='0,3,4',duplicate='0,2,2,3,3,4',restore=base)
for op,result in outcomes.items():
    stages=['intent','ready','writer','catalog','none','cancel','throw-writer','throw-catalog']
    if op=='duplicate': stages += ['ink0','paper0','ink1','paper1']
    for fault in stages:
        root,library,child,book=seed()
        if op=='restore':
            run('trash',root)
            run('stale',root)
        old=run('read',root)
        assert old==(outcomes['trash'] if op=='restore' else base)
        before=read(book)
        original={f:f.read_bytes() for f in child.rglob('*.folio-page')}
        run(op,root,fault)
        new=fault in ('writer','catalog','none','throw-writer','throw-catalog')
        expected=result if new else old
        # Resume before catalog reconciliation must not authorize any unlisted file.
        order=read(book)['order']
        targets = [c["target"] for c in read(library).get("intent", {}).get("reservations", [])]
        run('resume',child)
        assert read(book)['order']==order
        assert run('read',root)==expected,(op,fault)
        assert run('read',root)==expected
        index=read(library)
        assert 'intent' not in index
        entry=index['notebooks'][0]
        saved=read(book)
        assert entry['order']==saved['order']==order
        assert saved['active']==before['active'] and order[0]==before['order'][0]
        assert entry.get('generation')==saved.get('orderGeneration')
        assert all(p.read_bytes()==v for p,v in original.items())
        abandoned = entry.get("abandonedTargets", [])
        if op == "duplicate" and not new:
            assert len(abandoned) == 2 and set(abandoned).isdisjoint(order)
            if fault == "cancel":
                unlisted = {p.stem for p in child.rglob("*.folio-page")} - set(order)
                assert set(abandoned) == unlisted
            else:
                assert abandoned == targets
        else:
            assert not abandoned
        if op=='duplicate' and new:
            assert len(set(order))==6
            for i,style in [(2,'grid'),(4,'blank')]:
                assert (child/f'folio-paper-{order[i]}.v1').read_text()==f"FolioPaper/1 {entry['id']} {order[i]} {style}\n"
        if not new: assert order==before['order']
        if fault=='writer':
            run('park',root)
            parked=read(library)['notebooks'][0]
            assert parked['order']==order and parked['parked']==saved['active']
            run('unpark',root)
            assert run('read',root)==expected
            print('PASS parked and returned after',op)
    print('PASS',op,len(stages),'cases')
for mutation in ('wrongGeneration','wrongOrder','oldCheckpoint','missingCopy','wrongPaper','wrongInk','missingTrash'):
    root,library,child,book=seed()
    if mutation=='missingTrash': run('trash',root)
    else: run('duplicate',root,'writer' if mutation!='oldCheckpoint' else 'none')
    data=read(book)
    if mutation=='missingTrash':
        ident=data['deleted']['before'][1]
        (child/'folio-pages'/f'{ident}.folio-page').rename(child/'withheld')
    elif mutation=='wrongPaper':
        ident=data['order'][2]
        (child/f'folio-paper-{ident}.v1').rename(child/'withheld')
    elif mutation=='wrongInk':
        ident=data['order'][2]
        file=child/'folio-pages'/f'{ident}.folio-page'
        record=read(file)
        record['ink']=b'wrong'
        put(file,record)
    elif mutation=='missingCopy':
        ident=data['order'][2]
        (child/'folio-pages'/f'{ident}.folio-page').rename(child/'withheld')
    else:
        if mutation=='wrongGeneration': data['orderGeneration']=str(uuid.uuid4())
        else: data['order'][1:3]=reversed(data['order'][1:3])
        put(book,data)
    saved=library.read_bytes()
    if "intent" in read(library):
        files = {p: p.read_bytes() for p in root.rglob("*") if p.is_file()}
        assert run("hold", root) == "held"
        assert files == {p: p.read_bytes() for p in root.rglob("*") if p.is_file()}
    else:
        assert run("deny", root) == "denied"
    assert saved==library.read_bytes()
    print('PASS rejected',mutation)
root,library,child,book=seed()
saved = {p: p.read_bytes() for p in root.rglob('*') if p.is_file()}
run('refuse',root)
assert saved == {p: p.read_bytes() for p in root.rglob('*') if p.is_file()}
assert read(library)['version'] == 2
print('PASS original notebook, stale visit and pending edit refused without changing v2')
run('move',root)
run('append',root)
assert run('read',root)=='0,3,2,4,5'
print('PASS real append-only suffix')

root, library, child, book = seed()
run("duplicate", root, "writer")
files = {p: p.read_bytes() for p in root.rglob("*") if p.is_file()}
for _ in range(2):
    assert run("failedCheckpoint", root) == "held"
    assert files == {p: p.read_bytes() for p in root.rglob("*") if p.is_file()}
assert run("read", root) == outcomes["duplicate"]
assert "intent" not in read(library)
print("PASS persistent catalog write failure, read-only Library, successful later reconciliation")

root, library, child, book = seed()
history = []
for stage in ("ink0", "paper1"):
    run("duplicate", root, stage)
    history.extend(copy["target"] for copy in read(library)["intent"]["reservations"])
    assert run("read", root) == base
    assert read(library)["notebooks"][0]["abandonedTargets"] == history
run("duplicate", root)
assert run("read", root) == outcomes["duplicate"]
assert read(library)["notebooks"][0]["abandonedTargets"] == history
assert set(history).isdisjoint(read(book)["order"])
print("PASS exact abandoned reservations retained separately across two crashes and a later copy")
