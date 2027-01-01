// Primary Exact entry and Swift writer. Linux supplies mark rectangles,
// a paper canvas, the PDF drawing surface and a disposable Files destination.
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {chmodSync,existsSync, readFileSync, renameSync, statSync, writeFileSync} from 'node:fs';
import {join} from 'node:path';

const sheets=[
  {style:'ruled',value:0x1e52ad,x:65,y:59,width:42},
  {style:'grid',value:0xb12828,x:244,y:227,width:81},
  {style:'blank',value:0x15834e,x:377,y:342,width:58}
];
const hash=file=>createHash('sha256').update(readFileSync(file)).digest('hex');
const packet=s=>({op:'exportPDF',ticket:s.notebookTicket,book:s.book,visit:s.visit,
  page:s.active,source:s.active,revision:s.revision,folder:''});
const identity=s=>[s.book,s.visit,s.active,s.pages.map(p=>p.id),s.revision,s.paperStyle,
  s.visibleStrokeCount,s.canUndo,s.canRedo,s.dirty,s.failed];

export async function exercise(mode,{page,get,send,state,mounted,shelf,requests,inventory,out}) {
  const record=join(out,'writable.json'), destination=join(out,'Files','Annotated.pdf');
  const selected=join(out,'writable-selected.pdf'), full=join(out,'writable-full.pdf');
  const layout=join(out,'store','folio-library-layout.plist');
  const files=()=>({...inventory(),...(existsSync(layout)?{[layout]:hash(layout)}:{})});
  const frozen=()=>Object.entries(files()).sort().map(([path,digest])=>{
    const s=statSync(path,{bigint:true});
    return [path,digest,s.ino,s.mtimeNs];
  });
  const events=()=>send({fixture:'exportEvents'});
  const counts=async (renders,offers,copies)=>assert.deepEqual(await events(),{renders,offers,copies,clean:true});
  const reject=async request=>{
    const seen=await events(), before=frozen();
    assert.equal((await send(request)).ok,false);
    assert.deepEqual(await events(),seen);
    assert.deepEqual(frozen(),before);
  };
  const open=async()=>{
    await get('pages').click();
    await get('page-list').waitFor();
  };
  const ready=()=>page.waitForFunction(()=>document.querySelector('[data-testid="export-notebook-pdf"]:enabled'));
  const displayed=async (index,expectedID)=>{
    // A clean mount can still belong to the source until the visit changes.
    await get('page-list').waitFor({state:'detached'});
    const live=await mounted(), {style,value,x,y,width}=sheets[index];
    assert.equal(live.active,expectedID);
    assert(!live.fixedPages && !live.failed && live.paperStyle===style && live.visibleStrokeCount===1);
    assert.deepEqual(await send({fixture:'inspect'}),{drawing:[value],input:true});
    await page.waitForFunction(({style,value,x,y})=>{
      const el=document.querySelector('folio-ink'), c=el?.shadowRoot?.querySelector('canvas');
      if(!c || c.dataset.style!==style || c.width!==el.clientWidth || c.height!==el.clientHeight) return false;
      const [r,g,b,a]=c.getContext('2d').getImageData(x+2,y+1,1,1).data;
      return a===255 && ((r<<16)|(g<<8)|b)===value;
    },{style,value,x,y});
    const size=await get('folio-ink').evaluate(el=>[el.clientWidth,el.clientHeight]);
    assert(size[0]===1024 && size[0]>size[1] && size[1]>350);
    assert.deepEqual((await send({fixture:'paperFrame'})).ink,[[value,x,y,width,4]]);
    return size;
  };
  const first=await mounted();
  if(mode==='writable-seed') {
    await shelf();
    await get('notebook-action').click();
    await get('notebook-name').fill('Field sketches');
    await get('notebook-save').click();
    const opened = await mounted();
    await shelf();
    const book=(await state()).shelf.items.find(i=>i.title==='Field sketches').id;
    assert.notEqual(book,first.book);
    assert.equal(opened.book,book);
    await get('library-open-'+book).click();
    const ids=[];
    for(const [i,{style,...mark}] of sheets.entries()) {
      if(i) assert((await send({fixture:'gesture',mode:'left'})).ok);
      const live=await mounted();
      assert.equal(live.book,book);
      ids.push(live.active);
      assert.deepEqual(live.pages.map(p=>p.id),ids);
      assert.equal(live.paperStyle,'blank');
      assert((await send({fixture:'stroke',...mark})).ok);
      assert((await mounted()).canUndo);
      if(style!=='blank') {
        await open();
        await get('paper-open').click();
        await get('paper-'+style).click();
        await get('paper-open').waitFor();
        await get('pages').click();
      }
      await displayed(i,ids[i]);
    }
    assert.equal(new Set(ids).size,3);
    await open();
    await get('open-page-'+ids[1]).click();
    const size=await displayed(1,ids[1]);
    const middle=await state();
    assert.equal(middle.active,ids[1]);
    await counts(0,0,0);
    writeFileSync(record,JSON.stringify({book,ids,size,visit:middle.visit,revision:middle.revision,files:files()}),{flag:'wx'});
    console.log('PASS created writable book, three saved distinct marks on ruled/grid/blank, Page 2 active',size);
    return;
  }

  const saved=JSON.parse(readFileSync(record)), {book,ids,size}=saved;
  assert.deepEqual([first.book,first.active,first.pages.map(p=>p.id),first.revision],[book,ids[1],ids,saved.revision]);
  assert.notEqual(first.visit,saved.visit);
  assert.deepEqual(await displayed(1,ids[1]),size);
  assert.deepEqual(files(),saved.files);
  const untouched=frozen();
  const stable=async()=>{
    assert.deepEqual(identity(await mounted()),identity(first));
    assert.deepEqual(frozen(),untouched);
  };
  if(mode==='writable-reopen') {
    for(const key of ['selected','full']) {
      assert.equal(hash(join(out,'writable-'+key+'.pdf')),saved[key].hash);
      await reject(saved[key].packet);
    }
    await stable();
    for(const i of [0,2,1]) {
      await open();
      await get('open-page-'+ids[i]).click();
      assert.deepEqual(await displayed(i,ids[i]),size);
      assert.equal((await state()).active,ids[i]);
    }
    assert.deepEqual(files(),saved.files);
    await counts(0,0,0);
    console.log('PASS cold reopen, old tickets rejected, both copies unchanged, three saved styles and editable drawings restored');
    return;
  }
  await open();
  await ready();
  if(mode==='writable-unsaved') {
    const held=packet(await state());
    assert(held.ticket);
    assert((await send({fixture:'unreported'})).ok);
    await reject(held);
    const current=packet(await state());
    assert(current.ticket && current.ticket!==held.ticket);
    const folder=join(out,'store','folio-notebooks',book,'folio-pages');
    const permissions=statSync(folder).mode;
    try {
      chmodSync(folder,0o500);
      assert((await send({fixture:'reportStroke'})).ok);
      const dirty=await state();
      assert(dirty.failed && dirty.dirty && dirty.notebookTicket==='');
      await reject(current);
      await counts(0,0,0);
    } finally { chmodSync(folder,permissions); }
    assert.deepEqual(frozen(),untouched);
    for(const key of ['selected','full']) assert.equal(hash(join(out,'writable-'+key+'.pdf')),saved[key].hash);
    console.log('PASS unreported canvas and refused page save prevent export, no staging or file changes');
    return;
  }
  const invoke=async (button,expected,notice)=>{
    const start=requests.length;
    await get(button).click();
    await page.waitForFunction(text=>document.querySelector('[data-testid="export-notice"]')?.innerText.startsWith(text),notice);
    await ready();
    assert.deepEqual(requests.slice(start).filter(x=>x.op==='exportPDF'),[expected]);
    assert.notEqual((await state()).notebookTicket,expected.ticket);
    await reject(expected);
    await stable();
  };
  const save=(key,path,request)=>{
    assert(!existsSync(path));
    renameSync(destination,path);
    saved[key]={packet:request,hash:hash(path)};
    writeFileSync(record,JSON.stringify(saved));
  };
  if(mode==='writable-selected') {
    const begin=async()=>{
      await get('notebook-pdf-select').click();
      await get('notebook-pdf-cancel').waitFor();
      assert(await get('notebook-pdf-export-selected').isDisabled());
      const live=await state();
      assert(live.pdfChoosing && live.notebookTicket && !live.pageSelecting);
      assert.deepEqual(live.pdfSelection,[]);
      return packet(live);
    };
    const toggle=async index=>{
      const id='notebook-pdf-toggle-'+ids[index];
      await get(id).click();
      await page.waitForFunction(id=>document.querySelector('[data-testid="'+id+'"]')?.getAttribute('aria-pressed')==='true',id);
    };
    const canceled=await begin();
    await toggle(1);
    await get('notebook-pdf-cancel').click();
    await ready();
    await reject({...canceled,pageIDs:ids[1]});
    await counts(0,0,0);
    const current=await begin();
    assert.notEqual(current.ticket,canceled.ticket);
    await reject({op:'selectPDF',action:'cancel',ticket:canceled.ticket,id:''});
    await toggle(2);
    await toggle(0);
    const subset=[ids[0],ids[2]];
    assert.deepEqual((await state()).pdfSelection,subset);
    const request={...current,pageIDs:subset.join(',')};
    await page.screenshot({path:join(out,'writable-selected.png')});
    await invoke('notebook-pdf-export-selected',request,'PDF copy saved.');
    await counts(1,1,1);
    save('selected',selected,request);
    console.log('PASS canceled selection, stale callback, reverse picks exported 1+3 with 2 active, replay rejected and inputs untouched');
  } else {
    assert.equal(mode,'writable-full');
    assert.equal(hash(selected),saved.selected.hash);
    await reject(saved.selected.packet);
    const whole=async notice=>{
      const request=packet(await state());
      assert(request.ticket);
      await invoke('export-notebook-pdf',request,notice);
      return request;
    };
    assert((await send({fixture:'cancelPicker'})).ok);
    await whole('Export canceled.');
    assert(!existsSync(destination));
    await counts(1,1,0);
    const request=await whole('PDF copy saved.'), copy=hash(destination);
    await counts(2,2,1);
    await whole('Couldn’t export');
    await counts(3,3,1);
    assert.equal(hash(destination),copy);
    assert.equal(hash(selected),saved.selected.hash);
    save('full',full,request);
    console.log('PASS Files cancel, whole export, destination collision refused, copies and writer inputs intact');
  }
}
