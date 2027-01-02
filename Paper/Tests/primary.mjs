// Primary Exact entry. The Linux display consumes production Swift drawing
// commands and synthetic ink rectangles. No app controls are test replacements.
import assert from 'node:assert/strict';
import {currentThumbnails,readThumbnail} from '../../Thumbnails/Tests/primary.mjs';
import {join} from 'node:path';
import {chmodSync, readFileSync, statSync, writeFileSync} from 'node:fs';

export async function exercise(mode, host) {
  if(mode==="paper-lasso-ready")return (await import("./lasso-ready.mjs")).check(host);
  if(mode.startsWith("paper-fit-"))return (await import("./fit.mjs")).fit(mode,host);
  if(mode.startsWith("paper-paste-"))return (await import("./paste.mjs")).paste(mode,host);
  if(mode.startsWith('paper-drag-'))return (await import('./drag.mjs')).drag(mode,host);
  const {page,get,send,state,mounted,shelf,requests,inventory,out}=host;
  const record=join(out,'paper.json'), root=join(out,'store');
  const paper=id=>join(root,'folio-paper-'+id+'.v1');
  const without=(file)=>Object.fromEntries(Object.entries(inventory()).filter(([p])=>p!==file));
  const originals=()=>Object.fromEntries(Object.entries(inventory()).filter(([p])=>
    p.endsWith('.folio-page') || p.endsWith('.v1') || p.endsWith('/source.pdf') || p.endsWith('/source.plist')));
  const shot=name=>page.screenshot({path:join(out,'paper-'+name+'.png')});
  const frame=(extra={})=>send({fixture:'paperFrame',...extra});
  const paint=(style,ink,scale=1)=>get('folio-ink').locator(
    'canvas[data-style="'+style+'"][data-scale="'+scale+'"][data-ink="'+ink+'"]');
  const sample=(el,x,y)=>el.evaluate((c,[x,y])=>[...c.getContext('2d').getImageData(x,y,1,1).data],[x,y]);
  const refresh=()=>page.evaluate(()=>window.dispatchEvent(new Event('fixture-writing')));
  const blue=0x1e52ad, red=0xb12828;
  const packet=action=>requests.findLast(r=>r.op==='paper' && r.action===action);
  const refused=async command=>{
    const files=inventory();
    assert.equal((await send(command)).ok,false,'Accepted a stale paper action');
    assert.deepEqual(inventory(),files,'Refused change modified storage');
  };
  const open=async ()=>{
    await get('pages').click();
    await get('page-list').waitFor();
  };
  const begin=async style=>{
    await get('paper-open').click();
    await get('paper-picker').waitFor();
    assert.equal(await get('paper-'+style).getAttribute('aria-pressed'),'true');
    assert.equal(await get('pages').isDisabled(),true);
    assert.equal(await get('return-library').isDisabled(),true);
    const s=await state();
    assert(s.paperChoosing && s.paperTicket && packet('begin').ticket!==s.paperTicket);
    return {...packet('begin'),ticket:s.paperTicket,action:'dot'};
  };
  const choose=async (from,to)=>{
    const before=await mounted(), path=paper(before.active), prior=without(path);
    const current=await begin(from);
    await get('paper-'+to).click();
    await get('paper-open').waitFor();
    assert.equal((await get('paper-name').innerText()).toLowerCase(),to);
    const after=await mounted();
    assert.deepEqual(packet(to),{...current,action:to});
    assert(!after.paperChoosing && after.paperStyle===to);
    for(const field of ['book','active','revision','visit','visibleStrokeCount','canUndo','canRedo'])
      assert.equal(after[field],before[field],field+' changed');
    assert.deepEqual(without(path),prior,'Template modified the index, archive or neighbor');
    assert.equal(readFileSync(path,'utf8'),'FolioPaper/1 '+before.book+' '+before.active+' '+to+'\n');
    return after;
  };
  const first=await mounted();
  if(mode==='paper') {
    assert(!first.fixedPages && first.pages.length===1);
    await open();
    await shot('opened');
    assert.equal(await get('paper-open').count(),1,'Pages has no paper picker on an ordinary page');
    assert.equal(first.paperStyle,'blank');
    assert(!inventory()[paper(first.active)]);
    const pristine=inventory(), old=await begin('blank');
    for(const key of ['blank','ruled','grid','dot','cancel']) {
      const box=await get('paper-'+key).boundingBox();
      assert(box && box.width>=44 && box.height>=44);
    }
    await shot('picker');
    await get('paper-cancel').click();
    await get('paper-open').waitFor();
    await refused(old);
    await begin('blank');
    await refused(old); // Same book, page, visit and revision, newer opening.
    await get('paper-cancel').click();
    await get('paper-open').waitFor();
    assert.deepEqual(inventory(),pristine,'Cancel created a paper record');
    console.log('PASS default blank, one-use picker and delayed canceled choice rejected after reopening');
    await get('pages').click();
    assert((await send({fixture:'stroke',value:blue,x:112,y:110,width:112})).ok);
    const ink=await mounted();
    assert(ink.canUndo && ink.visibleStrokeCount===1);
    await open();
    let last='blank';
    for(const [style,pattern] of [
      ['ruled',[true,false,true]],['grid',[true,true,true]],['dot',[false,false,true]],
      ['blank',[false,false,false]],['grid',[true,true,true]]
    ]) {
      await choose(last,style);
      await refused(packet(style));
      const c=paint(style,1);
      await c.waitFor();
      const pixels=await Promise.all([[12,28],[28,12],[28,28]].map(async ([x,y])=>(await sample(c,x,y))[3]>0));
      assert.deepEqual(pixels,pattern,style+' rule, column and intersection');
      assert.deepEqual(await sample(c,120,112),[30,82,173,255],'Missing foreground stroke');
      assert.deepEqual((await frame()).ink,[[blue,112,110,112,4]]);
      const box=await c.boundingBox();
      const shotBytes=await shot(style);
      // Also sample the composited app. A hidden or covered sheet must fail.
      const displayed=await page.evaluate(async ({png,box})=>{
        const img=new Image();
        img.src='data:image/png;base64,'+png;
        await img.decode();
        const view=document.createElement('canvas');
        view.width=img.width;
        view.height=img.height;
        const ctx=view.getContext('2d');
        ctx.drawImage(img,0,0);
        const at=(x,y)=>[...ctx.getImageData(Math.round(box.x)+x,Math.round(box.y)+y,1,1).data];
        const base=at(12,12)[0];
        return {ink:at(120,112),mask:[[12,28],[28,12],[28,28]].map(([x,y])=>at(x,y)[0]<base-3)};
      },{png:shotBytes.toString('base64'),box});
      assert.deepEqual(displayed,{ink:[30,82,173,255],mask:pattern},'Covered or missing '+style+' surface');
      last=style;
    }
    console.log('PASS primary four paper patterns, visible pixel classes, one sidecar, no ink/history drift or replay');
    await get('pages').click();
    await get('page-list').waitFor({state:'detached'});
    const saved=inventory();
    await frame({scale:2,x:24,y:32});
    await refresh();
    const zoomed=paint('grid',1,2);
    await zoomed.waitFor();
    for(const [width,height] of [[1024,768],[768,1024]]) {
      await page.setViewportSize({width,height});
      await page.waitForFunction(w=>document.querySelector('folio-ink')?.shadowRoot?.querySelector('canvas')?.width===w,width);
      const f=await frame();
      assert.deepEqual(f.ink,[[blue,200,188,224,8]]);
      assert(f.lines.some(([x,,u])=>x===200 && u===200) && f.lines.some(([,y,,v])=>y===192 && v===192),
        'Grid no longer intersects the same document point as the stroke');
      assert.deepEqual(await sample(zoomed,210,192),[30,82,173,255]);
      assert((await sample(zoomed,160,192))[3]>0);
      assert((await sample(zoomed,200,160))[3]>0);
      await shot('zoom-'+width);
    }
    assert.deepEqual(inventory(),saved);
    console.log('PASS grid intersection tracks ink after 2x zoom, pan and landscape to portrait resize with no writes');
    await frame({scale:1,x:0,y:0});
    await refresh();
    await paint('grid',1).waitFor();
    writeFileSync(join(out,'initial.json'),JSON.stringify({book:first.book,one:first.active,old:packet('grid'),
      visit:first.visit,originals:originals()}),{flag:'wx'});
  } else if(mode==='paper-next') {
    const initial=JSON.parse(readFileSync(join(out,'initial.json')));
    assert(first.book===initial.book && first.active===initial.one && first.visit!==initial.visit);
    assert.equal(first.paperStyle,'grid');
    assert.deepEqual(originals(),initial.originals);
    await paint('grid',1).waitFor();
    await open();
    const held=await begin('grid'), pristine=inventory();
    assert((await send({fixture:'holdTurn'})).ok);
    await refused(held);
    assert((await send({fixture:'releaseTurn',cancel:true})).ok);
    assert.equal((await state()).paperTicket,held.ticket);
    assert.deepEqual(inventory(),pristine);
    assert((await send({fixture:'gesture',mode:'left'})).ok);
    const next=await mounted();
    assert(next.book===first.book && next.active!==first.active && next.pages.length===2);
    assert(!next.paperChoosing && next.paperStyle==='blank');
    await refused(held); // A fresh swipe retired the open sheet.
    console.log('PASS held swipe refused choice, canceled turn kept the page, real turn retired the picker');
    assert((await send({fixture:'stroke',value:red,x:456,y:368,width:126})).ok);
    await mounted();
    await open();
    await refused({...initial.old,action:'blank'});
    const second=await choose('blank','dot');
    await paint('dot',1).waitFor();
    const files=originals();
    for(const [p,hash] of Object.entries(initial.originals)) assert.equal(files[p],hash);
    assert.equal(Object.keys(files).length,4);
    writeFileSync(record,JSON.stringify({book:first.book,one:first.active,two:second.active,
      visit:second.visit,old:packet('dot'),originals:files}),{flag:'wx'});
    console.log('PASS cold grid, new page starts blank, distinct dot and red page saved, first-page action refused');
  } else if(mode==='paper-cold') {
    const hold=JSON.parse(readFileSync(record));
    assert.equal(first.book,hold.book);
    assert.equal(first.active,hold.two);
    assert.notEqual(first.visit,hold.visit);
    assert.equal(first.paperStyle,'dot');
    assert.deepEqual(originals(),hold.originals);
    await page.emulateMedia({colorScheme:'dark'});
    await page.setViewportSize({width:768,height:1024});
    await paint('dot',1).waitFor();
    await open();
    await currentThumbnails(page,state,2);
    for(const [id,color] of [[hold.one,blue],[hold.two,red]]) {
      const {colors}=await readThumbnail(get('open-page-'+id).locator('folio-thumbnail img'));
      assert.deepEqual(colors.map(s=>Number(s.split(' ')[0])),[color],'Missing or wrong committed mark after reopening');
    }
    await shot('cold');
    const fresh=await begin('dot');
    await shot('dark');
    await refused({...hold.old,action:'blank'});
    for(const wrong of [{visit:hold.visit},{book:crypto.randomUUID()},{source:hold.one},
      {page:hold.one,source:hold.one},{revision:'9999'},{ticket:hold.old.ticket},{action:'lined'}]) {
      await refused({...fresh,action:'blank',...wrong});
    }
    assert.equal((await state()).paperTicket,fresh.ticket);
    await get('paper-dot').click(); // Same style after refused calls remains eligible.
    await get('paper-open').waitFor();
    assert.deepEqual(originals(),hold.originals);
    await get('open-page-'+hold.one).click();
    await get('page-list').waitFor({state:'detached'});
    const left=await mounted();
    assert(left.active===hold.one && left.paperStyle==='grid');
    await paint('grid',1).waitFor();
    assert.deepEqual((await frame()).ink,[[blue,112,110,112,4]]);
    assert.deepEqual(originals(),hold.originals);
    console.log('PASS cold red dot and blue grid, prior visit and wrong source, page, book, revision, token and style refused');

    await open();
    await begin('grid');
    const files=inventory();
    assert.notEqual(process.getuid(),0,'Run the write refusal check without superuser privileges');
    const prior=statSync(root).mode & 0o777;
    try {
      chmodSync(root,0o500);
      await get('paper-ruled').click();
      await get('operation-error').waitFor();
    } finally { chmodSync(root,prior); }
    await get('paper-open').waitFor();
    assert.deepEqual(inventory(),files,'Failed save changed storage');
    await refused(packet('ruled'));
    assert.equal((await frame()).style,'grid');
    await choose('grid','ruled');
    await choose('ruled','grid');
    assert.deepEqual(originals(),hold.originals);
    console.log('PASS real paper write failure keeps grid and original bytes, fresh ruled and grid choices succeed');
  } else {
    assert.equal(mode,'paper-input');
    const hold=JSON.parse(readFileSync(record));
    assert(first.active===hold.one && first.paperStyle==='grid');
    assert.deepEqual(originals(),hold.originals);
    await open();
    const late=await begin('grid');
    assert((await send({fixture:'stroke',value:red,x:401,y:88,width:62})).ok);
    await get('paper-open').waitFor();
    const edited=await mounted();
    assert(!edited.paperChoosing && edited.visibleStrokeCount===2 && edited.paperStyle==='grid');
    await refused(late);
    await get('pages').click();
    await get('page-list').waitFor({state:'detached'});
    const clean=[[blue,112,110,112,4]];
    const check=async (step,marks)=>{
      await get(step).click();
      await paint('grid',marks.length).waitFor();
      const saved=await send({fixture:'geometry',page:first.active});
      assert.deepEqual(saved.live,marks);
      assert.deepEqual(saved.saved,marks);
    };
    await check('undo',clean);
    await check('redo',[...clean,[red,401,88,62,4]]);
    await check('undo',clean);
    const before=originals();
    for(const [p,hash] of Object.entries(hold.originals)) if(!p.endsWith(first.active+'.folio-page')) assert.equal(before[p],hash);

    await get('lasso').click();
    await get('lasso-input').waitFor();
    const {x,y}=await get('lasso-input').boundingBox();
    const point=(a,b)=>page.mouse.move(x+a,y+b);
    await point(87,84);
    await page.mouse.down();
    for(const [a,b] of [[240,84],[240,136],[87,136],[87,84]]) await point(a,b);
    await page.mouse.up();
    await get('lasso-count').waitFor();
    assert.equal((await state()).selection.count,1);
    await shot('lasso');
    await open();
    assert.equal(await get('paper-open').count(),0);
    await get('pages').click();
    await get('lasso-done').click();
    await get('lasso-input').waitFor({state:'detached'});
    assert.deepEqual(originals(),before);
    console.log('PASS writing invalidates pending choice, exact saved Undo/Redo, real pointer Lasso over grid, neighbor unchanged');

    await shelf();
    await get('library-continue').click();
    const restored=await mounted();
    assert(restored.active===first.active && restored.paperStyle==='grid' && restored.visit!==first.visit);
    assert.deepEqual(originals(),before);
    await shelf();
    await get('library-import-pdf').click();
    const pdf=await mounted();
    assert(pdf.fixedPages && pdf.book!==first.book && pdf.paperStyle==='' && pdf.paperTicket==='');
    const stored=originals();
    for(const [p,hash] of Object.entries(before)) assert.equal(stored[p],hash);
    assert.equal(Object.keys(stored).filter(p=>p.endsWith('.v1')).length,2);
    for(const id of pdf.pages.map(p=>p.id)) {
      const p=await mounted();
      assert.equal(p.active,id);
      assert.deepEqual(await frame(),{fixed:true});
      const drawing=await send({fixture:'render'});
      assert(drawing.visible && !drawing.failed && drawing.center);
      await open();
      assert.equal(await get('paper-open').count(),0);
      await refused(late);
      if(id===pdf.active) await get('open-page-'+pdf.pages[1].id).click();
    }
    assert.deepEqual(originals(),stored);
    console.log('PASS Library Continue, both fixed PDF surfaces keep their background, no PDF template or archive writes');
  }
}
