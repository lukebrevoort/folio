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
    assert p.returncode==(0 if fault in ('none','cancel','throw-writer','throw-catalog') or fault.startswith('replace-') else 77), (op,root,fault,p.returncode,p.stderr[:700])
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

# The same Linux writer and real PDF reader exercise the mixed checkpoint.
import runpy
lecture = runpy.run_path('PDF/Tests/fixture.py')['lecture']
def mixed_seed():
    root, library, child, book = seed()
    run('anchor', root)
    lecture(root / 'insert.pdf', 'Offset A')
    lecture(root / 'end.pdf', 'Offset B')
    return root, library, child, book

def bindings(root):
    return [line.split() for line in run('mixed', root).splitlines()]

for stage in ('before','intent','asset','ink0','ink1','ready','cancel',
              'writer','catalog','installed','throw-writer','throw-catalog','none'):
    root, library, child, book = mixed_seed()
    before = read(book)
    originals = {p:p.read_bytes() for p in root.rglob('*') if p.is_file() and p not in (library,book)}
    run('insert',root,stage)
    committed = stage in ('writer','catalog','installed','throw-writer','throw-catalog','none')
    intent = read(library).get('intent',{}).get('insertion')
    if stage == 'writer':
        assert len(run('changedBlank',root).splitlines())==2
    visible = bindings(root)
    resolved = library.read_bytes()
    assert bindings(root) == visible and library.read_bytes() == resolved
    assert all(p.read_bytes() == v for p,v in originals.items())
    index = read(library)
    assert 'intent' not in index and index['recent'] == child.name
    entry = index['notebooks'][0]
    after = read(book)
    assert before['active'] == after['active'] and after['order'] == entry['order']
    if committed:
        assert index['version'] == 4 and len(visible) == 2
        assert [v[2:] for v in visible] == [['0','0'],['1','90']]
        assert visible[0][1] == visible[1][1]
        assert after['order'] == before['order'][:1] + [v[0] for v in visible] + before['order'][1:]
        assert run('read',root) == '0,0,0,2,3,4'
    else:
        assert not visible and after['order'] == before['order']
        if intent:
            assert entry['abandonedTargets'] == [intent['receipt']['package']] + [p['id'] for p in intent['pages']]
        assert run('read',root) == base
    print('PASS mixed', stage, 'committed' if committed else 'original')

run('end',root)
both = bindings(root)
assert len(both)==4 and both[:2]==visible and both[2][1]!=both[0][1]
assert read(book)['order'][-2:] == [p[0] for p in both[2:]]
run('duplicate',root,'writer')
copies = bindings(root)
assert len(copies)==6 and copies[0::2][:2] == both[:2]
assert copies[1][1:]==copies[0][1:] and copies[3][1:]==copies[2][1:]
run('markCopy',root)
assert run('read',root)=='0,0,77,0,0,2,3,4,0,0'
run('trash',root)
assert bindings(root)==copies[1:]
run('restore',root)
assert bindings(root)==copies
run('move',root)
assert bindings(root)==[copies[1],copies[0],*copies[2:]]
run('park',root)
run('unpark',root)
assert read(library)['version']==4 and bindings(root)==[copies[1],copies[0],*copies[2:]]
print('PASS two mixed sources, end, duplicate and independent edit, Trash, restore, reorder and reopen')

for mutation in ('missing','changed','mapping','downgrade'):
    root,library,child,book=mixed_seed()
    run('insert',root,'writer')
    data=read(library)
    insertion=data['intent']['insertion']
    file=library.parent/insertion['receipt']['package']/'source.pdf'
    if mutation=='missing': file.rename(root/'held')
    if mutation=='changed': file.write_bytes((root/'end.pdf').read_bytes())
    if mutation=='mapping':
        insertion['pages'][0]['sourceIndex']=1
        put(library,data)
    if mutation=='downgrade':
        data['version']=3
        put(library,data)
    snapshot={p:p.read_bytes() for p in root.rglob('*') if p.is_file()}
    for _ in range(2):
        if mutation in ('missing','changed'): assert run('hold',root)=='held'
        else: assert run('deny',root)=='denied'
        assert snapshot=={p:p.read_bytes() for p in root.rglob('*') if p.is_file()}
    print('PASS held mixed',mutation)

for op in ('move','insert'):
    for fault in ('replace-ready','replace-rollback','replace-writer'):
        root, library, child, book = mixed_seed()
        before = read(book)
        run(op,root,fault)
        assert library.read_bytes() == b'external replacement'
        assert (read(book)['order'] == before['order']) == (fault != 'replace-writer')
        assert run('deny',root) == 'denied'
        assert library.read_bytes() == b'external replacement'
        print('PASS preserved external replacement',op,fault)

# Four distinct private assets at the limit. Pad before startxref so offsets
# and the source's two actual page geometries are unchanged.
root, library, child, book = mixed_seed()
source = root/'end.pdf'
prefix, marker, suffix = source.read_bytes().rpartition(b'startxref')
assert marker
source.write_bytes(prefix + b'%' + b' '*(16*1024*1024-source.stat().st_size-2) + b'\n' + marker + suffix)
assert source.stat().st_size==16*1024*1024
for _ in range(4):
    run('end',root)
assets = read(library)['notebooks'][0]['assets']
assert len(assets)==4 and sum(a['bytes'] for a in assets)==64*1024*1024
before = (library.read_bytes(),book.read_bytes(),set(root.rglob('*')))
run('budget',root)
assert before == (library.read_bytes(),book.read_bytes(),set(root.rglob('*')))
print('PASS 64 MiB per book accepted, excess refused before reservation')
