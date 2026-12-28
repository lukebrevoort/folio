import {expect, test} from 'bun:test';
import {fileNotebook} from '../fileNotebook.ts';

const [visit,book,page,folder,nextVisit] = Array.from({length:5},()=>crypto.randomUUID());
const args = [visit,book,page,'','Dynamics','folder',folder];
const send = (a,later) => fileNotebook(a,null,null,{available:true,later});
const accepted = receipt => ({ok:true,error:'',receipt,nextVisit});

test('three explicit destinations use the original source and page',async()=>{
  for (const [from,to,value] of [['','folder',folder],[folder,'root',''],[folder,'new','Studio']]) {
    const sent=[];
    const response=await send([visit,book,page,from,'Dynamics',to,value],req=>{
      sent.push(req);
      return accepted(req);
    });
    expect(response).toEqual({ok:true,error:''});
    expect(sent).toEqual([{op:'fileNotebook',visit,book,page,folder:from,title:'Dynamics',destination:to,value}]);
  }
});

test('no missing or ambiguous control reaches the writer',async()=>{
  let calls=0;
  for(const input of [args.slice(1),[...args,'unused'],...['bad','bad','bad','bad',' ','missing','bad'].map(
      (v,i)=>args.with(i,v)),args.with(5,'root'),args.with(5,'new').with(6,' '),args.with(3,null)]) {
    expect((await send(input,req=>{calls++;return accepted(req)})).ok).toBe(false);
  }
  expect((await fileNotebook(args,null,null,null)).ok).toBe(false);
  expect(calls).toBe(0);
});

test('old visit, wrong edit, refusal and missing receipt cannot become successful filing',async()=>{
  for(const bad of [
    req=>({...accepted(req),nextVisit:visit.toUpperCase()}), req=>({...accepted(req),nextVisit:0}),
    req=>accepted({...req,folder}),req=>accepted({...req,page:book}),req=>accepted({...req,title:'Other'}),
    req=>accepted({...req,book:page}),req=>accepted({...req,extra:true}),req=>accepted({...req,value:'Studio'}),
    ()=>({ok:true,error:''}),()=>({ok:false,error:'provider detail'}),()=>{throw Error('provider detail')}
  ]) {
    const result=await send(args,bad);
    expect(result.ok).toBe(false);
    expect(result.error).not.toContain('provider detail');
  }
});

test('standalone folder commands bind exact visits and never carry a notebook',async()=>{
  for(const [destination,id] of [['createFolder',''],['renameFolder',folder]]) {
    const fields=[visit,'','',id,'Studio',destination,''];
    const packet={op:'fileNotebook',visit,folder:id,title:'Studio',destination};
    expect((await send(fields,r=>{expect(r).toEqual(packet);return accepted(r)})).ok).toBe(true);
    expect((await send(fields,r=>accepted({...r,folder:book}))).ok).toBe(false);
    let calls=0;
    for(const bad of [fields.with(1,book),fields.with(2,page),fields.with(3,id?'':folder),fields.with(6,'x')]){
      expect((await send(bad,r=>{calls++;return accepted(r)})).ok).toBe(false);
    }
    expect(calls).toBe(0);
  }
});
