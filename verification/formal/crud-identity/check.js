"use strict";
// Deterministic acceptance model: Pages policy plus explicitly proposed extensions.
const cp=x=>JSON.parse(JSON.stringify(x));
function canonical(x){
 if(Array.isArray(x))return x.map(canonical);
 if(x&&typeof x==="object")return Object.fromEntries(Object.keys(x).sort().map(k=>[k,canonical(x[k])]));
 return x;
}
const eq=(a,b)=>JSON.stringify(canonical(a))===JSON.stringify(canonical(b));
function seed(){return {generation:0,visit:0,trashSerial:0,reserved:[],next:10,folders:{F:"Studio"},books:{B:{title:"Notes",folder:"F",order:["p","q","r","s","t"]},C:{title:"Notes",folder:null,order:["z"]}},pages:{p:{ink:[1]},q:{ink:[2]},r:{ink:[3]},s:{ink:[4]},t:{ink:[5]},z:{ink:[9]}},active:"p",trash:null,exports:[],writes:0};}
function selected(s,ids){if(new Set(ids).size!==ids.length||ids.some(id=>!s.books.B.order.includes(id)))throw Error("selection");return s.books.B.order.filter(id=>ids.includes(id));}
function apply(s,a,mutant=""){
 const n=cp(s);
 if(["duplicate","delete","export"].includes(a.op)&&(!a.ids||!a.ids.length))return n;
 if(a.visit!==undefined&&a.visit!==s.visit&&mutant!=="visit")return n;
 if(a.book!==undefined&&!s.books[a.book])return n;
 if(["reorder","duplicate","delete"].includes(a.op)&&s.trash&&mutant!=="pendingTrash")return n;
 if(["duplicate","delete","export"].includes(a.op)&&
    (new Set(a.ids).size!==a.ids.length||a.ids.some(id=>!s.books.B.order.includes(id))))return n;
 if(a.generation!==undefined&&a.generation!==s.generation&&mutant!=="stale")return n;
 if((a.cancel||a.fail)&&mutant!=="partial")return n;
 switch(a.op){
 case "rename":n.books[a.book].title=a.title;break;
 case "move":if(a.folder!==null&&!n.folders[a.folder])return n;n.books[a.book].folder=a.folder;break;
 case "folder":if(n.folders[a.id])return n;n.folders[a.id]=a.title;break;
 case "renameFolder":if(!n.folders[a.id])return n;n.folders[a.id]=a.title;break;
 case "deleteFolder":if(!n.folders[a.id])return n;if(Object.values(n.books).some(b=>b.folder===a.id))return n;delete n.folders[a.id];break;
 case "book":if(n.books[a.id])return n;n.books[a.id]={title:a.title,folder:null,order:[]};break;
 case "deleteBook":if(!n.books[a.id]||n.books[a.id].order.length)return n;delete n.books[a.id];break;
 case "reorder":if(!eq([...a.ids].sort(),[...s.books.B.order].sort())||
   (a.ids[0]!==s.books.B.order[0]&&mutant!=="first"))return n;n.books.B.order=cp(a.ids);break;
 case "duplicate":{
  const ids=selected(s,a.ids), targets=a.targets||ids.map((_,i)=>"d"+(s.next+i));
  if(targets.length!==ids.length||new Set(targets).size!==targets.length||
     targets.some(id=>Object.hasOwn(s.pages,id)||(s.trash&&Object.hasOwn(s.trash.payloads,id))||
       (s.reserved.includes(id)&&mutant!=="reserved")))return n;
  for(let i=0;i<ids.length;i++){
   const id=ids[i],fresh=mutant==="duplicateID"?id:targets[i];
   n.pages[fresh]=mutant==="alias"?s.pages[id]:cp(s.pages[id]);
   n.books.B.order.splice(n.books.B.order.indexOf(id)+1,0,fresh);
  }n.next+=ids.length;break;
 }
 case "delete":{
  const ids=selected(s,a.ids);
  if((ids.includes(s.active)&&mutant!=="active")||
     (ids.includes(s.books.B.order[0])&&mutant!=="first"))return n;
  const remaining=s.books.B.order.filter(id=>!ids.includes(id));
  n.trash={book:"B",generation:++n.trashSerial,original:cp(s.books.B.order),
   remaining:cp(remaining),payloads:Object.fromEntries(ids.map(id=>[id,cp(s.pages[id])]))};
  for(const id of ids)delete n.pages[id];n.books.B.order=remaining;break;
 }
 case "recover":{
  const t=s.trash;
  if(!t||a.book!==t.book||a.visit!==s.visit&&mutant!=="visit"||
     a.trashGeneration!==t.generation&&mutant!=="trashGeneration"||
     !eq(s.books.B.order,t.remaining)&&mutant!=="remaining")return n;
  if(Object.keys(t.payloads).some(id=>Object.hasOwn(s.pages,id)))return n;
  Object.assign(n.pages,cp(t.payloads));
  n.books.B.order=mutant==="append"?[...s.books.B.order,...Object.keys(t.payloads)]:cp(t.original);
  if(mutant==="recoverID")n.books.B.order[n.books.B.order.indexOf(Object.keys(t.payloads)[0])]="wrong";
  n.trash=null;break;
 }
 case "navigate":if(!n.books.B.order.includes(a.page))return n;n.pages[s.active]=cp(a.saved);n.active=a.page;break;
 case "export":{const ids=mutant==="exportOrder"?cp(a.ids):selected(s,a.ids);n.exports.push(ids.map(id=>({id,payload:cp(s.pages[id])})));return n;}
 default:throw Error("unknown operation");
 }
 if(eq(n,s))return n;
 n.generation++;n.visit++;n.writes++;
 if(mutant==="neighbor")n.pages.z.ink=[0];
 return n;
}
function recovery(s){return {op:"recover",book:"B",visit:s.visit,trashGeneration:s.trash?.generation};}
function reopen(s){const n=cp(s);n.visit++;return n;}
function run(mutant=""){
 const results=[];const test=(name,f)=>{try{f();results.push({name,pass:true});}catch(e){results.push({name,pass:false,error:e.message});}};
 const ok=(x,m)=>{if(!x)throw Error(m);};
 test("same titles rename/move retain IDs and content",()=>{let s=seed(),bytes=cp(s.pages);s=apply(s,{op:"rename",book:"B",title:"Changed"},mutant);s=apply(s,{op:"move",book:"B",folder:null},mutant);ok(s.books.C.title==="Notes"&&eq(s.pages,bytes)&&s.books.B.order[0]==="p","identity/neighbor");});
 test("folder and empty notebook CRUD",()=>{let s=seed();const original=cp(s);s=apply(s,{op:"deleteFolder",id:"F"},mutant);ok(eq(s,original),"nonempty folder removed");s=apply(s,{op:"move",book:"B",folder:null},mutant);s=apply(s,{op:"renameFolder",id:"F",title:"New"},mutant);s=apply(s,{op:"deleteFolder",id:"F"},mutant);s=apply(s,{op:"folder",id:"G",title:"Studio"},mutant);s=apply(s,{op:"book",id:"D",title:"Notes"},mutant);s=apply(s,{op:"deleteBook",id:"D"},mutant);ok(!s.folders.F&&s.folders.G&&!s.books.D,"CRUD");ok(eq(s.pages.z,original.pages.z),"neighbor");});
 test("reorder preserves active and all payloads",()=>{const s=seed(),n=apply(s,{op:"reorder",ids:["p","t","r","s","q"]},mutant);ok(n.active==="p"&&eq(n.pages,s.pages)&&eq(n.books.B.order,["p","t","r","s","q"]),"reorder");});
 test("duplicate creates isolated new identity",()=>{const s=seed(),n=apply(s,{op:"duplicate",ids:["q"]},mutant);ok(new Set(n.books.B.order).size===6&&eq(n.pages.d10,s.pages.q),"fresh identity");n.pages.d10.ink.push(8);ok(eq(n.pages.q,s.pages.q)&&eq(n.pages.z,s.pages.z),"deep copy/neighbor");});
 test("nonadjacent recovery restores exact original positions",()=>{
  const s=seed();let n=apply(s,{op:"delete",ids:["s","q"]},mutant);
  ok(eq(n.books.B.order,["p","r","t"])&&!n.pages.q&&eq(n.trash.payloads.q,s.pages.q),"delete");
  n=apply(n,recovery(n),mutant);
  ok(eq(n.books.B.order,s.books.B.order)&&eq(n.pages,s.pages),"original positions");
 });
 test("active delete refuses without fallback",()=>{const s=seed();ok(eq(apply(s,{op:"delete",ids:["p"]},mutant),s),"implicit fallback");});
 for(const flag of ["cancel","fail"])test(flag+" navigation leaves draft snapshot and location unchanged",()=>{const s=seed();ok(eq(apply(s,{op:"navigate",page:"q",saved:{ink:[7]},[flag]:true},mutant),s),"partial transaction");});
 test("accepted save-before-navigation changes only origin and selection",()=>{const s=seed(),n=apply(s,{op:"navigate",page:"q",saved:{ink:[7]}},mutant);ok(n.active==="q"&&eq(n.pages.p,{ink:[7]})&&eq(n.pages.q,s.pages.q)&&eq(n.pages.z,s.pages.z)&&n.writes===1,"atomic success");});
 test("stale selection never retargets, fresh works",()=>{const s=seed(),request={op:"delete",ids:["q"],generation:0};let n=apply(s,{op:"reorder",ids:["p","t","r","s","q"]},mutant);ok(eq(apply(n,request,mutant),n),"stale mutation");ok(!apply(n,{...request,generation:n.generation},mutant).pages.q,"fresh refused");});
 test("selected export resolves book order, immutable, read only",()=>{const s=seed();let n=apply(s,{op:"export",ids:["r","p"]},mutant);ok(eq(n.exports[0],[{id:"p",payload:s.pages.p},{id:"r",payload:s.pages.r}]),"export identity/order");ok(n.writes===0&&eq(n.pages,s.pages),"export write");const snapshot=cp(n.exports);n=apply(n,{op:"navigate",page:"q",saved:{ink:[7]}},mutant);n=apply(n,{op:"reorder",ids:["p","r","q","s","t"]},mutant);ok(eq(n.exports,snapshot),"snapshot mutated");});
 test("failed export does not publish",()=>{const s=seed();ok(eq(apply(s,{op:"export",ids:["q"],fail:true},mutant),s),"failed publication");});
 test("serialized reopen preserves live and deleted identity",()=>{let s=apply(seed(),{op:"reorder",ids:["p","t","r","s","q"]},mutant);s=apply(s,{op:"delete",ids:["q"]},mutant);const reopened=reopen(s);ok(eq(reopened.pages,s.pages)&&eq(reopened.trash,s.trash)&&reopened.writes===s.writes,"reopen");const n=apply(reopened,recovery(reopened),mutant);ok(eq(n.books.B.order,["p","t","r","s","q"])&&eq(n.pages.q,{ink:[2]})&&eq(n.pages.z,{ink:[9]}),"reopen recovery");});
 test("empty selected operations refuse with no effect",()=>{for(const op of ["duplicate","delete","export"]){const s=seed();ok(eq(apply(s,{op,ids:[]},mutant),s),"empty selection changed state");}});

 test("active nonfirst and first-page identity protected",()=>{
  const s=seed();s.active="r";
  ok(eq(apply(s,{op:"delete",ids:["r"]},mutant),s),"active delete");
  ok(eq(apply(s,{op:"delete",ids:["p"]},mutant),s),"first delete");
  ok(eq(apply(s,{op:"reorder",ids:["q","p","r","s","t"]},mutant),s),"first reorder");
 });
 test("restore rejects wrong book, visit and trash generation",()=>{
  const s=apply(seed(),{op:"delete",ids:["q"]},mutant),a=recovery(s);
  for(const changed of [{book:"C"},{visit:s.visit-1},{trashGeneration:a.trashGeneration-1}])
   ok(eq(apply(s,{...a,...changed},mutant),s),"stale restore "+JSON.stringify(changed));
  ok(eq(apply(reopen(s),a,mutant),reopen(s)),"old visit after reopen");
  ok(apply(reopen(s),recovery(reopen(s)),mutant).trash===null,"fresh reopen restore refused");
 });
 test("restore refuses changed remaining order",()=>{
  const s=apply(seed(),{op:"delete",ids:["q","s"]},mutant);
  s.books.B.order=["p","t","r"]; // adversarial fixture: another owner's intervening order
  ok(eq(apply(s,recovery(s),mutant),s),"overwrites intervening order");
 });
 test("pending trash blocks structural changes",()=>{
  const s=apply(seed(),{op:"delete",ids:["q"]},mutant);
  for(const a of [{op:"reorder",ids:["p","t","r","s"]},{op:"duplicate",ids:["r"]},{op:"delete",ids:["s"]}])
   ok(eq(apply(s,a,mutant),s),"structural edit while trash pending");
 });
 test("copy reserves fresh IDs and deep-copies ink and paper",()=>{
  const s=seed();s.pages.q.paper={sample:[7]};s.reserved=["held"];
  for(const target of ["held","p"])
   ok(eq(apply(s,{op:"duplicate",ids:["q"],targets:[target]},mutant),s),"reserved/live collision");
  const n=apply(s,{op:"duplicate",ids:["q"],targets:["fresh"]},mutant);
  ok(eq(n.pages.fresh,s.pages.q)&&eq(n.reserved,["held"]),"fresh copy");
  n.pages.fresh.ink.push(6);n.pages.fresh.paper.sample.push(8);
  ok(eq(s.pages.q,{ink:[2],paper:{sample:[7]}})&&eq(n.pages.q,s.pages.q),"independent copy");
 });
 test("duplicate candidate set refuses repeated target IDs",()=>{
  const s=seed();ok(eq(apply(s,{op:"duplicate",ids:["q","r"],targets:["x","x"]},mutant),s),"repeated targets");
 });
 test("empty folders valid and noops do not advance counters",()=>{
  let s=apply(seed(),{op:"folder",id:"E",title:"Empty"},mutant);
  ok(s.folders.E==="Empty"&&!Object.values(s.books).some(b=>b.folder==="E")&&s.writes===1,"empty folder creation");
  for(const a of [{op:"folder",id:"E",title:"Empty"},{op:"renameFolder",id:"E",title:"Empty"},
   {op:"rename",book:"B",title:"Notes"},{op:"move",book:"B",folder:"F"},
   {op:"reorder",ids:s.books.B.order},{op:"deleteFolder",id:"missing"},{op:"deleteBook",id:"missing"}])
   ok(eq(apply(s,a,mutant),s),"noop advanced state");
 });
 test("unknown and repeated selected IDs refuse",()=>{
  for(const ids of [["q","q"],["foreign"]])for(const op of ["duplicate","delete","export"]){
   const s=seed();ok(eq(apply(s,{op,ids},mutant),s),"invalid selection");
  }
 });
 return results;
}
const good=run();if(good.some(x=>!x.pass))throw Error(JSON.stringify(good));
const mutants=Object.fromEntries(["stale","partial","duplicateID","recoverID","exportOrder","neighbor","append","visit","trashGeneration","remaining","pendingTrash","first","active","reserved","alias"].map(m=>{const failures=run(m).filter(x=>!x.pass);if(!failures.length)throw Error("survivor "+m);return [m,failures];}));
console.log(JSON.stringify({positive:good.length,mutants},null,2));
