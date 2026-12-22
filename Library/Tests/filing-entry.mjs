// The normal and live cases always use the unmodified owner response.
// Only the explicitly labelled projection case reads a separate shelf.
import assert from 'node:assert/strict';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

export async function exercise(mode, host) {
  const {page, get, send, state, mounted, shelf, requests, inventory, capture, out} = host;
  const record = join(out,'books.json');
  const layout = join(out,'store','folio-library-layout.plist');
  const sidecar = () => existsSync(layout) ? readFileSync(layout) : null;
  const priorLayout = sidecar();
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
    writeFileSync(record,JSON.stringify({books,files:inventory()}),{flag:'wx'});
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
  if (mode === 'raw') {
    assert.equal(await get('library-name-'+a.id).innerText(),'Lecture');
    assert.equal(await get('library-name-'+b.id).innerText(),'Lecture (2)');
    assert.equal(await get('library-folder-heading').count(),0);
    await capture('actual-cold');
    await get('library-continue').click();
    await expect(b);
    unchanged();
    console.log('PASS unmodified app cold reopen and Continue on second PDF, page 2, ink 81. No live folders.');
    return;
  }
  if (mode === 'projected') {
    const targets = [['Studio',a],['Field',b]];
    assert.equal(await get('library-folder-count').innerText(),'2');
    assert.equal(await get('continue-label').innerText(),'Continue in Field');
    assert.equal(await get('continue-target').innerText(),'Dynamics · Page 2');
    await capture('projected-twins');
    const folderIDs = new Set();
    for (const [name,book] of targets) {
      const folder = page.getByRole('button',{name:'Open folder '+name+', 1 item',exact:true});
      const id = (await folder.getAttribute('data-testid')).slice('library-open-'.length);
      folderIDs.add(id);
      await folder.focus();
      await page.keyboard.press('Enter');
      await get('library-back').waitFor();
      assert.equal(await get('library-title').innerText(),name);
      assert.equal(await get('library-name-'+book.id).innerText(),'Dynamics');
      assert.equal(await get('library-detail-'+book.id).innerText(),'Page 2 of 2');
      assert.equal(await get('library-open-'+(book===a?b:a).id).count(),0);
      const count = () => requests.filter(r=>r.op==='openNotebook').length;
      const before = count();
      await get('library-open-'+book.id).click();
      await get('operation-error').waitFor();
      assert.equal(count(),before+1);
      const action=requests.findLast(r=>r.op==='openNotebook');
      assert.deepEqual([action.folder,action.book,action.page,action.visit],[id,book.id,book.page,raw.visit]);
      assert.deepEqual((await state()).shelf,raw);
      unchanged();
      await get('library-back').focus();
      await page.keyboard.press('Enter');
      await folder.waitFor();
      assert(await folder.evaluate(el=>el===document.activeElement));
    }
    assert.equal(folderIDs.size,2);
    await get('library-continue').click();
    await expect(b);
    unchanged();
    console.log('PASS supplemental distinct folders, same-title positions, keyboard return, real Continue on ink 81');
    console.log('HOLD both unmodified folder requests were refused by the flat owner, no redirect or write');
    return;
  }
  // This path is intentionally red until the owner is installed.
  assert(['live','live-cold'].includes(mode));
  const direct=async book=>{
    await get('library-open-'+book.id).click();
    await expect(book);
    const current=await shelf();
    assert.equal(current.recent,book.id);
    const kept=m=>Object.fromEntries(Object.entries(m).filter(([p])=>!p.endsWith('/folio-pdfs/library.plist')));
    assert.deepEqual(kept(inventory()),kept(files));
    assert.deepEqual(sidecar(),priorLayout);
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
    if (!(await get('library-edit-'+a.id).count())) {
      assert.deepEqual(sidecar(),priorLayout);
      console.log('HOLD primary app has no owner-enabled notebook edit control');
      process.exitCode=2;
      return;
    }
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
      await get('library-edit-save').click();
      await get('library-edit-title').waitFor({state:'detached'});
      const current=(await state()).shelf;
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
    await start(a);
    await get('library-edit-title').fill('Cancelled');
    await cancel(a);
    assert.deepEqual((await state()).shelf,raw);
    assert.equal(requests.filter(r=>r.op==='fileNotebook').length,0);
    assert.deepEqual(sidecar(),priorLayout);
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
  await get('library-continue').click();
  await expect(b);
  await shelf();
  unchanged();
  for(const [folder,book] of [[studio,a],[field,b]]) {
    await inside(folder);
    await direct(book);
    assert.equal(await get('continue-label').innerText(),folder===field?'Continue in Field':'Continue in Studio');
    await get('library-continue').click();
    await expect(book);
    await shelf();
  }
  console.log('PASS live cold reopen, both folder-child opens and both correct Continue actions');
}
