// Primary Exact controls with a disposable Linux picker, PDF renderer and numeric ink.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {chmodSync,statSync,existsSync,readFileSync,renameSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {currentThumbnails} from '../../../Thumbnails/Tests/primary.mjs';

const hash=file=>createHash('sha256').update(readFileSync(file)).digest('hex');
const order=s=>s.pages.map(p=>p.id);
const left={value:0x1e52ad,x:65,y:59,width:42}, right={value:0x15834e,x:377,y:342,width:58};
const red={value:0xb12828,x:244,y:227,width:81}, extra={value:0x53248c,x:85,y:180,width:53};
const gold={value:0xbf7104,x:90,y:204,width:62};

export async function exercise(mode,{page,get,send,state,mounted,shelf,requests,inventory,out}) {
  const root=join(out,'store'), provider=join(root,'Lecture.pdf'), record=join(out,'mixed.json');
  const sourceA=join(out,'mixed-A.pdf'), sourceB=join(out,'mixed-B.pdf');
  const save=data=>writeFileSync(record,JSON.stringify(data));
  const archives=()=>Object.fromEntries(Object.entries(inventory()).filter(([file])=>
    file!==provider && /\.(folio-page|v1|pdf)$/.test(file)));
  const intact=before=>{
    const now=archives();
    for(const [file,digest] of Object.entries(before)) assert.equal(now[file],digest,file);
  };
  const open=async()=>{
    await get('pages').click();
    await get('page-list').waitFor();
  };
  const closed=async()=>{
    await get('page-list').waitFor({state:'detached'});
    return mounted();
  };
  const jump=async id=>{
    await open();
    await get('open-page-'+id).click();
    const live=await closed();
    assert.equal(live.active,id);
    return live;
  };
  const inspect=async (...marks)=>assert.deepEqual(await send({fixture:'inspect'}),
    {drawing:marks.map(m=>m.value),input:true});
  const draw=async mark=>{
    assert((await send({fixture:'stroke',...mark})).ok);
    assert((await mounted()).canUndo);
  };
  const paper=async()=>{
    await page.waitForFunction(()=>{
      const el=document.querySelector('folio-ink'), c=el?.shadowRoot?.querySelector('canvas');
      return c?.dataset.style==='grid' && c.dataset.ink==='1' && c.width===el.clientWidth && c.height===el.clientHeight;
    });
    return get('folio-ink').evaluate(el=>[el.clientWidth,el.clientHeight]);
  };
  const reject=async packet=>{
    const before=inventory();
    assert.equal((await send(packet)).ok,false);
    assert.deepEqual(inventory(),before);
  };
  const first=await mounted();
  if(mode==='mixed-seed') {
    await open();
    assert.equal(await get('insert-pdf').count(),0);
    await get('pages').click();
    await shelf();
    await get('notebook-action').click();
    await get('notebook-name').fill('Lecture margins');
    await get('notebook-save').click();
    const opened = await mounted();
    await shelf();
    const book=(await state()).shelf.items.find(i=>i.title==='Lecture margins').id;
    assert.equal(opened.book,book);
    await get('library-open-'+book).click();
    const a=await mounted();
    assert.equal(a.book,book);
    await draw(left);
    await open();
    await get('paper-open').click();
    await get('paper-grid').click();
    await get('paper-open').waitFor();
    await get('pages').click();
    await closed();
    assert((await send({fixture:'gesture',mode:'left'})).ok);
    const b=await mounted();
    assert.deepEqual(order(b),[a.active,b.active]);
    await draw(right);
    await inspect(right);
    const active=await jump(a.active);
    await inspect(left);
    save({book,ids:order(active),visit:active.visit,size:await paper(),files:archives(),origin:hash(provider)});
    console.log('PASS new Library book, marked grid and blank sheets, first active');
    return;
  }
  const data=JSON.parse(readFileSync(record)), {book,ids}=data;
  assert.equal(first.book,book);
  assert.equal(first.active,ids[0]);
  assert.deepEqual(order(first),ids);
  assert.notEqual(first.visit,data.visit);
  assert.deepEqual(archives(),data.files);
  await inspect(left);
  assert.deepEqual(await paper(),data.size);
  const finish=async expected=>{
    const s=await mounted();
    assert.equal(s.book,book);
    assert.equal(s.active,ids[0]);
    assert.deepEqual(order(s),expected);
    assert.equal(new Set(expected).size,expected.length);
    await inspect(left);
    intact(data.files);
    save({...data,ids:expected,visit:s.visit,files:archives()});
  };
  const pdf=async (id,...marks)=>{
    const s=await jump(id);
    assert(!s.fixedPages && s.pdfSheet && !s.paperTicket);
    const layer=await send({fixture:'render'});
    assert(layer.visible && !layer.failed && layer.center);
    await inspect(...marks);
  };
  if(mode==='mixed-sheet-export') {
    const [grid,sheet]=ids;
    await pdf(sheet);
    const before=inventory();
    await open();
    await currentThumbnails(page,state,ids.length);
    const live=await state();
    assert(live.pdfSheet && live.active===sheet && live.notebookTicket);
    await get('notebook-pdf-select').click();
    await get('notebook-pdf-cancel').waitFor();
    await currentThumbnails(page,state,ids.length);
    for(const id of [sheet,grid]) {
      await get('notebook-pdf-toggle-'+id).click();
      await page.waitForFunction(id=>document.querySelector('[data-testid="notebook-pdf-toggle-'+id+'"]')?.getAttribute('aria-pressed')==='true',id);
    }
    const chosen=await state();
    assert.equal(chosen.notebookTicket,live.notebookTicket);
    assert.deepEqual(chosen.pdfSelection,[grid,sheet]);
    await get('notebook-pdf-export-selected').click();
    await page.waitForFunction(()=>document.querySelector('[data-testid="export-notice"]')?.innerText==='PDF copy saved.');
    const calls=requests.filter(r=>r.op==='exportPDF');
    assert.equal(calls.length,1);
    assert.equal(calls[0].pageIDs,[grid,sheet].join(','));
    await reject(calls[0]);
    assert.deepEqual(await send({fixture:'exportEvents'}),{renders:1,offers:1,copies:1,clean:true});
    renameSync(join(out,'Files','Annotated.pdf'),join(out,'mixed-sheet.pdf'));
    assert.deepEqual(inventory(),before);
    await get('open-page-'+grid).click();
    await closed();
    await finish(ids);
    console.log('PASS selected export from inserted sheet, same ticket, ordered pages, replay refused, archives unchanged');
    return;
  }
  if(mode==='mixed-unsaved') {
    await open();
    await get('insert-pdf').waitFor();
    const live=await state(), before=inventory();
    const held={op:'insertPDF',ticket:live.insertTicket,book,visit:live.visit,page:ids[0],revision:live.revision,action:'begin'};
    assert(held.ticket);
    assert((await send({fixture:'unreported'})).ok);
    await reject(held);
    const folder=join(root,'folio-notebooks',book,'folio-pages');
    const permissions=statSync(folder).mode;
    try {
      chmodSync(folder,0o500);
      assert((await send({fixture:'reportStroke'})).ok);
      const dirty=await state();
      assert(dirty.failed && dirty.dirty && !dirty.insertTicket);
      await reject(held);
      assert.deepEqual(order(dirty),ids);
      assert.deepEqual(inventory(),before);
    } finally { chmodSync(folder,permissions); }
    console.log('PASS unreported ink and failed save refuse insertion without touching the store');
    return;
  }
  if(mode==='mixed-after' || mode==='mixed-end') {
    const after=mode==='mixed-after';
    assert.equal(hash(provider),data.origin);
    await open();
    const begin=async()=>{
      await get('insert-pdf').click();
      await get('insert-after').waitFor();
      await get('insert-end').waitFor();
      assert.equal((await state()).insertTitle,'Lecture margins');
      assert((await get('insert-after').innerText()).includes(first.pages[0].title));
    };
    const offer=async (id,notice)=>{
      await begin();
      const start=requests.length;
      await get(id).click();
      await page.waitForFunction(text=>document.querySelector('[data-testid="insert-notice"]')?.innerText.includes(text),notice);
      const calls=requests.slice(start).filter(r=>r.op==='insertPDF');
      assert.equal(calls.length,1);
      assert.deepEqual(calls[0],{op:'insertPDF',action:id==='insert-after'?'after':'end',
        ticket:calls[0].ticket,book,visit:first.visit,page:ids[0],revision:first.revision});
      assert(calls[0].ticket);
      return calls[0];
    };
    if(after) {
      const before=inventory();
      await begin();
      const prompt=await state();
      assert(prompt.inserting && prompt.insertTicket);
      const request={op:'insertPDF',action:'after',ticket:prompt.insertTicket,
        book,visit:first.visit,page:ids[0],revision:first.revision};
      await reject({...request,book:ids[1]});
      await reject({...request,visit:data.visit});
      await reject({...request,page:ids[1]});
      await reject({...request,revision:'999'});
      await reject({...request,action:'overwrite'});
      await get('insert-cancel').click();
      await reject(request);
      await get('insert-pdf').waitFor();
      assert.deepEqual(inventory(),before);
      const cancel=join(root,'cancel');
      writeFileSync(cancel,'',{flag:'wx'});
      const held=await offer('insert-after','Insertion canceled.');
      renameSync(cancel,join(out,'mixed-cancel'));
      await reject(held);
      assert.deepEqual(inventory(),before);
      const retired=join(root,'replace-origin');
      writeFileSync(retired,'',{flag:'wx'});
      const revoked=await offer('insert-after','Couldn’t insert PDF.');
      renameSync(retired,join(out,'retired'));
      await reject(revoked);
      assert.deepEqual(inventory(),before);
      renameSync(provider,sourceA);
      try {
        writeFileSync(provider,'',{flag:'wx'});
        await offer('insert-after','Couldn’t insert PDF.');
      } finally {
        renameSync(provider,join(out,'mixed-invalid'));
        renameSync(sourceA,provider);
      }
      assert.deepEqual(inventory(),before);
      assert.deepEqual(order(await mounted()),ids);
    } else {
      await reject(data.held);
      renameSync(provider,sourceA);
      execFileSync('python3',['-B','-c',
        'import sys; from pathlib import Path; sys.path.insert(0,"PDF/Tests"); from fixture import lecture; lecture(Path(sys.argv[1]),"Second lecture")',provider]);
      data.second=hash(provider);
      assert.notEqual(data.second,data.origin);
    }
    data.held=await offer(after?'insert-after':'insert-end','PDF inserted.');
    const live=await closed(), next=order(live);
    assert.notEqual(live.visit,first.visit);
    assert.equal(live.revision,first.revision);
    assert.equal(next.length,ids.length+2);
    assert.deepEqual(after?[next[0],next[3]]:next.slice(0,-2),ids);
    assert.equal(hash(provider),after?data.origin:data.second);
    if(!after) {
      renameSync(provider,sourceB);
      renameSync(sourceA,provider);
    }
    await reject(data.held);
    const sources=Object.entries(archives()).filter(([file])=>file.endsWith('/source.pdf')).map(([,digest])=>digest);
    assert.deepEqual(sources.sort(),(after?[data.origin]:[data.origin,data.second]).sort());
    await finish(next);
    console.log('PASS',mode,'two contiguous sheets, retained active and original bytes, replay rejected');
    return;
  }
  assert.equal(hash(provider),data.origin);
  assert.equal(hash(sourceB),data.second);
  if(mode==='mixed-ink') {
    const [l,a,b,r,c,d]=ids;
    await pdf(b);
    await draw(red);
    await inspect(red);
    await pdf(c);
    await draw(gold);
    await inspect(gold);
    await jump(l);
    // Only these two initially empty overlays may have changed.
    const current=archives();
    for(const [file,digest] of Object.entries(data.files))
      assert.equal(current[file]!==digest,[b,c].some(id=>file.endsWith('/'+id+'.folio-page')),file);
    data.files=current;
    await finish(ids);
    console.log('PASS independent editable marks on two source documents, unchanged neighbors');
    return;
  }
  if(mode==='mixed-organize' || mode==='mixed-move') {
    const select=async id=>{
      await open();
      await get('pages-select').click();
      await get('pages-cancel').waitFor();
      await get('open-page-'+id).click();
      await page.waitForFunction(id=>document.querySelector('[data-testid="open-page-'+id+'"]')?.getAttribute('aria-pressed')==='true',id);
    };
    if(mode==='mixed-organize') {
      const [l,a,b,r,c,d]=ids;
      await select(b);
      await get('pages-duplicate').click();
      const copy=order(await closed()), x=copy[3];
      assert.deepEqual(copy,[l,a,b,x,r,c,d]);
      assert(!ids.includes(x));
      await finish(copy);
      console.log('PASS duplicated rotated source sheet and retained original order');
      return;
    }
    const [l,a,b,x,r,c,d]=ids;
    await pdf(x,red);
    await draw(extra);
    await inspect(red,extra);
    const edited=archives();
    const changed=Object.keys(data.files).filter(file=>data.files[file]!==edited[file]);
    assert.deepEqual(changed,[join(root,'folio-notebooks',book,'folio-pages',x+'.folio-page')]);
    data.files=edited;
    await pdf(b,red);
    await jump(l);
    await select(x);
    await get('pages-move').click();
    await get('pages-move-end').waitFor();
    await get('open-page-'+a).click();
    await closed();
    await finish([l,x,a,b,r,c,d]);
    console.log('PASS two PDF overlays, rotated duplicate independently edited and moved before original run');
    return;
  }
  const [l,x,a,b,r,c,d]=ids;
  if(mode==='mixed-export') {
    const before=inventory();
    await open();
    await currentThumbnails(page,state,7);
    await page.screenshot({path:join(out,'mixed-organizer.png')});
    const ready=()=>page.waitForFunction(()=>document.querySelector('[data-testid="export-notebook-pdf"]:enabled'));
    await ready();
    await get('notebook-pdf-select').click();
    // Entering selection replaces the browsing cards. The first paint can
    // still be followed by a pending writer refresh that disables the buttons.
    await get('notebook-pdf-cancel').waitFor();
    await currentThumbnails(page,state,7);
    const chooser=await state();
    assert(chooser.pdfChoosing && chooser.notebookTicket);
    assert.deepEqual(chooser.pdfSelection,[]);
    const subset=[x,r,c];
    for(const id of [...subset].reverse()) {
      const start=requests.length;
      await get('notebook-pdf-toggle-'+id).click();
      await page.waitForFunction(id=>document.querySelector('[data-testid="notebook-pdf-toggle-'+id+'"]')?.getAttribute('aria-pressed')==='true',id);
      assert.deepEqual(requests.slice(start).filter(r=>r.op==='selectPDF'),
        [{op:'selectPDF',action:'select',ticket:chooser.notebookTicket,id}]);
    }
    assert.deepEqual((await state()).pdfSelection,subset);
    for(const [key,button] of [['selected','notebook-pdf-export-selected'],['full','export-notebook-pdf']]) {
      const start=requests.length;
      await get(button).click();
      await page.waitForFunction(()=>document.querySelector('[data-testid="export-notice"]')?.innerText==='PDF copy saved.');
      await ready();
      const calls=requests.slice(start).filter(r=>r.op==='exportPDF');
      assert.equal(calls.length,1);
      assert.equal(calls[0].pageIDs,key==='selected'?subset.join(','):undefined);
      await reject(calls[0]);
      const target=join(out,'mixed-'+key+'.pdf');
      assert(!existsSync(target));
      renameSync(join(out,'Files','Annotated.pdf'),target);
      data[key]=hash(target);
      assert.deepEqual(inventory(),before);
    }
    assert.deepEqual(await send({fixture:'exportEvents'}),{renders:2,offers:2,copies:2,clean:true});
    await finish(ids);
    console.log('PASS seven thumbnails, selected and full mixed copies, no storage changes');
    return;
  }
  assert(['mixed-reopen','mixed-neighbors'].includes(mode));
  for(const key of ['selected','full']) assert.equal(hash(join(out,'mixed-'+key+'.pdf')),data[key]);
  await reject(data.held);
  if(mode==='mixed-reopen') {
    await pdf(x,red,extra);
    await pdf(a);
    await pdf(b,red);
    await jump(l);
    await finish(ids);
    console.log('PASS cold reopened source and duplicate have independent marks');
    return;
  }
  await jump(r);
  await inspect(right);
  await pdf(c,gold);
  await pdf(d);
  await jump(l);
  await finish(ids);
  console.log('PASS cold reopen, both source runs and duplicate independently readable, stored overlays unchanged');
}
