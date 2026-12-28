import {expect,test} from 'bun:test';
import {sources} from '../../../app.ts';

const [ticket,page,book,visit]=Array.from({length:4},()=>crypto.randomUUID());
const args=[ticket,page,book,visit,'3'];
const request={op:'exportPDF',ticket,page,book,visit,revision:'3',source:page,folder:''};
const reply=(receipt,copied=true)=>({ok:true,error:'',copied,receipt});
const send=(input,later)=>sources.exportPDF(input,null,null,{available:true,later});

test('only a confirmed copy for the original visit can show success, cancel stays distinct',async()=>{
  for(const copied of [true,false]) {
    const seen=[];
    const result=await send(args,r=>{seen.push(r);return reply(r,copied)});
    expect(seen).toEqual([request]);
    expect(result).toEqual({book,visit,page,revision:'3',message:copied?'PDF copy saved.':'Export canceled.'});
  }
  for(const answer of [
    ...Object.keys(request).map(k=>r=>reply({...r,[k]:r[k]+'x'})),
    r=>{r.visit=book;return reply(r)},r=>reply({...r,extra:''}),r=>reply(r,'true'),
    ()=>({ok:true,error:'',receipt:request}),()=>({ok:true,copied:true,error:''}),
    r=>({...reply(r),error:'provider detail'}),r=>({...reply(r),ok:false}),
    ()=>{throw Error('provider detail')}
  ]) {
    const result=await send(args,answer);
    expect(result.message).toStartWith('Couldn’t export');
    expect(result.message).not.toContain('detail');
  }
});

test('malformed scope, revision or destination never reaches Files',async()=>{
  let count=0;
  for(const input of [args.slice(1),[...args,'path'],args.with(4,'03'),...[0,1,2,3].map(i=>args.with(i,''))]) {
    expect((await send(input,r=>{count++;return reply(r)})).message).toStartWith('Couldn’t export');
  }
  expect(count).toBe(0);
});

test('selected IDs are required and exact on dispatch and receipt',async()=>{
  const selected=(ids,later)=>sources.exportSelectedPDF([...args,ids],null,null,{available:true,later});
  let count=0;
  for(const ids of ['',null,',',page+',',page+','+page.toUpperCase(),'path']) {
    expect((await selected(ids,r=>{count++;return reply(r)})).message).toStartWith('Couldn’t export');
  }
  expect(count).toBe(0);
  expect((await selected(page,r=>reply({...r,pageIDs:book}))).message).toStartWith('Couldn’t export');
  expect((await selected(page,r=>reply(r))).message).toBe('PDF copy saved.');
  const pick=(values,later)=>sources.selectPDF(values,null,null,{available:true,later});
  for(const input of [[ticket,'select',''],[ticket,'begin',page],[ticket,'delete',page]]) {
    expect((await pick(input,r=>{count++;return reply(r)})).ok).toBe(false);
  }
  expect(count).toBe(0);
  expect((await pick([ticket,'select',page],r=>reply({...r,id:book}))).ok).toBe(false);
  expect((await pick([ticket,'select',page],r=>reply(r))).ok).toBe(true);
});
