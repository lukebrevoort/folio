import assert from 'node:assert/strict';
import {execFileSync,spawn} from 'node:child_process';
import {once} from 'node:events';
import {createInterface} from 'node:readline';
import {chmodSync,copyFileSync,existsSync,mkdirSync,mkdtempSync,readFileSync,readdirSync,
  renameSync,rmdirSync,statSync,symlinkSync,writeFileSync} from 'node:fs';
import {createHash} from 'node:crypto';
import {join} from 'node:path';
import {answer} from '../../../app.ts';

const root = process.env.FOLIO_TEST_ROOT;
const staged = process.argv[2] === 'staged';
const storage = staged ? 'CatalogDemo-v1' : 'folio-library';
const catalog = dir => staged ? join(dir,storage) : dir;
const fresh = () => mkdtempSync(join(root,'case-'));
const seed = (dir, ...args) => execFileSync(join(root,'seed'),
  [args[0]==='default'?dir:catalog(dir),...args],{encoding:'utf8'}).trim();
const file = (dir,book,page) => join(catalog(dir), 'folio-library', book, page + '.folio-page');
const request = (host, ...args) => answer('writingState',['ios',...args],null,null,host);
const pair = fresh();
const books = seed(pair,'pair').split('\n').map(row=>row.split(' '));
const legacy = JSON.parse(seed(pair,'default'));
assert.equal(books.length,2);
assert.notEqual(books[0][0],books[1][0]);
assert.notDeepEqual(readFileSync(file(pair,...books[0])),readFileSync(file(pair,...books[1])));
assert.ok(books.every(([,page])=>page!==legacy.active));
const old = await request({available:true,watch(){},async later(q){assert.deepEqual(q,{op:'state'});return legacy;}});
assert.equal(old.active,legacy.active);
console.log('CONTROL real catalog contains two distinct same-title archives. Legacy InkNotebook.state returned only the separate default.');

// Compare the entire name set and every byte, including lock files and the legacy notebook.
function disk(dir){
  return Object.fromEntries(readdirSync(dir,{recursive:true}).sort().map(name=>{
    const entry=join(dir,name);
    return [name,statSync(entry).isDirectory() ? 'dir' : createHash('sha256').update(readFileSync(entry)).digest('hex')];
  }));
}
async function start(dir, ok=true, appID, ...extra){
  const child=spawn(join(root,'receiver'),appID===undefined?[dir]:[dir,appID,...extra],{stdio:['pipe','pipe','inherit']});
  const exit=once(child,'exit');
  const out=createInterface({input:child.stdout})[Symbol.asyncIterator]();
  const next=async()=>JSON.parse((await out.next()).value);
  assert.deepEqual(await next(),{startup:ok});
  const close=async()=>{child.stdin.end();assert.deepEqual(await exit,[0,null]);};
  if(!ok) return close();
  return {available:true,watch(){},close,async later(q){
    child.stdin.write(JSON.stringify(q)+'\n');
    const reply=await next();
    if(reply.refused) throw Error('receiver refused');
    assert.ok(Object.hasOwn(reply,'value'));
    if(q.op==='catalogAction') this.ack=reply.value;
    return reply.value;
  }};
}
const protocol='folio-catalog/1';
let serial=0;
const route=(s,action,target='',destination='',folder='',title='')=>
  answer('route',[++serial,s,action,target,destination,folder,title],null,null,h);
async function accept(s,...args){
  const r=await route(s,...args);
  assert.ok(r.confirmed,'unconfirmed '+args[0]);
  assert.equal(r.fromVisit,s.catalog.visit);
  assert.equal(r.serial,serial);
  return request(h,r.confirmed);
}
const attach=s=>({test:'attach',book:s.catalog.book,page:s.active,visit:s.catalog.visit});
async function mounted(s,expected){
  assert.equal(s.canvasMounted,false);
  const surface=await h.later(attach(s));
  assert.equal(Buffer.from(surface.archive,'base64').toString(),expected);
  assert.equal(surface.revision,s.catalog.revision);
  const ready=await request(h,s);
  assert.equal(ready.canvasMounted,true);
  return ready;
}
const read=(s,phase,id)=>({op:'catalogState',protocol,phase,serial:id,visit:s.catalog.visit});
const back=(s,id)=>({op:'catalogAction',protocol,serial:id,fromVisit:s.catalog.visit,action:'returnToLibrary',
  book:s.catalog.book,page:s.active,target:'',destination:'',folder:'',title:'',edit:s.catalog.edit,revision:s.catalog.revision});
const refused=q=>assert.rejects(h.later(q),/receiver refused/);
async function rejectAction(s,fields={},unsettled=false){
  await h.later(read(s,'before',++serial));
  const packet={...back(s,serial),...fields};
  await refused(unsettled ? {test:'unsettled',request:packet} : packet);
}
const capture=(ink,handle)=>h.later({test:'capture',ink,handle});
const save=(edit,handle)=>h.later({test:'save',edit,handle});
const unchanged=(dir,before)=>assert.deepEqual(disk(dir),before);

// The same state request that fails on the legacy-only baseline, using real storage.
let h=existsSync(join(root,'receiver')) ? await start(pair) : null;
let state=h ? await request(h) : old;
const two=s=>s.catalog?.items.filter(x=>x.kind==='notebook');
assert.equal(two(state)?.length,2,'Public writer did not expose the two catalog notebooks');
assert.equal(state.active,'');
assert.deepEqual(two(state).map(x=>[x.id,...x.pageIDs]),books);
assert.deepEqual(state.catalog.firstPage,{notebookID:books[1][0],pageID:books[1][1]});
const prior=disk(pair);
await rejectAction(state,{action:'openFirstPage',target:books[0][0],destination:books[0][1]});
await rejectAction(state,{action:'openNotebook',target:books[0][0],destination:books[0][1]});
unchanged(pair,prior);
const child=two(state)[1];
state=await mounted(await accept(state,'openFirstPage',child.id,child.pageIDs[0],child.parentID),'B');
assert.equal(state.active,books[1][1]);
await h.close();
console.log('PASS two catalog notebooks visible, no guessed position, published first recovered, legacy default excluded');

const dir=fresh();
if(staged){
  const empty=fresh();
  for(const bundle of ['com.lukebrevoort.folio','com.lukebrevoort.folio.syntheticdemo','']){
    await start(empty,false,bundle);
    unchanged(empty,{});
  }
  await start(empty,false,'com.lukebrevoort.folio.ipaddemo','wrong-first-request');
  unchanged(empty,{});
  const alias=fresh();
  symlinkSync(empty,catalog(alias));
  await start(alias,false);
  unchanged(empty,{});
  // A pre-existing demo's unscoped catalog must remain untouched.
  mkdirSync(join(dir,'folio-library'));
  writeFileSync(join(dir,'folio-library','folio-library.plist'),'legacy sentinel');
  console.log('PASS wrong identity and aliased data root refused without storage access');
}
const studio=seed(dir,'studio');
const separate=JSON.parse(seed(dir,'default'));
const data=join(catalog(dir),'folio-library');
const defaultDisk=Object.entries(disk(dir)).filter(([path])=>!path.startsWith(storage));
assert.ok(defaultDisk.some(([path])=>path.endsWith(separate.active+'.folio-page')));
h=await start(dir);
state=await request(h);
assert.equal(two(state).length,0);
await start(dir,false); // owner lock excludes a second receiver
const create=(s,folder='')=>accept(s,'createNotebook','','',folder,'Field notes');
const first=(s,folder='')=>accept(s,'openFirstPage',s.catalog.firstPage.notebookID,'',folder);
const initial=disk(dir);
await rejectAction(state,{action:'createNotebook',folder:'not-an-id',title:'Field notes'});
unchanged(dir,initial);
state=await create(state);
const a=state.catalog.firstPage.notebookID;
assert.equal(state.catalog.firstPage.pageID,null);
// Restart between intent and the first page. The offer must recover the same notebook.
await h.close();
h=await start(dir);
state=await request(h);
assert.equal(state.catalog.firstPage.notebookID,a);
state=await first(state);
const a1=state.active;
assert.equal(state.catalog.book,a);
const aVisit=state.catalog.visit;
await refused({...attach(state),book:studio});
await refused({...attach(state),page:separate.active});
await refused({...attach(state),visit:studio});
if(staged){
  const props={notebookId:a,pageId:a1,visitId:aVisit,inkTool:'pen',penColor:'#23272c',penWidth:'3.35'};
  for(const fault of [{visitId:''},{notebookId:studio},{pageId:studio},{inkTool:'eraser'},{penColor:'#0000ff'},{penWidth:'4'}]){
    await refused({test:'attach',props:{...props,...fault}});
  }
  assert.equal(await h.later({test:'changes'}),0);
}
await rejectAction(state);
state=await mounted(state,'blank');
if(staged) assert.equal(await h.later({test:'changes'}),1);
const aStroke=await capture('A mark');
assert.equal(await save(aStroke),'1');
state=await request(h,state);
assert.equal(state.catalog.revision,'1');
const aBytes=readFileSync(file(dir,a,a1));
const late=back(state,serial+1);
const delayed=await route(state,'returnToLibrary');
const lateAck=h.ack;
assert.equal(lateAck.fromVisit,aVisit);
assert.equal(lateAck.action,'returnToLibrary');
assert.equal(lateAck.ok,true);
state=await request(h,delayed.confirmed);
assert.equal(state.catalog.recent,a);
state=await create(state,studio);
const b=state.catalog.firstPage.notebookID;
assert.notEqual(a,b);
assert.deepEqual(two(state).map(x=>x.title),['Field notes','Field notes']);
await rejectAction(state,{action:'openFirstPage',target:b,folder:''});
state=await mounted(await first(state,studio),'blank');
const b1=state.active;
assert.notEqual(a1,b1);
assert.equal(state.catalog.book,b);
assert.deepEqual(state.pages.map(p=>p.id),[b1]);
// Deliver a genuine older acknowledgement for the new operation. The bridge
// must decline it even if its shape, action and requested destination agree.
let delivered=0;
const staleAck=await answer('route',[++serial,state,'returnToLibrary','','',studio,''],null,null,{
  ...h,later(q){
    if(q.op!=='catalogAction') return h.later(q);
    delivered++;
    return lateAck;
  }
});
assert.equal(delivered,1);
assert.equal(staleAck.confirmed,null);
assert.deepEqual(await request(h,state),state);
assert.equal(await save(await capture('B mark')),'1');
state=await request(h,state);
const bBytes=readFileSync(file(dir,b,b1));
await h.close();
console.log('PASS fresh same-title books in root/Studio, first-page restart, exact owners and first saves');

// Add one neighbor using the real public reservation API, outside the app and with no open writer.
const b2=seed(dir,'append',b);
const neighbor=readFileSync(file(dir,b,b2));
const verifyOthers=()=>{
  assert.deepEqual(readFileSync(file(dir,a,a1)),aBytes);
  assert.deepEqual(readFileSync(file(dir,b,b2)),neighbor);
  assert.deepEqual(Object.entries(disk(dir)).filter(([p])=>!p.startsWith(storage)),defaultDisk);
};
h=await start(dir);
state=await request(h);
assert.equal(state.catalog.recent,b);
assert.equal(state.catalog.firstPage,null);
assert.deepEqual(state.catalog.positions.map(p=>[p.notebookID,p.pageID]),[[a,a1],[b,b1]]);
state=await mounted(await accept(state,'openNotebook',b,b1),'B mark');
assert.deepEqual(state.pages.map(p=>p.id),[b1,b2]);
if(staged){
  const before=disk(dir);
  const releases=await h.later({test:'revoke-on-decode'});
  assert.equal((await route(state,'openPage',b,b2)).confirmed,null);
  assert.equal(await h.later({test:'renew'}),releases+1);
  assert.deepEqual(await request(h,state),state);
  unchanged(dir,before);
  await h.later({test:'close-on-decode'});
  assert.equal((await route(state,'openPage',b,b2)).confirmed,null);
  await refused(read(state,'current',0));
  await h.close();
  assert.deepEqual(disk(dir),before,'lost attachment advanced the position before acknowledgement');
  h=await start(dir);
  state=await mounted(await accept(await request(h),'openNotebook',b,b1),'B mark');
  console.log('PASS lost view and session during archive validation refused without position advance');
}
const owner=state;
const beforeFaults=disk(dir);
await refused(late);
await refused({op:'state'});
for(const op of ['openPage','newPage','undo','redo','saveTool','retry']) await refused({op,page:a1});
for(const fields of [
  {book:a},{page:a1},{revision:'01'},{edit:a},{folder:studio},{fromVisit:aVisit},
  {action:'openPage',target:a,destination:a1},{action:'openPage',target:b,destination:a1},
  {action:'openPage',target:b,destination:'bad'},{action:'openPage',target:b,destination:'a'+b2.slice(1)},
  {action:'newPage'},{action:'useEraser'},{action:'undo'},{action:'redo'},
]) await rejectAction(state,fields);
await rejectAction(state,{},true);
await refused(read(state,'after',serial));
await refused(read(state,'before',serial));
assert.deepEqual(await request(h,state),owner);
unchanged(dir,beforeFaults);
const damagedPage=file(dir,b,b2);
renameSync(damagedPage,damagedPage+'.held');
for(const badFile of [false,true]){
  if(badFile) copyFileSync(file(dir,a,a1),damagedPage);
  const before=disk(dir);
  assert.equal((await route(state,'openPage',b,b2)).confirmed,null);
  assert.deepEqual(await request(h,state),owner);
  unchanged(dir,before);
}
renameSync(damagedPage+'.held',damagedPage);
unchanged(dir,beforeFaults);
// Valid PageStore record and correct UUID, but bytes refused by the test codec.
// A selected-page update before decoding would strand the user on this page.
execFileSync('python3',['-IB','-c',[
  'import plistlib,sys,pathlib',
  'p=pathlib.Path(sys.argv[1])',
  'obj=plistlib.loads(p.read_bytes())',
  'obj["ink"]=b"invalid archive"',
  'p.write_bytes(plistlib.dumps(obj,fmt=plistlib.FMT_BINARY))'
].join('\n'),damagedPage]);
const malformed=disk(dir);
const badOpen=await route(state,'openPage',b,b2);
assert.equal(badOpen.confirmed===null,true,'invalid archive advanced selection');
assert.deepEqual(await request(h,state),owner);
unchanged(dir,malformed);
writeFileSync(damagedPage,neighbor);
unchanged(dir,beforeFaults);
console.log('PASS bad owner/ID/record, absent page, late reply, wrong revision, replay, unsettled and tools refused without changes');

// A foreign physical duplicate must not grant membership in B.
copyFileSync(file(dir,a,a1),file(dir,b,a1));
const duplicate=disk(dir);
await rejectAction(state,{action:'openPage',target:b,destination:a1});
unchanged(dir,duplicate);
state=await mounted(await accept(state,'openPage',b,b2),'neighbor');
assert.deepEqual(state.pages.map(p=>p.id),[b1,b2]);
state=await mounted(await accept(state,'openPage',b,b1),'B mark');
assert.notEqual(state.catalog.visit,owner.catalog.visit);
await refused({test:'capture',ink:'stale',handle:0});
await refused({test:'detach',handle:0});
await refused(read(owner,'current',0));
await assert.rejects(request(h,owner));
assert.equal((await route(owner,'returnToLibrary')).confirmed,null);
verifyOthers();
console.log('PASS B1→B2→B1 using actual Pages UUIDs, no orphan adoption or old callback retarget');

// A new capture invalidates the previous read and any issued save.
await h.later(read(state,'before',++serial));
const oldEdit=await capture('superseded');
const edit=await capture('newer B');
await refused(back(state,serial));
await assert.rejects(save(oldEdit),/receiver refused/);
await assert.rejects(save(edit,0),/receiver refused/);
await refused({test:'detach'});
state=await request(h,state);
assert.equal(state.catalog.edit,edit);
assert.equal(state.dirty,true);
assert.equal(state.failed,false);
const bookDir=join(data,b);
const mode=statSync(bookDir).mode & 0o777;
const rootUser=process.getuid()===0;
const target=file(dir,b,b1);
// Root can ignore mode bits. Use an invalid file type in that case.
if(rootUser){
  renameSync(target,target+'.held');
  mkdirSync(target);
}else chmodSync(bookDir,0o500);
const held=disk(dir);
try{
  await assert.rejects(save(edit),/receiver refused/);
  state=await request(h,state);
  assert.equal(state.failed,true);
  assert.equal(state.dirty,true);
  assert.equal(state.catalog.revision,'1');
  assert.equal(state.catalog.edit,edit);
  await start(dir,false); // no new receiver while this writer holds a refused save
  unchanged(dir,held);
  assert.equal((await route(state,'openPage',b,b2)).confirmed,null);
  assert.equal((await route(state,'returnToLibrary')).confirmed,null);
  await rejectAction(state,{action:'openPage',target:b,destination:b2});
  await rejectAction(state);
  assert.equal((await route(state,'retry',b,b1)).confirmed,null);
  unchanged(dir,held);
}finally{
  if(rootUser){
    rmdirSync(target);
    renameSync(target+'.held',target);
  }else chmodSync(bookDir,mode);
}
assert.deepEqual(readFileSync(target),bBytes);
const failed=state;
const retry={action:'retry',target:b,destination:b1};
if(staged){
  const beforeRemount=disk(dir);
  const dead=await h.later({test:'retire'}).catch(()=>assert.fail('retired canvas stranded the failed edit'));
  state=await request(h,state);
  assert.deepEqual(state,{...failed,canvasMounted:false,visibleStrokeCount:0});
  await refused({test:'retire',handle:dead});
  await refused({test:'capture',handle:dead,ink:'late before replacement'});
  await assert.rejects(save(edit,dead),/receiver refused/);
  await rejectAction(state,retry,true);
  await refused({...attach(state),book:a});
  await refused({...attach(state),page:b2});
  await refused({...attach(state),visit:owner.catalog.visit});
  state=await mounted(state,'newer B');
  assert.equal(state.catalog.edit,edit);
  assert.equal(state.catalog.visit,failed.catalog.visit);
  assert.equal(state.failed,true);
  await refused({test:'retire',handle:dead});
  await refused({test:'capture',handle:dead,ink:'late after replacement'});
  await assert.rejects(save(edit,dead),/receiver refused/);
  await refused(attach(state));
  unchanged(dir,beforeRemount);
  console.log('PASS failed edit recovered only by a fresh matching surface, retired callbacks and unfenced Retry refused');
}
await rejectAction(failed,{...retry,edit:oldEdit});
const priorRetry=disk(dir);
state=await accept(state,'retry',b,b1);
assert.equal(state.catalog.visit,failed.catalog.visit);
assert.equal(state.catalog.revision,'2');
assert.equal(state.dirty,false);
assert.equal(state.failed,false);
assert.equal(state.catalog.edit,'');
await refused({...back(failed,serial),...retry});
await assert.rejects(save(edit),/receiver refused/);
assert.equal((await route(failed,'retry',b,b1)).confirmed,null);
const postRetry=disk(dir);
assert.deepEqual(Object.keys(postRetry),Object.keys(priorRetry));
assert.deepEqual(Object.keys(postRetry).filter(k=>postRetry[k]!==priorRetry[k]),[target.slice(dir.length+1)]);
verifyOthers();
await h.close();
console.log('PASS superseded edit refused, failed save and retry changed nothing, exact Retry changed only B1 once');

// Two new processes prove editable durable revision and position, independently of caller state.
h=await start(dir);
state=await mounted(await accept(await request(h),'openNotebook',b,b1),'newer B');
assert.equal(state.catalog.revision,'2');
assert.equal(await save(await capture('B after restart')),'3');
state=await request(h,state);
state=await mounted(await accept(state,'openPage',b,b2),'neighbor');
await h.close();
h=await start(dir);
state=await request(h);
assert.equal(state.catalog.positions.find(p=>p.notebookID===b).pageID,b2);
const beforeStale=disk(dir);
await rejectAction(state,{action:'openNotebook',target:b,destination:b1});
unchanged(dir,beforeStale);
state=await mounted(await accept(state,'openNotebook',b,b2),'neighbor');
state=await mounted(await accept(state,'openPage',b,b1),'B after restart');
assert.equal(state.catalog.revision,'3');
const bAgain=state;
state=await accept(state,'returnToLibrary');
state=await mounted(await accept(state,'openNotebook',a,a1),'A mark');
assert.equal(state.catalog.revision,'1');
await assert.rejects(request(h,bAgain));
await refused({...back(bAgain,serial),action:'openPage',target:b,destination:b2});
assert.equal((await request(h,state)).catalog.book,a);
verifyOthers();
const healthy=disk(dir);
const invalid=await capture('invalid archive');
await assert.rejects(save(invalid),/receiver refused/);
state=await request(h,state);
assert.equal(state.failed,true);
assert.equal(state.catalog.edit,invalid);
assert.equal((await route(state,'retry',a,a1)).confirmed,null);
await rejectAction(state);
unchanged(dir,healthy);
if(staged){
  await h.later({test:'closed'});
  await refused(read(state,'current',0));
  await assert.rejects(save(invalid),/receiver refused/);
  await refused({op:'state'});
  unchanged(dir,healthy);
}
await h.close();
h=await start(dir);
state=await mounted(await accept(await request(h),'openNotebook',a,a1),'A mark');
assert.equal(state.catalog.revision,'1');
await h.close();
unchanged(dir,healthy);
console.log('PASS invalid save and Retry preserved all files, process restart saw the last acknowledged revision');
console.log('PASS two cold reopens, saved Page 2, re-edit B1, untouched A and B2 and default, late B refused under A');

// Refuse boot on duplicate page identity or unreadable history, never migrate/fallback.
const damaged=join(data,'folio-library.plist');
const clean=readFileSync(damaged);
execFileSync('python3',['-IB','-c',[
  'import plistlib,sys,pathlib',
  'p=pathlib.Path(sys.argv[1])',
  'obj=plistlib.loads(p.read_bytes())',
  'a,b=[row for row in obj["items"] if row["kind"]=="notebook"]',
  'b["pageIDs"].append(a["pageIDs"][0])',
  'p.write_bytes(plistlib.dumps(obj))'
].join('\n'),damaged]);
const conflict=disk(dir);
await start(dir,false);
unchanged(dir,conflict);
writeFileSync(damaged,clean);
writeFileSync(join(data,'reading-positions.plist'),'not a position');
const unreadable=disk(dir);
await start(dir,false);
unchanged(dir,unreadable);
console.log('PASS duplicate catalog ownership and corrupt positions rejected on startup without fallback');
