// Drive the primary entry with the actual owner responses. The transport records, never rewrites, requests.
import assert from 'node:assert/strict';
import { existsSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

export async function exercise(mode, host) {
  const {page, get, send, state, mounted, shelf, requests, inventory, capture, out} = host;
  const record = join(out,'books.json');
  const layout = join(out,'store','folio-library-layout.plist');
  const sidecar = () => existsSync(layout) ? readFileSync(layout) : null;
  const priorLayout = sidecar();
  if (mode === 'create-return' || mode === 'create-button') {
    const keyboard = mode === 'create-return';
    const original = await mounted();
    await page.setViewportSize(keyboard ? {width:320,height:760} : {width:1024,height:768});
    await page.emulateMedia({reducedMotion:keyboard ? 'reduce' : 'no-preference'});
    let root = await shelf();
    if (keyboard) {
      await get('folder-action').click();
      await get('folder-name').fill('Course');
      await get('folder-save').click();
      await get('folder-action').waitFor();
      root = (await state()).shelf;
      const folder = root.items.find(i=>i.title==='Course');
      await get('library-open-'+folder.id).click();
      await get('library-empty').waitFor();
      await get('library-back').click();
    }
    await get('notebook-action').click();
    const input = get('notebook-name');
    await input.fill('Chemistry');
    const creates = () => requests.filter(r=>r.destination==='createNotebook');
    for (const flag of ['repeat','isComposing']) {
      await input.dispatchEvent('keydown',{key:'Enter',[flag]:true});
      assert(await input.evaluate(e=>e===document.activeElement));
      assert.equal(creates().length,0);
    }
    if (keyboard) await input.press('Enter');
    else await get('notebook-save').click();
    const opened = await mounted();
    assert.equal(creates().length,1);
    assert.notEqual(opened.book,original.book);
    assert.deepEqual(opened.pages.map(p=>p.id),[opened.active]);
    assert.deepEqual(await send({fixture:'inspect'}),{drawing:[],input:true});
    assert.equal((await send(creates()[0])).ok,false);
    assert((await send({fixture:'stroke',value:42,x:39,y:49})).ok);
    assert.deepEqual(await send({fixture:'inspect'}),{drawing:[42],input:true});
    const after = await shelf();
    assert.equal(after.recent,opened.book);
    assert.deepEqual(after.items.filter(i=>i.id!==opened.book),root.items);
    const item = after.items.find(i=>i.id===opened.book);
    assert(item && !item.parentID && item.title==='Chemistry');
    assert.deepEqual(item.pageIDs,[opened.active]);
    console.log('PASS',mode,'one creation, direct input, retained shelf');
    return;
  }
  if (mode === 'trash' || mode === 'trash-cold') {
    const current = async () => (await state()).shelf;
    const row = (s,id) => s.items.find(item=>item.id===id);
    const packet = (s,id,destination) => ({
      op:'fileNotebook',visit:s.visit,folder:id,title:row(s,id).title,destination
    });
    const archives = () => Object.fromEntries(Object.entries(inventory()).filter(([p])=>p.endsWith('.folio-page')));
    const drawing = async (book,active,value) => {
      const writer = await mounted();
      assert.deepEqual([writer.book,writer.active,writer.revision],[book,active,'1']);
      assert.deepEqual(await send({fixture:'inspect'}),{drawing:[value],input:true});
    };
    const refused = async (s,command) => {
      const before = inventory(), metadata = sidecar();
      assert.equal((await send(command)).ok,false);
      assert.deepEqual(await current(),s);
      assert.deepEqual(sidecar(),metadata);
      assert.deepEqual(inventory(),before);
    };
    const protectedRow = async (s,id,destination) => {
      await get('library-open-'+id).waitFor();
      assert.equal(await get('library-trash-'+id).count(),0);
      await refused(s,packet(s,id,destination));
    };
    const action = async (s,id,destination) => {
      const trash = destination.startsWith('trash');
      const before = inventory(), start = requests.length;
      if (trash) {
        await get('library-trash-'+id).click();
        await get('trash-confirm').click();
        await get('trash-confirmation').waitFor({state:'detached'});
      } else {
        await get('library-restore-'+id).click();
        await get('trashed-row-'+id).waitFor({state:'detached'});
      }
      assert.deepEqual(requests.slice(start).filter(r=>r.op==='fileNotebook'),[packet(s,id,destination)]);
      const next = await current();
      assert.notEqual(next.visit,s.visit);
      assert.equal(next.recent,s.recent);
      const item = row(next,id);
      assert.equal(item.title,row(s,id).title);
      assert.equal(item.parentID,row(s,id).parentID);
      assert.equal(item.kind,trash ? 'trashed'+destination.slice(5) : destination.slice(7).toLowerCase());
      if (trash) assert.deepEqual(item.pageIDs,[]);
      assert.deepEqual(inventory(),before);
      return next;
    };
    const screenshots = async name => {
      await capture('trash-'+name);
      await page.setViewportSize({width:1024,height:768});
      await page.emulateMedia({colorScheme:'light'});
    };
    if (mode === 'trash-cold') {
      const {original,book,one,folder,empty,files,visit} = JSON.parse(readFileSync(record));
      await drawing(original.book,original.page,17);
      let s = await shelf();
      assert.notEqual(s.visit,visit);
      assert.equal(s.recent,original.book);
      assert.deepEqual(archives(),files);
      assert.deepEqual(sidecar(),priorLayout);
      assert.equal(row(s,book).kind,'trashedNotebook');
      assert.equal(row(s,book).parentID,folder);
      assert.deepEqual(row(s,book).pageIDs,[]);
      assert.equal(row(s,empty).kind,'trashedFolder');
      await protectedRow(s,folder,'trashFolder');
      s = await action(s,empty,'restoreFolder');
      await get('library-open-'+empty).click();
      await get('library-empty').waitFor();
      await get('library-back').click();
      s = await action(s,book,'restoreNotebook');
      assert.deepEqual(row(s,book).pageIDs,[one]);
      assert.equal(row(s,book).parentID,folder);
      assert.equal(s.positions.find(p=>p.notebookID===book).pageID,one);
      assert.equal(await get('library-trash').count(),0);
      await get('library-open-'+folder).click();
      await get('library-open-'+book).waitFor();
      await screenshots('restored');
      await get('library-open-'+book).click();
      await drawing(book,one,42);
      assert.deepEqual(archives(),files);
      console.log('PASS cold protected Continue, restored empty folder and nested notebook, same mark and archive bytes');
      return;
    }

    const first = await mounted(), original = {book:first.book,page:first.active};
    assert((await send({fixture:'stroke',value:17,x:39,y:49})).ok);
    await drawing(first.book,first.active,17);
    await shelf();
    await get('notebook-action').click();
    await get('notebook-name').fill('Field sketches');
    await get('notebook-save').click();
    const opened = await mounted();
    await shelf();
    const created = (await current()).items.find(i=>i.title==='Field sketches');
    const book = created.id, [one] = created.pageIDs;
    assert.deepEqual([opened.book,opened.active],[book,one]);
    await get('library-open-'+book).click();
    await mounted();
    assert((await send({fixture:'stroke',value:42,x:71,y:92})).ok);
    await drawing(book,one,42);
    let s = await shelf();
    assert.equal(s.recent,book);
    assert.equal(s.recoveryBook,first.book);
    await protectedRow(s,first.book,'trashNotebook');
    await protectedRow(s,book,'trashNotebook');
    await get('library-open-'+first.book).click();
    await drawing(first.book,first.active,17);
    s = await shelf();
    assert.equal(s.recent,first.book);
    const files = archives();
    assert.equal(Object.keys(files).length,2);
    await get('library-edit-'+book).click();
    await get('library-to-new').click();
    await get('library-edit-folder').fill('Studio');
    await get('library-edit-save').click();
    await get('library-edit-title').waitFor({state:'detached'});
    s = await current();
    const folder = row(s,book).parentID;
    assert.equal(row(s,folder).title,'Studio');
    await protectedRow(s,folder,'trashFolder');
    await get('library-open-'+folder).click();
    const before = inventory(), metadata = sidecar();
    await get('library-trash-'+book).click();
    await get('trash-confirmation').waitFor();
    assert(await get('trash-cancel').evaluate(e=>e===document.activeElement));
    await screenshots('confirm');
    await get('trash-cancel').click();
    await get('library-open-'+book).waitFor();
    assert.deepEqual(await current(),s);
    assert.deepEqual(inventory(),before);
    assert.deepEqual(sidecar(),metadata);
    const stale = packet(s,book,'trashNotebook');
    const open = {op:'openNotebook',book,page:one,folder,visit:s.visit,revision:'',source:''};
    s = await action(s,book,'trashNotebook');
    await get('library-empty').waitFor();
    assert.equal(await get('library-open-'+book).count(),0);
    await refused(s,stale);
    await refused(s,open);
    await refused(s,{...open,visit:s.visit});
    await get('library-back').click();
    await protectedRow(s,folder,'trashFolder');
    await get('folder-action').click();
    await get('folder-name').fill('Spare');
    await get('folder-save').click();
    await get('folder-action').waitFor();
    s = await current();
    const empty = s.items.find(i=>i.title==='Spare').id;
    s = await action(s,empty,'trashFolder');
    await get('trashed-row-'+book).waitFor();
    await get('trashed-row-'+empty).waitFor();
    assert.equal(s.recent,first.book);
    assert.deepEqual(archives(),files);
    assert.equal(await get('library-trash-count').innerText(),'2');
    await get('library-trash').scrollIntoViewIfNeeded();
    await screenshots('root');
    writeFileSync(record,JSON.stringify({original,book,one,folder,empty,files,visit:s.visit}),{flag:'wx'});
    console.log('PASS protected recent and occupied folders, cancellation, stale replay, denied opens and two Trash rows');
    return;
  }
  if (mode === 'notebooks' || mode === 'notebooks-cold') {
    const title = 'Field sketches';
    const screenshots = async label => {
      await capture(label);
      await page.setViewportSize({width:1024,height:768});
      await page.emulateMedia({colorScheme:'light'});
    };
    const archives = () => Object.fromEntries(Object.entries(inventory()).filter(([p])=>p.endsWith('.folio-page')));
    const pageHash = id => {
      const matches = Object.entries(archives()).filter(([p])=>p.endsWith('/'+id+'.folio-page'));
      assert.equal(matches.length,1);
      return matches[0][1];
    };
    const check = async (id,ids,active,value) => {
      const s = await mounted();
      assert.equal(s.book,id);
      assert.equal(s.active,active);
      assert.deepEqual(s.pages.map(p=>p.id),ids);
      assert.equal(s.fixedPages,false);
      const drawing = value == null ? [] : [value];
      assert.deepEqual(await send({fixture:'inspect'}),{drawing,input:true});
      assert.equal(s.revision,String(drawing.length));
      return s;
    };
    const mark = async value => assert((await send({fixture:'stroke',value,x:39,y:49})).ok);
    if (mode === 'notebooks-cold') {
      const saved = JSON.parse(readFileSync(record));
      const {id,one,two} = saved;
      const cold = await check(id,[one,two],two,73);
      assert.notEqual(cold.visit,saved.visit);
      assert.deepEqual(archives(),saved.files);
      const raw = await shelf();
      assert.equal(raw.recent,id);
      assert.equal(await get('continue-target').innerText(),title+' · Page 2');
      assert.deepEqual(raw.items.find(i=>i.id===id).pageIDs,[one,two]);
      await get('library-continue').click();
      await check(id,[one,two],two,73);
      await get('pages').click();
      await get('open-page-'+one).click();
      await check(id,[one,two],one,42);
      assert.deepEqual(archives(),saved.files);
      console.log('PASS cold Page 2, Continue, Page 1 mark and three byte-identical page files');
      return;
    }
    const original = await mounted();
    await mark(17);
    await check(original.book,[original.active],original.active,17);
    const raw = await shelf();
    const files = inventory(), neighbor = pageHash(original.active);
    const begin = async () => {
      await get('notebook-action').press('Enter');
      await get('notebook-name').waitFor();
      assert.equal(await get('library-title').innerText(),'New notebook');
      assert(await get('notebook-name').evaluate(e=>e===document.activeElement));
      assert(await get('notebook-save').isDisabled());
    };
    await begin();
    await get('notebook-name').fill('Discard');
    await screenshots('notebook-form');
    await get('notebook-cancel').click();
    await get('notebook-action').waitFor();
    assert(await get('notebook-action').evaluate(e=>e===document.activeElement));
    assert.deepEqual(inventory(),files);
    assert.deepEqual(sidecar(),priorLayout);
    await begin();
    await get('notebook-name').fill('MY NOTEBOOK');
    await page.getByText('A notebook here already has that name.',{exact:true}).waitFor();
    assert(await get('notebook-save').isDisabled());
    await get('notebook-name').press('Enter');
    assert(!requests.some(r=>r.destination==='createNotebook'));
    const long = 'x'.repeat(101);
    await get('notebook-name').fill(long);
    await get('notebook-save').click();
    await get('operation-error').waitFor();
    assert.equal(await get('notebook-name').inputValue(),long);
    assert.equal(requests.findLast(r=>r.destination==='createNotebook').title,long);
    assert.deepEqual((await state()).shelf,raw);
    assert.deepEqual(inventory(),files);
    assert.deepEqual(sidecar(),priorLayout);
    await get('notebook-name').fill('  '+title+'  ');
    await get('notebook-name').press('Enter');
    const opened = await mounted();
    await check(opened.book,[opened.active],opened.active,null);
    const created = await shelf();
    assert.notEqual(created.visit,raw.visit);
    assert.equal(created.recent,opened.book);
    assert.equal(created.items.length,raw.items.length+1);
    const item = created.items.find(i=>i.kind==='notebook' && i.title===title);
    assert(item && !item.parentID && item.id!==original.book && item.pageIDs.length===1);
    const id = item.id, [one] = item.pageIDs;
    assert.deepEqual([id,one],[opened.book,opened.active]);
    assert.notEqual(one,original.active);
    const replay = requests.findLast(r=>r.destination==='createNotebook');
    assert.deepEqual(replay,{op:'fileNotebook',visit:raw.visit,folder:'',title,destination:'createNotebook'});
    const registered = inventory();
    assert.equal((await send(replay)).ok,false);
    assert.deepEqual((await state()).shelf,created);
    assert.deepEqual(inventory(),registered);
    await screenshots('notebook-created');
    await get('library-open-'+id).click();
    await check(id,[one],one,null);
    await mark(42);
    await check(id,[one],one,42);
    const firstHash = pageHash(one);
    assert((await send({fixture:'gesture',mode:'left'})).ok);
    const two = (await mounted()).active;
    assert.equal(new Set([one,two,original.active]).size,3);
    await check(id,[one,two],two,null);
    await mark(73);
    await check(id,[one,two],two,73);
    const saved = archives();
    assert.equal(Object.keys(saved).length,3);
    assert.equal(pageHash(original.active),neighbor);
    assert.equal(pageHash(one),firstHash);
    assert.equal((await shelf()).recent,id);
    await get('library-open-'+original.book).click();
    await check(original.book,[original.active],original.active,17);
    assert.equal((await shelf()).recent,original.book);
    await get('library-open-'+id).click();
    const resumed = await check(id,[one,two],two,73);
    assert.deepEqual(archives(),saved);
    writeFileSync(record,JSON.stringify({id,one,two,files:saved,visit:resumed.visit}),{flag:'wx'});
    console.log('PASS cancel, duplicate, refusal, retry, replay, manual open, fitted append and book round trip');
    return;
  }
  if (mode === 'folders' || mode === 'folders-cold') {
    const book = await mounted();
    const raw = await shelf();
    const files = inventory();
    if (mode === 'folders-cold') {
      const saved = JSON.parse(readFileSync(record));
      assert.deepEqual(files,saved.files);
      assert.equal(raw.recent,saved.book);
      assert.equal(raw.items.find(i=>i.id===saved.folder).title,'Lecture notes');
      const {parent,folder}=saved;
      assert.equal(raw.items.find(i=>i.id===folder).parentID,parent);
      assert.equal(await get('library-open-'+folder).count(),0);
      await get('library-open-'+parent).click();
      assert.equal(await get('folder-move').count(),0);
      await get('library-open-'+folder).click();
      await get('library-empty').waitFor();
      assert.equal(await get('library-parent').innerText(),'‹ Course');
      assert.deepEqual(sidecar(),priorLayout);
      await get('library-back').click();
      await get('library-back').click();
      await get('library-edit-'+saved.book).click();
      assert.match(await get('library-to-'+folder).innerText(),/Course › Lecture notes/);
      await get('library-to-'+folder).click();
      await get('library-edit-save').click();
      await get('library-edit-title').waitFor({state:'detached'});
      await get('library-open-'+parent).click();
      await get('library-open-'+folder).click();
      await get('library-open-'+saved.book).waitFor();
      await get('folder-move').click();
      await get('folder-move-root').click();
      await get('library-open-'+saved.book).waitFor();
      assert.equal(await get('library-parent').innerText(),'‹ Library');
      const moved=(await state()).shelf;
      assert.equal(moved.items.find(i=>i.id===folder).parentID,null);
      assert.equal(moved.items.find(i=>i.id===saved.book).parentID,folder);
      assert.deepEqual(moved.positions,raw.positions);
      assert.equal(moved.recent,saved.book);
      await get('library-back').click();
      await get('library-open-'+folder).waitFor();
      assert.deepEqual(inventory(),files);
      await get('library-continue').click();
      const resumed=await mounted();
      assert.deepEqual([resumed.book,resumed.active],[book.book,book.active]);
      console.log('PASS cold nested empty folder, move to root with notebook, Continue and original bytes');
      return;
    }
    const begin = async () => {
      await get('folder-action').press('Enter');
      await get('folder-name').waitFor();
      assert(await get('folder-name').evaluate(e=>e===document.activeElement));
    };
    await begin();
    await get('folder-name').fill('Discard');
    await get('folder-cancel').click();
    assert.deepEqual(sidecar(),priorLayout);
    await begin();
    assert(await get('folder-save').isDisabled());
    const long='x'.repeat(101);
    await get('folder-name').fill(long);
    await get('folder-save').click();
    await get('operation-error').waitFor();
    assert.equal(await get('folder-name').inputValue(),long);
    assert.deepEqual((await state()).shelf,raw);
    assert.deepEqual(sidecar(),priorLayout);
    await get('folder-name').fill('Lecture');
    await get('folder-save').click();
    await get('folder-action').waitFor();
    const created=(await state()).shelf;
    const folder=created.items.find(i=>i.kind==='folder' && i.title==='Lecture').id;
    assert.notEqual(created.visit,raw.visit);
    const replay=requests.findLast(r=>r.destination==='createFolder');
    assert.equal((await send(replay)).ok,false);
    assert.deepEqual((await state()).shelf,created);
    await begin();
    await get('folder-name').fill('lecture');
    assert(await get('folder-save').isDisabled());
    await get('folder-cancel').click();
    await get('library-open-'+folder).click();
    await get('library-empty').waitFor();
    await begin();
    assert.equal(await get('folder-name').inputValue(),'Lecture');
    await get('folder-name').fill('Lecture notes');
    await get('folder-save').click();
    await get('library-empty').waitFor();
    assert.equal(await get('library-title').innerText(),'Lecture notes');
    await capture('empty-folder');
    await get('library-back').click();
    await get('library-continue').waitFor();
    assert.deepEqual(inventory(),files);
    assert.equal((await state()).shelf.recent,book.book);
    const create = async title => {
      await begin();
      await get('folder-name').fill(title);
      await get('folder-save').click();
      await get('folder-action').waitFor();
      return (await state()).shelf.items.find(i=>i.kind==='folder' && i.title===title).id;
    };
    const parent=await create('Course'), hidden=await create('Archived');
    await get('library-trash-'+hidden).click();
    await get('trash-confirm').click();
    await get('trashed-row-'+hidden).waitFor();
    await get('library-open-'+folder).click();
    const before=(await state()).shelf, bytes=sidecar();
    await get('folder-move').click();
    assert.equal(await get('folder-move-to-'+hidden).count(),0);
    assert.equal(await get('folder-move-to-'+folder).count(),0);
    await get('folder-move-cancel').click();
    await get('folder-move').waitFor();
    assert(await get('folder-move').evaluate(e=>e===document.activeElement));
    const move={op:'fileNotebook',visit:before.visit,folder,title:'Lecture notes',destination:'moveFolder',value:parent};
    for(const invalid of [{value:hidden},{folder:hidden,title:'Archived'},{value:book.book},
      {title:'Wrong'},{value:folder},{value:''},{book:book.book},{value:'bad'}]){
      assert.equal((await send({...move,...invalid})).ok,false);
    }
    assert.deepEqual((await state()).shelf,before);
    assert.deepEqual(sidecar(),bytes);
    await get('folder-move').click();
    await capture('folder-targets');
    await get('folder-move-to-'+parent).click();
    await get('library-empty').waitFor();
    assert.equal(await get('library-parent').innerText(),'‹ Course');
    assert.deepEqual(requests.findLast(r=>r.destination==='moveFolder'),move);
    const nested=(await state()).shelf, metadata=sidecar();
    assert.notEqual(nested.visit,before.visit);
    assert.equal(nested.items.find(i=>i.id===folder).parentID,parent);
    const owner={op:'fileNotebook',visit:nested.visit,folder:parent,title:'Course'};
    for(const command of [{...move,value:''},{...owner,destination:'moveFolder',value:folder},
      {...owner,destination:'trashFolder'},{...move,visit:nested.visit}]){
      assert.equal((await send(command)).ok,false);
    }
    assert.deepEqual((await state()).shelf,nested);
    assert.deepEqual(sidecar(),metadata);
    assert.deepEqual(inventory(),files);
    writeFileSync(join(out,'nested.plist'),metadata,{flag:'wx'});
    writeFileSync(record,JSON.stringify({files,folder,parent,book:book.book}),{flag:'wx'});
    console.log('PASS folder move, cancel, hidden destination/source, replay, cycle and nonempty parent protection');
    console.log('PASS keyboard create, cancellation, refusal and retry, stale replay, duplicate and stable rename');
    return;
  }
  const drawing = async value => assert.deepEqual(await send({fixture:'inspect'}),{drawing:[value],input:true});
  const expect = async book => {
    const saved = await mounted();
    assert.equal(saved.book,book.id);
    assert.equal(saved.active,book.page);
    await drawing(book.value);
  };
  if (mode === 'seed') {
    const books = [];
    for (const value of [17,42,81]) {
      if (value !== 17) {
        await get('library-import-pdf').click();
        const pdf = await mounted();
        assert(pdf.fixedPages && pdf.pages.length === 2);
        await get('pages').click();
        await get('open-page-'+pdf.pages[1].id).click();
        assert.equal((await mounted()).active,pdf.pages[1].id);
      }
      const saved = await mounted();
      assert((await send({fixture:'stroke',value,x:39,y:49})).ok);
      const identity = {id:saved.book,page:saved.active,value};
      await expect(identity);
      books.push(identity);
      assert.equal((await shelf()).recent,identity.id);
    }
    assert.equal(new Set(books.map(b=>b.id)).size,3);
    assert.equal(new Set(books.map(b=>b.page)).size,3);
    writeFileSync(record,JSON.stringify({books,files:inventory(),visit:(await state()).shelf.visit}),{flag:'wx'});
    console.log('PASS primary imports, different marks on page 2 of each independent PDF');
    return;
  }
  const {books,files} = JSON.parse(readFileSync(record));
  const [,a,b] = books;
  const unchanged = () => {
    assert.deepEqual(inventory(),files);
    if (mode !== 'live') {
      assert(priorLayout?.length);
      assert.deepEqual(sidecar(),priorLayout);
    }
  };
  await expect(b);
  const raw = await shelf();
  assert.equal(raw.recent,b.id);
  unchanged();
  if (mode==='unreadable') {
    assert.equal((await state()).canFile,false);
    assert.equal(await get('library-edit-'+a.id).count(),0);
    assert.match(await get('operation-error').innerText(),/Folder information/);
    assert(raw.items.every(x=>x.kind==='notebook' && x.parentID===null && x.title!=='Dynamics'));
    assert.equal((await send({op:'fileNotebook',book:a.id,page:a.page,folder:'',visit:raw.visit,
      title:'Changed',destination:'root',value:''})).ok,false);
    assert.equal((await send({op:'openNotebook',book:a.id,page:a.page,folder:b.id,visit:raw.visit,
      source:'',revision:''})).ok,false);
    assert.deepEqual((await state()).shelf,raw);
    await get('library-continue').click();
    await expect(b);
    unchanged();
    console.log('PASS unreadable layout retained, original names visible, folder and edit refused, Continue works');
    return;
  }
  assert(['live','live-cold'].includes(mode));
  const direct=async (book,folder)=>{
    const prior=(await state()).shelf;
    const original=sidecar();
    await get('library-open-'+book.id).click();
    await expect(book);
    const event=requests.findLast(r=>r.op==='openNotebook');
    assert.deepEqual([event.visit,event.folder,event.book,event.page],[prior.visit,folder,book.id,book.page]);
    const current=await shelf();
    assert.equal(current.recent,book.id);
    const kept=m=>Object.fromEntries(Object.entries(m).filter(([p])=>!p.endsWith('/folio-pdfs/library.plist')));
    assert.deepEqual(kept(inventory()),kept(files));
    assert.deepEqual(sidecar(),original);
  };
  const locate=(s,title)=>s.items.find(x=>x.kind==='folder' && x.title===title)?.id;
  const inside=async folder=>{
    await get('library-open-'+folder).focus();
    await page.keyboard.press('Enter');
    await get('library-back').waitFor();
    assert(await get('library-back').evaluate(el=>el===document.activeElement));
  };
  const back=async folder=>{
    await get('library-back').focus();
    await page.keyboard.press('Enter');
    const target=get('library-open-'+folder);
    await target.waitFor();
    assert(await target.evaluate(el=>el===document.activeElement));
  };
  if (mode==='live') {
    assert.equal((await state()).canFile,true);
    assert.equal(await get('library-edit-'+a.id).count(),1,'Missing owner-enabled Edit');
    await capture('live-root');
    const peer=JSON.parse(readFileSync(join(out,'peer','books.json')));
    const foreign=peer.books[1];
    assert(!books.some(x=>x.id===foreign.id || x.page===foreign.page));
    const packet={op:'fileNotebook',book:foreign.id,page:foreign.page,visit:peer.visit,
      folder:'',title:'Dynamics',destination:'new',value:'Studio'};
    for (const bad of [packet,{...packet,visit:raw.visit},{...packet,book:a.id,page:a.page}]) {
      assert.equal((await send(bad)).ok,false);
      assert.deepEqual((await state()).shelf,raw);
      assert.equal(sidecar(),null);
    }
    console.log('PASS foreign store, IDs and visit refused before any metadata write');
    const start=async book=>{
      await get('library-edit-'+book.id).focus();
      await page.keyboard.press('Enter');
      await get('library-edit-title').waitFor();
      assert(await get('library-edit-title').evaluate(el=>el===document.activeElement));
    };
    const cancel=async book=>{
      await get('library-edit-cancel').click();
      await get('library-edit-title').waitFor({state:'detached'});
      assert(await get('library-edit-'+book.id).evaluate(el=>el===document.activeElement));
    };
    const edit=async (book,title,to,folder)=>{
      const prior=(await state()).shelf;
      const origin=prior.items.find(item=>item.id===book.id).parentID;
      await start(book);
      await get('library-edit-title').fill(title);
      await get('library-to-'+(to==='folder'?folder:to)).click();
      if(to==='new') await get('library-edit-folder').fill(folder);
      if (folder==='Field') await capture('live-editor');
      await get('library-edit-save').click();
      await get('library-edit-title').waitFor({state:'detached'});
      const current=(await state()).shelf;
      assert(await get('library-title').evaluate(el=>el===document.activeElement),'Late focus on save');
      assert.notEqual(current.visit,prior.visit);
      assert.equal(current.recent,prior.recent);
      assert.deepEqual(current.positions,prior.positions);
      const item=current.items.find(x=>x.id===book.id);
      const destination=to==='new'?locate(current,folder):to==='root'?null:folder;
      assert.equal(item.title,title);
      assert.equal(item.parentID,destination);
      const event=requests.findLast(r=>r.op==='fileNotebook');
      assert.deepEqual(event,{op:'fileNotebook',visit:prior.visit,book:book.id,page:book.page,
        folder:origin??'',title,destination:to,value:folder});
      const committed=sidecar();
      assert(committed?.length);
      assert.equal((await send(event)).ok,false);
      assert.deepEqual((await state()).shelf,current);
      assert.deepEqual(sidecar(),committed);
      unchanged();
      return destination;
    };
    const fileCount=()=>requests.filter(r=>r.op==='fileNotebook').length;
    const beforeCancel=fileCount();
    // Canceling a fresh, unsent draft must leave a separate picker refusal visible.
    const lostPicker=join(out,'store','replace-origin');
    writeFileSync(lostPicker,'',{flag:'wx'});
    try {
      await get('library-import-pdf').click();
      await get('operation-error').waitFor();
      assert.match(await get('operation-error').innerText(),/import this PDF/);
    } finally { unlinkSync(lostPicker); }
    await start(a);
    await get('library-edit-title').fill('Cancelled');
    // A pending click may span a keyboard cancel and a fresh editor.
    const save=await get('library-edit-save').boundingBox();
    await page.mouse.move(save.x+save.width/2,save.y+save.height/2);
    await page.mouse.down();
    await get('library-edit-cancel').focus();
    await page.keyboard.press('Enter');
    await get('library-edit-title').waitFor({state:'detached'});
    await start(b);
    await get('library-edit-title').fill('No retarget');
    await page.mouse.up();
    assert.equal(await get('library-edit-title').inputValue(),'No retarget');
    await cancel(b);
    assert.match(await get('operation-error').innerText(),/import this PDF/);
    assert.deepEqual((await state()).shelf,raw);
    assert.equal(fileCount(),beforeCancel);
    assert.deepEqual(sidecar(),priorLayout);
    // An overlong display name reaches the writer's authoritative limit.
    await start(a);
    const tooLong='x'.repeat(101);
    await get('library-edit-title').fill(tooLong);
    await get('library-edit-save').click();
    await page.getByRole('alert').filter({hasText:'file this notebook'}).waitFor();
    assert.equal(fileCount(),beforeCancel+1);
    assert.equal(await get('library-edit-title').inputValue(),tooLong);
    assert.deepEqual((await state()).shelf,raw);
    assert.deepEqual(sidecar(),priorLayout);
    await cancel(a);
    console.log('PASS real writer refusal preserves the draft, visit, shelf and original bytes');
    assert.equal(await get('operation-error').count(),0,'Canceled filing left a warning in Library');
    await start(b);
    assert.equal(await get('operation-error').count(),0,'Another notebook inherited a filing warning');
    await cancel(b);
    assert.equal(fileCount(),beforeCancel+1,'Cancel must not send a new request');
    console.log('PASS refusal scoped to its draft, Cancel restores focus and clears only the filing warning');
    const studio=await edit(a,'Dynamics','new','Studio');
    const field=await edit(b,'Dynamics','new','Field');
    assert(studio && field && studio!==field);
    await edit(books[0],'Field notes','folder',studio);
    await inside(studio);
    const beforeConflict=sidecar();
    await start(a);
    await get('library-to-'+field).click();
    assert(await get('library-edit-save').isDisabled());
    await cancel(a);
    assert.deepEqual(sidecar(),beforeConflict);
    await edit(books[0],'Field notes','folder',field);
    await back(studio);
    await inside(field);
    await direct(books[0],field);
    await inside(field);
    await direct(b,field);
    await inside(field);
    await edit(books[0],'Field notes','root','');
    await back(field);
    unchanged();
    console.log('PASS live edit, cancellation, distinct same-title moves, root return and stale replay');
    return;
  }
  const studio=locate(raw,'Studio'), field=locate(raw,'Field');
  assert(studio && field && studio!==field);
  assert.equal(await get('continue-label').innerText(),'Continue in Field');
  assert.equal(await get('continue-target').innerText(),'Dynamics · Page 2');
  await capture('live-cold');
  const target={op:'openNotebook',book:a.id,page:a.page,source:'',revision:'',visit:raw.visit,folder:studio};
  for(const bad of [{...target,folder:field},{...target,folder:''},{...target,page:b.page},
                    {...target,visit:JSON.parse(readFileSync(record)).visit}]) {
    assert.equal((await send(bad)).ok,false);
    assert.deepEqual((await state()).shelf,raw);
    unchanged();
  }
  await get('library-continue').click();
  await expect(b);
  await shelf();
  unchanged();
  for(const [folder,book] of [[studio,a],[field,b]]) {
    await inside(folder);
    assert.equal(await get('library-name-'+book.id).innerText(),'Dynamics');
    assert.equal(await get('library-detail-'+book.id).innerText(),'Page 2 of 2');
    assert.equal(await get('library-open-'+(book===a?b:a).id).count(),0);
    if (book===a) await capture('live-child');
    await direct(book,folder);
    assert.equal(await get('continue-label').innerText(),folder===field?'Continue in Field':'Continue in Studio');
    await get('library-continue').click();
    await expect(book);
    await shelf();
  }
  await direct(books[0],'');
  assert.equal(await get('continue-target').innerText(),'Field notes · Page 1');
  await get('library-continue').click();
  await expect(books[0]);
  await shelf();
  await inside(field);
  await direct(b,field);
  unchanged();
  console.log('PASS live cold reopen, both folder-child opens, exact Continue and ordinary notebook round trip');
}
