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

test('new root notebook carries only the title, visit and explicit root identity',async()=>{
  const fields=[visit,'','','','Dynamics','createNotebook',''];
  const packet={op:'fileNotebook',visit,folder:'',title:'Dynamics',destination:'createNotebook'};
  const sent=[];
  expect(await send(fields,r=>{sent.push(r);return accepted(r)})).toEqual({ok:true,error:''});
  expect(sent).toEqual([packet]);
  let calls=0;
  for(const bad of [fields.with(0,'bad'),fields.with(1,book),fields.with(2,page),fields.with(3,folder),
    fields.with(4,'  '),fields.with(4,null),fields.with(6,'x'),fields.slice(0,6),[...fields,'']]) {
    expect((await send(bad,r=>{calls++;return accepted(r)})).ok).toBe(false);
  }
  expect(calls).toBe(0);
  for(const bad of [
    r=>accepted({...r,book:''}),r=>accepted({...r,folder}),r=>accepted({...r,title:'Other'}),
    r=>accepted({...r,destination:'createFolder'}),r=>accepted({...r,visit:nextVisit}),
    r=>({...accepted(r),nextVisit:visit.toUpperCase()}),r=>({...accepted(r),nextVisit:'bad'}),
    ()=>({ok:true,error:'',nextVisit}),()=>{throw Error('lost reply')}
  ]) {
    expect((await send(fields,bad)).ok).toBe(false);
  }
  expect(await send(fields,()=>({ok:false}))).toEqual({
    ok:false,error:'Couldn’t create this notebook. Check the name and try again.'
  });
});

test('Trash and Restore bind the Library visit, operation, exact item ID and title', async()=>{
  for(const destination of ['trashNotebook','trashFolder','restoreNotebook','restoreFolder']) {
    const id=destination.endsWith('Folder') ? folder : book;
    const fields=[visit,'','',id,'Field notes',destination,''];
    const sent=[];
    expect(await send(fields,r=>{sent.push(r);return accepted(r)})).toEqual({ok:true,error:''});
    expect(sent).toEqual([{op:'fileNotebook',visit,folder:id,title:'Field notes',destination}]);
    let calls=0;
    for(const bad of [fields.with(0,'bad'),fields.with(1,book),fields.with(2,page),fields.with(3,''),
      fields.with(3,'bad'),fields.with(4,' '),fields.with(5,'delete'),fields.with(6,'x'),[...fields,'']]) {
      expect((await send(bad,r=>{calls++;return accepted(r)})).ok).toBe(false);
    }
    expect(calls).toBe(0);
    for(const reply of [
      r=>accepted({...r,folder:page}),r=>accepted({...r,destination:'renameFolder'}),
      r=>accepted({...r,visit:nextVisit}),r=>accepted({...r,title:'Other'}),r=>accepted({...r,book}),
      r=>({...accepted(r),nextVisit:visit}),()=>({ok:false}),()=>{throw Error('lost reply')}
    ]) expect((await send(fields,reply)).ok).toBe(false);
  }
});

test('moveFolder binds source, destination and visit without notebook fields',async()=>{
  for(const value of ['',crypto.randomUUID()]){
    const fields=[visit,'','',folder,'Studio','moveFolder',value];
    const packet={op:'fileNotebook',visit,folder,title:'Studio',destination:'moveFolder',value};
    expect((await send(fields,r=>{expect(r).toEqual(packet);return accepted(r)})).ok).toBe(true);
    for(const change of [{folder:book},{value:page},{visit:page},{book}]){
      expect((await send(fields,r=>accepted({...r,...change}))).ok).toBe(false);
    }
    let calls=0;
    for(const bad of [fields.with(1,book),fields.with(2,page),fields.with(3,''),fields.with(6,'x'),fields.with(6,folder.toUpperCase())]){
      expect((await send(bad,r=>{calls++;return accepted(r)})).ok).toBe(false);
    }
    expect(calls).toBe(0);
  }
});
