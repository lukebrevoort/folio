// Production Exact entry + writer. Linux supplies the PDF surface, mark
// geometry and local Files picker. No request or reply is rewritten.
import assert from 'node:assert/strict';
import {currentThumbnails} from '../../../Thumbnails/Tests/primary.mjs';
import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {chmodSync,existsSync,readFileSync,readdirSync,renameSync,statSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';

const hash=path=>createHash('sha256').update(readFileSync(path)).digest('hex');
const ticket=s=>({op:'exportPDF',ticket:s.exportTicket,book:s.book,visit:s.visit,
  page:s.active,source:s.active,revision:s.revision,folder:''});
const identity=s=>[s.book,s.visit,s.active,s.revision,s.visibleStrokeCount,s.canUndo,s.canRedo,s.dirty,s.failed];
const marks=[{value:0x1e52ad,x:65,y:59,width:42},{value:0xb12828,x:244,y:227,width:81}];

export async function exercise(mode,{page,get,send,state,mounted,shelf,requests,inventory,out}) {
  const root=join(out,'store'), provider=join(root,'Lecture.pdf'), second=join(out,'Second.pdf');
  const layout=join(root,'folio-library-layout.plist'), record=join(out,'export.json');
  const destination=join(out,'Files','Annotated.pdf');
  const packagePath=book=>join(root,'folio-pdfs',book.id);
  const source=book=>join(packagePath(book),'source.pdf');
  const pages=book=>join(packagePath(book),'folio-pages');
  const archive=book=>join(pages(book),book.page+'.folio-page');
  const files=()=>({...inventory(),...(existsSync(layout)?{[layout]:hash(layout)}:{})});
  // Include metadata to detect replacing a note with the same bytes.
  const frozen=()=>Object.entries(files()).sort().map(([file,digest])=>{
    const s=statSync(file,{bigint:true});
    return [file,digest,s.ino,s.mtimeNs];
  });
  const shot=name=>page.screenshot({path:join(out,'export-'+name+'.png')});
  const events=()=>send({fixture:'exportEvents'});
  const counts=async (renders,offers,copies)=>assert.deepEqual(await events(),{renders,offers,copies,clean:true});
  const reject=async packet=>{
    const before=frozen(), seen=await events();
    assert.equal((await send(packet)).ok,false,'Writer accepted a stale export');
    assert.deepEqual(await events(),seen,'Refusal reached rendering or Files');
    assert.deepEqual(frozen(),before);
  };
  const pagesMenu=async ()=>{
    await get('pages').click();
    await get('page-list').waitFor();
  };
  const ready=()=>page.waitForFunction(()=>document.querySelector('[data-testid="export-pdf"]')?.disabled===false);
  const expect=async (book,values=[book.mark.value])=>{
    const live=await mounted();
    assert.deepEqual([live.book,live.active,live.pages[1].id,live.fixedPages],[book.id,book.page,book.page,true]);
    assert.deepEqual(await send({fixture:'inspect'}),{drawing:values,input:true});
    return live;
  };
  const first=await mounted();
  if(mode==='export-seed') {
    assert(!first.fixedPages && first.exportTicket==='');
    await pagesMenu();
    assert.equal(await get('export-pdf').count(),0);
    await reject({...ticket(first),ticket:first.fingerTicket||first.book});
    await get('pages').click();
    await shelf();
    const books=[];
    for(const mark of marks) {
      if(books.length) {
        // Same provider filename, different selectable contents. Restore the
        // first provider afterward so reopening by title would be detectable.
        renameSync(provider,join(out,'First.pdf'));
        execFileSync('python3',['-B','-c',
          'from pathlib import Path; import sys; sys.path.insert(0,"PDF/Tests"); from fixture import lecture; lecture(Path(sys.argv[1]),"Workshop pages")',provider]);
      }
      await get('library-import-pdf').click();
      const pdf=await mounted();
      assert(pdf.fixedPages && pdf.pages.length===2);
      await pagesMenu();
      assert.equal(await get('export-pdf').count(),1,'Pages has no Export PDF action for an imported notebook');
      const book={id:pdf.book,page:pdf.pages[1].id,mark};
      assert.equal(hash(source(book)),hash(provider));
      if(!books.length) await shot('open');
      await get('open-page-'+book.page).click();
      assert.equal((await mounted()).active,book.page);
      assert((await send({fixture:'stroke',...mark})).ok);
      const marked=await expect(book);
      assert(marked.exportTicket && marked.canUndo && marked.visibleStrokeCount===1);
      book.revision=marked.revision;
      book.held=ticket(marked);
      books.push(book);
      assert.equal((await shelf()).recent,book.id);
    }
    renameSync(provider,second);
    renameSync(join(out,'First.pdf'),provider);
    assert.notEqual(hash(provider),hash(second));
    assert.notEqual(books[0].id,books[1].id);
    assert.notEqual(books[0].page,books[1].page);
    writeFileSync(record,JSON.stringify({books}),{flag:'wx'});
    await counts(0,0,0);
    console.log('PASS ordinary note refused, two PDF imports, distinct page-two marks and sources');
    return;
  }
  const {books,originals}=JSON.parse(readFileSync(record)), [a,b]=books;
  assert.equal(hash(source(a)),hash(provider));
  assert.equal(hash(source(b)),hash(second));
  const byID=(s,id)=>s.items.find(item=>item.id===id);
  const inkFiles=()=>Object.fromEntries(Object.entries(files()).filter(([p])=>p.endsWith('.folio-page') ||
    p.endsWith('/source.pdf') || p.endsWith('/source.plist') || p.endsWith('/folio-notebook.plist') || p===provider));
  if(mode==='export-file') {
    await expect(b);
    const before=inkFiles();
    await shelf();
    for(const [book,folder] of [[a,'Algebra'],[b,'Studio']]) {
      await get('library-edit-'+book.id).click();
      await get('library-edit-title').fill('Lecture');
      await get('library-to-new').click();
      await get('library-edit-folder').fill(folder);
      await get('library-edit-save').click();
      await get('library-edit-title').waitFor({state:'detached'});
      const s=(await state()).shelf;
      book.folder=byID(s,book.id).parentID;
      assert.equal(byID(s,book.id).title,'Lecture');
      assert.equal(byID(s,book.folder).title,folder);
    }
    assert.notEqual(a.folder,b.folder);
    await get('library-open-'+b.folder).click();
    await get('library-back').waitFor();
    assert.equal(await get('library-open-'+a.id).count(),0);
    await get('library-open-'+b.id).click();
    await expect(b);
    const child=requests.findLast(r=>r.op==='openNotebook');
    assert.deepEqual([child.folder,child.book,child.page],[b.folder,b.id,b.page]);
    assert.deepEqual(inkFiles(),before);
    writeFileSync(record,JSON.stringify({books,originals:before}));
    console.log('PASS same title moved into Algebra and Studio, child opened by ID, archives unchanged');
    return;
  }
  assert.deepEqual(inkFiles(),originals);
  if(mode!=='export-reopen') await expect(b);
  const invoke=async notice=>{
    await ready();
    const prior=await state(), untouched=frozen();
    assert(prior.exportTicket && prior.revision===b.revision);
    const start=requests.length;
    await get('export-pdf').click();
    await page.waitForFunction(text=>document.querySelector('[data-testid="export-notice"]')?.innerText.startsWith(text),notice);
    await ready();
    const calls=requests.slice(start).filter(x=>x.op==='exportPDF');
    assert.deepEqual(calls,[ticket(prior)]);
    const after=await expect(b);
    assert.deepEqual(identity(after),identity(prior));
    assert.notEqual(after.exportTicket,prior.exportTicket);
    assert.deepEqual(frozen(),untouched,'Export wrote back to its input');
    return calls[0];
  };
  if(mode==='export-selected') {
    await pagesMenu();
    await ready();
    const untouched=frozen(), ids=first.pages.map(p=>p.id);
    const begin=async()=>{
      await get('pdf-select').click();
      await get('pdf-cancel').waitFor();
      assert(await get('pdf-export-selected').isDisabled());
      assert.equal(await get('export-pdf').count(),0);
      const live=await state();
      assert(live.pdfChoosing && live.exportTicket && live.fixedPages);
      assert.equal(live.pageTicket,'');
      assert.equal(live.pageSelecting,false);
      for(const control of ['pages-select','pages-restore','pages-trash','pages-duplicate','pages-move'])
        assert.equal(await get(control).count(),0);
      await reject({...ticket(live),op:'organizePages',action:'begin',value:''});
      assert.deepEqual(identity(await state()),identity(live));
      assert.deepEqual(live.pdfSelection,[]);
      return ticket(live);
    };
    const toggle=async (index,selected)=>{
      await get('pdf-toggle-'+ids[index]).click();
      await page.waitForFunction(([id,pressed])=>document.querySelector('[data-testid="pdf-toggle-'+id+'"]')
        ?.getAttribute('aria-pressed')===String(pressed),[ids[index],selected]);
    };
    const old=await begin();
    await toggle(1,true);
    await get('pdf-cancel').click();
    await ready();
    await reject({...old,pageIDs:ids[1]});
    for(const i of [0,1]) {
      const current=await begin();
      assert.notEqual(current.ticket,old.ticket);
      await reject({op:'selectPDF',action:'cancel',ticket:old.ticket,id:''});
      await toggle(1,true);
      await toggle(0,true);
      assert.deepEqual((await state()).pdfSelection,ids);
      await toggle(1-i,false);
      assert.deepEqual((await state()).pdfSelection,[ids[i]]);
      assert.deepEqual(identity(await expect(b)),identity(first));
      await currentThumbnails(page,state,2);
      await shot('selected-'+(i+1));
      const packet={...current,pageIDs:ids[i]};
      await get('pdf-export-selected').click();
      await ready();
      assert.equal(await get('export-notice').innerText(),'PDF copy saved.');
      assert.deepEqual(requests.findLast(r=>r.op==='exportPDF'),packet);
      await reject(packet);
      await counts(i+1,i+1,i+1);
      assert.deepEqual(identity(await expect(b)),identity(first));
      assert.deepEqual(frozen(),untouched);
      renameSync(destination,join(out,'Selected-'+(i+1)+'.pdf'));
    }
    console.log('PASS mounted selection, cancel and stale callback, canonical order, single-page copies, replay refused, unchanged active Page 2 and files');
    return;
  }
  if(mode==='export-cold') {
    const s=await shelf();
    assert.equal(s.recent,b.id);
    assert.equal(await get('continue-label').innerText(),'Continue in Studio');
    assert.equal(await get('continue-target').innerText(),'Lecture · Page 2');
    await shot('continue');
    await get('library-continue').click();
    const live=await expect(b);
    const open=requests.findLast(r=>r.op==='openNotebook');
    // Continue belongs to the root shelf and is restricted to its recent child.
    assert.equal(byID(s,b.id).parentID,b.folder);
    assert.deepEqual([open.visit,open.folder,open.book,open.page],[s.visit,'',b.id,b.page]);
    assert.notEqual(live.visit,b.held.visit);
    await reject(a.held);
    await reject(b.held);
    const current=ticket(live);
    for(const change of [{source:a.page},{visit:b.held.visit},{page:a.page,source:a.page},
      {book:a.id},{revision:'0'},{folder:a.folder},{extra:''}]) {
      await reject({...current,...change,ticket:(await state()).exportTicket});
    }
    await pagesMenu();
    await ready();
    const box=await get('export-pdf').boundingBox();
    assert(box && box.width>=44 && box.height>=44);
    await currentThumbnails(page,state,2);
    await shot('before');
    assert((await send({fixture:'cancelPicker'})).ok);
    const canceled=await invoke('Export canceled.');
    assert(!existsSync(destination));
    await counts(1,1,0);
    await shot('cancel');
    await reject(canceled);
    const zoom=await send({fixture:'render',scale:2});
    assert(zoom.visible && zoom.scale===2);
    const saved=await invoke('PDF copy saved.');
    await counts(2,2,1);
    await currentThumbnails(page,state,2);
    await shot('copied');
    await reject(saved);
    assert.deepEqual(readdirSync(join(out,'Files')),['Annotated.pdf']);
    const copy=hash(destination);
    assert.notEqual(copy,hash(second));
    await invoke('Couldn’t export');
    await counts(3,3,1);
    await page.setViewportSize({width:360,height:800});
    await page.emulateMedia({colorScheme:'dark'});
    await currentThumbnails(page,state,2);
    for(const id of ['export-notice','export-pdf']) {
      const rect=await get(id).boundingBox();
      assert(rect && rect.x>=0 && rect.x+rect.width<=360 && rect.y>=0 && rect.y+rect.height<=800);
    }
    await shot('refused');
    assert.equal(hash(destination),copy);
    assert.deepEqual(inkFiles(),originals);
    writeFileSync(join(out,'export-copy.sha256'),copy,{flag:'wx'});
    console.log('PASS cold Studio Continue, stale/extra fields, cancel, 2x export, duplicate, actual destination collision, zero input writes');
    return;
  }
  const savedCopy=readFileSync(join(out,'export-copy.sha256'),'utf8');
  assert.equal(hash(destination),savedCopy);
  const prior=frozen();
  if(mode==='export-guards') {
    const held=ticket(first);
    assert(held.ticket);
    assert((await send({fixture:'holdTurn'})).ok);
    await reject(held);
    assert((await send({fixture:'releaseTurn',cancel:true})).ok);
    assert.deepEqual(identity(await expect(b)),identity(first));
    const pause=await send({fixture:'strokeBarriers',packet:ticket(await state())});
    assert.deepEqual(pause,{touching:false,using:false,settling:false});
    assert.deepEqual(frozen(),prior);
    // Only the disposable copy is faulted. A different valid source and a
    // different valid page archive must both fail before the renderer runs.
    for(const [file,wrong] of [[source(b),source(a)],[archive(b),archive(a)]]) {
      const original=readFileSync(file);
      const packet=ticket(await state());
      assert(packet.ticket);
      try {
        writeFileSync(file,readFileSync(wrong));
        await reject(packet);
      } finally { writeFileSync(file,original); }
    }
    assert.deepEqual(inkFiles(),originals);
    const keep=frozen();
    assert((await send({fixture:'retireDuringRender'})).ok);
    const job=ticket(await expect(b));
    assert(job.ticket);
    assert.equal((await send(job)).ok,false);
    await counts(1,0,0);
    assert.deepEqual(frozen(),keep);
    assert.equal(hash(destination),savedCopy);
    console.log('PASS held turn, contact, swapped source and archive refused, retirement after capture prevented Files presentation');
  } else if(mode==='export-unsaved') {
    // A canvas with an unreported change cannot export older saved ink. Then
    // let the real writer try to save while its disposable directory is read-only.
    const packet=ticket(first);
    assert(packet.ticket);
    assert((await send({fixture:'unreported'})).ok);
    await reject(packet);
    assert.deepEqual(frozen(),prior);
    const folder=pages(b), permissions=statSync(folder).mode;
    const current=ticket(await state());
    assert(current.ticket);
    try {
      chmodSync(folder,0o500);
      assert((await send({fixture:'reportStroke'})).ok);
      const unsaved=await state();
      assert(unsaved.failed && unsaved.dirty && unsaved.exportTicket==='');
      await reject(current);
      await counts(0,0,0);
    } finally { chmodSync(folder,permissions); }
    assert.deepEqual(frozen(),prior);
    assert.equal(hash(destination),savedCopy);
    console.log('PASS unreported ink and refused page save block Export, prior disk and copy untouched');
  } else if(mode==='export-edit') {
    const old=ticket(first), values=[b.mark.value,0x202120];
    assert((await send({fixture:'stroke',value:values[1],x:98,y:93,width:53})).ok);
    const newer=await expect(b,values);
    assert(newer.canUndo && newer.revision!==first.revision);
    await reject(old);
    await reject({...ticket(newer),revision:first.revision});
    await get('undo').click();
    assert((await expect(b)).canRedo);
    await get('redo').click();
    assert((await expect(b,values)).canUndo);
    await counts(0,0,0);
    const exceptActive=m=>Object.fromEntries(Object.entries(m).filter(([path])=>path!==archive(b)));
    assert.deepEqual(exceptActive(inkFiles()),exceptActive(originals));
    assert.notEqual(hash(archive(b)),originals[archive(b)]);
    assert.equal(hash(destination),savedCopy);
    writeFileSync(record,JSON.stringify({books,originals:inkFiles()}));
    console.log('PASS same writer re-edits, stale revision rejected, Undo and Redo leave only the target archive changed');
  } else {
    assert.equal(mode,'export-reopen');
    await expect(b,[b.mark.value,0x202120]);
    assert.deepEqual(frozen(),prior);
    assert.equal(hash(destination),savedCopy);
    await counts(0,0,0);
    console.log('PASS cold reopen restored both editable marks and kept the earlier copy immutable');
  }
}
