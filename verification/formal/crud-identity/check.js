"use strict";
// Deterministic proposed acceptance contract; not product implementation.
const cp=x=>JSON.parse(JSON.stringify(x)), eq=(a,b)=>JSON.stringify(a,sortKeys(a))===JSON.stringify(b,sortKeys(b));
function sortKeys(x){const keys=new Set();JSON.stringify(x,(k,v)=>{keys.add(k);return v;});return [...keys].sort();}
function seed(){return {generation:0,next:10,folders:{F:"Studio"},books:{B:{title:"Notes",folder:"F",order:["p","q","r"]},C:{title:"Notes",folder:null,order:["z"]}},pages:{p:{ink:[1]},q:{ink:[2]},r:{ink:[3]},z:{ink:[9]}},active:"p",trash:{},exports:[],writes:0};}
function selected(s,ids){if(new Set(ids).size!==ids.length||ids.some(id=>!s.books.B.order.includes(id)))throw Error("selection");return s.books.B.order.filter(id=>ids.includes(id));}
function apply(s,a,mutant=""){
 const n=cp(s);
 if(["duplicate","delete","recover","export"].includes(a.op)&&!a.ids.length)return n;
 if(a.generation!==undefined&&a.generation!==s.generation&&mutant!=="stale")return n;
 if((a.cancel||a.fail)&&mutant!=="partial")return n;
 switch(a.op){
 case "rename":n.books[a.book].title=a.title;break;
 case "move":if(a.folder!==null&&!n.folders[a.folder])return n;n.books[a.book].folder=a.folder;break;
 case "folder":if(n.folders[a.id])return n;n.folders[a.id]=a.title;break;
 case "renameFolder":if(!n.folders[a.id])return n;n.folders[a.id]=a.title;break;
 case "deleteFolder":if(Object.values(n.books).some(b=>b.folder===a.id))return n;delete n.folders[a.id];break;
 case "book":if(n.books[a.id])return n;n.books[a.id]={title:a.title,folder:null,order:[]};break;
 case "deleteBook":if(!n.books[a.id]||n.books[a.id].order.length)return n;delete n.books[a.id];break;
 case "reorder":if(!eq([...a.ids].sort(),[...s.books.B.order].sort()))return n;n.books.B.order=cp(a.ids);break;
 case "duplicate":{const ids=selected(s,a.ids);for(const id of ids){const fresh=mutant==="duplicateID"?id:"d"+n.next++;n.pages[fresh]=cp(s.pages[id]);const at=n.books.B.order.indexOf(id);n.books.B.order.splice(at+1,0,fresh);}break;}
 case "delete":{const ids=selected(s,a.ids);if(ids.includes(s.active))return n;for(const id of ids){n.trash[id]=cp(n.pages[id]);delete n.pages[id];}n.books.B.order=n.books.B.order.filter(id=>!ids.includes(id));break;}
 case "recover":if(a.ids.some(id=>!n.trash[id]||n.pages[id]))return n;
  for(const id of Object.keys(s.trash).filter(id=>a.ids.includes(id))){n.pages[id]=cp(n.trash[id]);delete n.trash[id];n.books.B.order.push(mutant==="recoverID"?"wrong":id);}break;
 case "navigate":if(!n.books.B.order.includes(a.page))return n;n.pages[s.active]=cp(a.saved);n.active=a.page;break;
 case "export":{const ids=mutant==="exportOrder"?cp(a.ids):selected(s,a.ids);n.exports.push(ids.map(id=>({id,payload:cp(s.pages[id])})));return n;}
 default:throw Error("unknown operation");
 }
 n.generation++;n.writes++;
 if(mutant==="neighbor")n.pages.z.ink=[0];
 return n;
}
function run(mutant=""){
 const results=[];const test=(name,f)=>{try{f();results.push({name,pass:true});}catch(e){results.push({name,pass:false,error:e.message});}};
 const ok=(x,m)=>{if(!x)throw Error(m);};
 test("same titles rename/move retain IDs and content",()=>{let s=seed(),bytes=cp(s.pages);s=apply(s,{op:"rename",book:"B",title:"Changed"},mutant);s=apply(s,{op:"move",book:"B",folder:null},mutant);ok(s.books.C.title==="Notes"&&eq(s.pages,bytes)&&s.books.B.order[0]==="p","identity/neighbor");});
 test("folder and empty notebook CRUD",()=>{let s=seed();const original=cp(s);s=apply(s,{op:"deleteFolder",id:"F"},mutant);ok(eq(s,original),"nonempty folder removed");s=apply(s,{op:"move",book:"B",folder:null},mutant);s=apply(s,{op:"renameFolder",id:"F",title:"New"},mutant);s=apply(s,{op:"deleteFolder",id:"F"},mutant);s=apply(s,{op:"folder",id:"G",title:"Studio"},mutant);s=apply(s,{op:"book",id:"D",title:"Notes"},mutant);s=apply(s,{op:"deleteBook",id:"D"},mutant);ok(!s.folders.F&&s.folders.G&&!s.books.D,"CRUD");ok(eq(s.pages.z,original.pages.z),"neighbor");});
 test("reorder preserves active and all payloads",()=>{const s=seed(),n=apply(s,{op:"reorder",ids:["r","p","q"]},mutant);ok(n.active==="p"&&eq(n.pages,s.pages)&&eq(n.books.B.order,["r","p","q"]),"reorder");});
 test("duplicate creates isolated new identity",()=>{const s=seed(),n=apply(s,{op:"duplicate",ids:["q"]},mutant);ok(new Set(n.books.B.order).size===4&&eq(n.pages.d10,s.pages.q),"fresh identity");n.pages.d10.ink.push(8);ok(eq(n.pages.q,s.pages.q)&&eq(n.pages.z,s.pages.z),"deep copy/neighbor");});
 test("delete and explicit recover exact IDs and order",()=>{const s=seed();let n=apply(s,{op:"delete",ids:["r","q"]},mutant);ok(eq(n.books.B.order,["p"])&&!n.pages.q&&eq(n.trash.q,s.pages.q),"delete");n=apply(n,{op:"recover",ids:["q","r"]},mutant);ok(eq(n.books.B.order,["p","q","r"])&&eq(n.pages,s.pages),"recover identity");});
 test("active delete refuses without fallback",()=>{const s=seed();ok(eq(apply(s,{op:"delete",ids:["p"]},mutant),s),"implicit fallback");});
 for(const flag of ["cancel","fail"])test(flag+" navigation leaves draft snapshot and location unchanged",()=>{const s=seed();ok(eq(apply(s,{op:"navigate",page:"q",saved:{ink:[7]},[flag]:true},mutant),s),"partial transaction");});
 test("accepted save-before-navigation changes only origin and selection",()=>{const s=seed(),n=apply(s,{op:"navigate",page:"q",saved:{ink:[7]}},mutant);ok(n.active==="q"&&eq(n.pages.p,{ink:[7]})&&eq(n.pages.q,s.pages.q)&&eq(n.pages.z,s.pages.z)&&n.writes===1,"atomic success");});
 test("stale selection never retargets, fresh works",()=>{const s=seed(),request={op:"delete",ids:["q"],generation:0};let n=apply(s,{op:"reorder",ids:["r","p","q"]},mutant);ok(eq(apply(n,request,mutant),n),"stale mutation");ok(!apply(n,{...request,generation:n.generation},mutant).pages.q,"fresh refused");});
 test("selected export resolves book order, immutable, read only",()=>{const s=seed();let n=apply(s,{op:"export",ids:["r","p"]},mutant);ok(eq(n.exports[0],[{id:"p",payload:s.pages.p},{id:"r",payload:s.pages.r}]),"export identity/order");ok(n.writes===0&&eq(n.pages,s.pages),"export write");const snapshot=cp(n.exports);n=apply(n,{op:"navigate",page:"q",saved:{ink:[7]}},mutant);n=apply(n,{op:"reorder",ids:["r","q","p"]},mutant);ok(eq(n.exports,snapshot),"snapshot mutated");});
 test("failed export does not publish",()=>{const s=seed();ok(eq(apply(s,{op:"export",ids:["q"],fail:true},mutant),s),"failed publication");});
 test("serialized reopen preserves live and deleted identity",()=>{let s=apply(seed(),{op:"reorder",ids:["r","p","q"]},mutant);s=apply(s,{op:"delete",ids:["q"]},mutant);const reopened=JSON.parse(JSON.stringify(s));ok(eq(reopened,s),"reopen");const n=apply(reopened,{op:"recover",ids:["q"]},mutant);ok(eq(n.books.B.order,["r","p","q"])&&eq(n.pages.q,{ink:[2]})&&eq(n.pages.z,{ink:[9]}),"reopen recovery");});
 test("empty selected operations refuse with no effect",()=>{for(const op of ["duplicate","delete","recover","export"]){const s=seed();ok(eq(apply(s,{op,ids:[]},mutant),s),"empty selection changed state");}});
 return results;
}
const good=run();if(good.some(x=>!x.pass))throw Error(JSON.stringify(good));
const mutants=Object.fromEntries(["stale","partial","duplicateID","recoverID","exportOrder","neighbor"].map(m=>{const failures=run(m).filter(x=>!x.pass);if(!failures.length)throw Error("survivor "+m);return [m,failures];}));
console.log(JSON.stringify({positive:good.length,mutants},null,2));
