"use strict";
// Synthetic acceptance proposals; not product import execution.
const cp=x=>JSON.parse(JSON.stringify(x));
const eq=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
const seed=()=>({open:"B",active:"p",eligibility:{B:"writable",C:"writable"},visit:1,revision:0,writes:0,books:{B:["p","q"],C:["z"]},pages:{p:{ink:[1]},q:{ink:[2]},z:{ink:[9]}},source:{bytes:[7,8],sheets:[0,1],geometry:[{crop:[1,2,30,40],rotation:0},{crop:[2,1,40,30],rotation:90}]},trash:{},reserved:["held"]});
function request(s,destination){return {destination,visit:s.visit,revision:s.revision,writer:s.open,position:"afterActive",ids:["i0","i1"],source:cp(s.source)};}
function publish(s,a,m=""){
 const n=cp(s),d=a.destination;
 if((a.visit!==s.visit||a.revision!==s.revision||a.writer!==s.open)&&m!=="stale")return n;
 if(a.cancel||a.fail||a.saveRefused){if(m==="partial"){n.pages.leak={ink:[]};}return n;}
 if(!d||!["new","existing"].includes(d.kind)||d.kind==="existing"&&!s.books[d.book])return n;
 if(new Set(a.ids).size!==2||a.ids.some(id=>s.pages[id]||s.trash[id]||(s.reserved.includes(id)&&m!=="reserved")))return n;
 if(d.kind==="existing"&&m!=="eligibility"&&(d.book!==s.open||s.eligibility[d.book]!=="writable"))return n;
 const book=d.book;
 if(d.kind==="new"&&s.books[book])return n;
 const order=d.kind==="new"?[]:cp(s.books[book]);
 if(d.kind==="existing"&&(!["afterActive","end"].includes(a.position)||!order.includes(s.active)))return n;
 const slot=a.position==="end"?order.length:order.indexOf(s.active)+1;
 const records=a.ids.map((id,i)=>[id,{ink:[],source:cp(a.source.bytes),geometry:cp(a.source.geometry[i]),sheet:m==="sheet"?1-i:a.source.sheets[i]}]);
 for(const [id,p] of records)n.pages[id]=p;
 order.splice(d.kind==="new"?0:(m==="position"?0:slot),0,...a.ids);
 n.books[book]=order;n.visit++;n.revision++;n.writes++;
 if(m==="neighbor")n.pages.z.ink=[];
 if(m==="replace")n.pages.p.ink=[];
 return n;
}
// Abstract reconciliation selects a known complete snapshot; no I/O or fault injection.
function reconcile(original,committed,observed,m=""){
 if(eq(observed,original))return cp(original);
 if(eq(observed,committed)){
  const n=cp(committed);
  if(m==="repeat")n.books.B.push("i0","i1");
  return n;
 }
 return null;
}
function run(m=""){
 const failures=[];let count=0;
 function test(name,f){count++;try{f();}catch(e){failures.push(name+": "+e.message);}}
 const ok=(v,x)=>{if(!v)throw Error(x);};
 for(const destination of [{kind:"new",book:"N"},{kind:"existing",book:"B"}]){
 test(destination.kind+" accepts explicit target and retains neighbors",()=>{
 const s=seed(),a=request(s,destination),n=publish(s,a,m);
 ok(destination.kind!=="new"||eq(n.books.B,s.books.B),"original book order");
 ok(n.writes===1&&eq(n.pages.p,s.pages.p)&&eq(n.pages.q,s.pages.q)&&eq(n.pages.z,s.pages.z),"atomic content");
 ok(eq(n.books.C,s.books.C)&&eq(n.books[destination.book],destination.kind==="new"?["i0","i1"]:["p","i0","i1","q"]),"target order");
 ok(eq(n.pages.i0.source,[7,8])&&n.pages.i0.sheet===0&&n.pages.i1.sheet===1&&eq(n.pages.i1.geometry,a.source.geometry[1]),"provenance");
 a.source.bytes[0]=99;ok(n.pages.i0.source[0]===7,"immutable capture");
 n.pages.i0.ink.push(5);ok(n.pages.i1.ink.length===0,"independent identities");
 });
 for(const flag of ["cancel","fail","saveRefused"])test(destination.kind+" "+flag+" then fresh request",()=>{
 const s=seed(),a=request(s,destination);
 ok(eq(publish(s,{...a,[flag]:true},m),s),"partial publication");
 ok(publish(s,request(s,destination),m).writes===1,"fresh refused");
 });
 for(const delta of [{visit:0},{revision:9},{writer:"C"}])test(destination.kind+" stale "+JSON.stringify(delta),()=>{
 const s=seed();ok(eq(publish(s,{...request(s,destination),...delta},m),s),"stale admitted");
 });
 }
 test("invalid destination and reused IDs",()=>{const s=seed();for(const destination of [null,{kind:"existing",book:"absent"},{kind:"new",book:"B"}])ok(eq(publish(s,request(s,destination),m),s),"destination");ok(eq(publish(s,{...request(s,{kind:"new",book:"N"}),ids:["p","i1"]},m),s),"reused ID");});

 test("existing eligibility requires open writable Library notebook",()=>{
  for(const change of [{open:"C"},{eligibility:{B:"fixed",C:"writable"}},{eligibility:{B:"original",C:"writable"}}]){
   const s=Object.assign(seed(),change),a=request(s,{kind:"existing",book:"B"});
   ok(eq(publish(s,a,m),s),"ineligible destination");
  }
 });
 test("current C admits fresh owner and rejects stale B or parked B",()=>{
 const s=seed();s.open="C";s.active="z";
 const a=request(s,{kind:"existing",book:"C"}),n=publish(s,a,m);
 ok(eq(n.books.C,["z","i0","i1"])&&eq(n.books.B,s.books.B),"fresh C");
 ok(eq(publish(s,{...a,writer:"B"},m),s),"stale B writer");
 ok(eq(publish(s,{...a,destination:{kind:"existing",book:"B"}},m),s),"parked B");
 });
 test("after nonfirst active resolves current position",()=>{
 const s=seed();s.active="q";const n=publish(s,request(s,{kind:"existing",book:"B"}),m);
 ok(eq(n.books.B,["p","q","i0","i1"]),"nonfirst position");
 });
 test("after active and explicit end retain handwritten relative order",()=>{
  const s=seed();s.active="p";
  for(const position of ["afterActive","end"]){
   const n=publish(s,{...request(s,{kind:"existing",book:"B"}),position},m);
   ok(eq(n.books.B,position==="end"?["p","q","i0","i1"]:["p","i0","i1","q"]),"insertion position");
  }
  ok(eq(publish(s,{...request(s,{kind:"existing",book:"B"}),position:"beforeFirst"},m),s),"unknown position");
 });
 test("abstract recovery returns old or committed insertion exactly once",()=>{
  const old=seed(),committed=publish(old,request(old,{kind:"existing",book:"B"}),m);
  for(const observed of [old,committed]){
   const once=reconcile(old,committed,observed,m);
   ok(eq(once,observed),"recovery changed complete snapshot");
   ok(eq(reconcile(old,committed,once,m),once),"recovery not idempotent");
  }
  const mixed=cp(committed);mixed.books.B.pop();
  ok(reconcile(old,committed,mixed,m)===null,"partial snapshot accepted");
 });
 test("reserved candidate refuses without publication",()=>{const s=seed(),a=request(s,{kind:"new",book:"N"});a.ids=["held","i1"];ok(eq(publish(s,a,m),s),"reserved ID");});
 test("reopen and provenance through abstract organize/export",()=>{
 let s=publish(seed(),request(seed(),{kind:"existing",book:"B"}),m);
 const original=cp(s.pages.i0);s=cp(s);s.visit++;
 s.pages.copy=cp(s.pages.i0);s.books.B=["p","q","i1","copy","i0"];
 s.trash.i0=s.pages.i0;delete s.pages.i0;s.books.B.pop();
 const exported=s.books.B.filter(id=>["copy","i1"].includes(id)).map(id=>cp(s.pages[id]));
 ok(exported[0].sheet===1&&eq(exported[1],original),"export provenance");
 s.pages.i0=s.trash.i0;delete s.trash.i0;s.books.B.push("i0");
 ok(eq(s.pages.i0,original)&&eq(s.pages.p,{ink:[1]})&&eq(s.pages.z,{ink:[9]}),"reopen/restore");
 });
 return {count,failures};
}
const good=run();if(good.failures.length)throw Error(JSON.stringify(good));
const mutants={};for(const m of ["stale","partial","sheet","neighbor","replace","reserved","eligibility","position","repeat"]){const r=run(m);if(!r.failures.length)throw Error("surviving "+m);mutants[m]=r.failures;}
console.log(JSON.stringify({positive:good.count,mutants},null,2));
