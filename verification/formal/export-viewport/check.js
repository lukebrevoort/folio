"use strict";
const copy=x=>JSON.parse(JSON.stringify(x));
const eq=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
function initial(){return {page:"P1",pages:["P1"],visit:1,revision:1,ink:[{id:"a",points:[1,2]}],saved:true,fit:true,epoch:0,job:0,pending:null,out:[],writes:0};}
const token=s=>({page:s.page,visit:s.visit,epoch:s.epoch});

function step(s,a,m=""){
 const n=copy(s);
 if(a.token&&!eq(a.token,token(s))&&m!=="stale")return n;
 switch(a.kind){
 case "export":
  if(s.saved||m==="refused"){
   n.job++;n.pending={job:n.job,page:s.page,revision:s.revision,ink:copy(s.ink)};
  }break;
 case "finish":
  if(s.pending&&(a.job===s.pending.job||m==="completion")){
   n.out.push(m==="live"?{...s.pending,ink:copy(s.ink),page:s.page,revision:s.revision}:copy(s.pending));
   n.pending=null;
  }break;
 case "cancel":n.pending=null;break;
 case "edit":n.ink[0].points[0]=9;n.ink.push({id:"b",points:[3,4]});n.revision++;n.epoch++;n.writes++;break;
 case "refuse":n.saved=false;n.epoch++;break;
 case "zoom":case "pan":n.fit=false;n.epoch++;break;
 case "rotate":n.epoch++;break;
 case "fit":n.fit=true;n.epoch++;break;
 case "swipe":
  if(!s.saved||(!s.fit&&m!=="fitGuard")||!a.explicit||!a.single||!a.idle||!a.forward||!a.threshold)break;
  n.page="P"+(s.pages.length+1);n.pages.push(n.page);n.visit++;n.epoch++;n.revision=0;n.ink=[];n.writes++;break;
 }
 if(m==="viewport"&&["zoom","pan","rotate"].includes(a.kind))n.page="wrong";
 return n;
}
const swipe={kind:"swipe",explicit:true,single:true,idle:true,forward:true,threshold:true};
function run(m=""){
 const out=[];
 function check(name,fn){try{fn();out.push({name,ok:true});}catch(e){out.push({name,ok:false,error:e.message});}}
 function assert(x,msg){if(!x)throw Error(msg);}
 check("export -> edit -> swipe -> complete original job",()=>{
  let s=step(initial(),{kind:"export"},m),captured=copy(s.pending);
  s=step(s,{kind:"edit"},m);s=step(s,{...swipe,token:token(s)},m);
  const writes=s.writes;s=step(s,{kind:"finish",job:captured.job},m);
  assert(eq(s.out,[captured]),"immutable snapshot violated");assert(s.writes===writes,"export wrote");
 });
 check("refuse -> export -> finish has no publication",()=>{
  let s=step(initial(),{kind:"refuse"},m);s=step(s,{kind:"export"},m);s=step(s,{kind:"finish",job:1},m);
  assert(!s.pending&&!s.out.length&&!s.writes,"refused export published");
 });
 check("cancel -> new export -> old completion refused -> fresh completion accepted",()=>{
  let s=step(initial(),{kind:"export"},m);s=step(s,{kind:"cancel"},m);s=step(s,{kind:"export"},m);
  const before=copy(s);s=step(s,{kind:"finish",job:1},m);assert(eq(s,before),"stale completion");
  s=step(s,{kind:"finish",job:2},m);assert(s.out.length===1,"fresh completion blocked");
 });

 for(const kind of ["zoom","pan","rotate"])check(kind+" preserves document",()=>{
  const s=initial(),n=step(s,{kind},m);
  assert(eq([s.page,s.pages,s.revision,s.ink,s.writes],[n.page,n.pages,n.revision,n.ink,n.writes]),"document changed");
 });
 check("zoomed swipe refused -> fitted fresh swipe accepted -> duplicate refused",()=>{
  let s=step(initial(),{kind:"zoom"},m),before=copy(s);
  s=step(s,{...swipe,token:token(s)},m);assert(eq(s,before),"zoomed append");
  s=step(s,{kind:"fit"},m);const q={...swipe,token:token(s)};
  s=step(s,q,m);assert(s.pages.length===2&&s.page==="P2","fresh swipe blocked");
  before=copy(s);s=step(s,q,m);assert(eq(s,before),"duplicate append");
 });
 check("zoom -> return to fit rejects original swipe token",()=>{
  let s=initial();const q={...swipe,token:token(s)};
  s=step(s,{kind:"zoom"},m);s=step(s,{kind:"fit"},m);const before=copy(s);
  s=step(s,q,m);assert(eq(s,before),"interruption forgotten");
 });
 check("rotation rejects old export action; new action succeeds",()=>{
  let s=initial(),q={kind:"export",token:token(s)};
  s=step(s,{kind:"rotate"},m);const before=copy(s);s=step(s,q,m);
  assert(eq(s,before),"stale export admitted");
  s=step(s,{kind:"export",token:token(s)},m);s=step(s,{kind:"finish",job:s.job},m);
  assert(s.out.length===1,"fresh export blocked");
 });
 for(const field of ["explicit","single","idle","forward","threshold"])
  check("swipe missing "+field+" refuses",()=>{
   const s=initial();assert(eq(s,step(s,{...swipe,[field]:false,token:token(s)},m)),"invalid swipe accepted");
  });
 return out;
}
const good=run();if(good.some(x=>!x.ok))throw Error(JSON.stringify(good));
const mutants=Object.fromEntries(["live","refused","completion","viewport","fitGuard","stale"].map(m=>{
 const bad=run(m).filter(x=>!x.ok);if(!bad.length)throw Error("surviving mutant "+m);return [m,bad];
}));
console.log(JSON.stringify({passed:good.length,mutants},null,2));
