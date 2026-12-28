import {expect,test} from 'bun:test';
import {sources} from '../../app.ts';

const [ticket,page,book,visit]=Array.from({length:4},()=>crypto.randomUUID());
const args=['grid',ticket,page,book,visit,'3'];
const dispatch=(input,later)=>sources.changePaper(input,null,null,{available:true,later});
const accepted=receipt=>({ok:true,error:'',receipt});

test('a paper reply must match the original opening, action and exact page',async()=>{
  for(const action of ['begin','cancel','blank','ruled','grid','dot']) {
    const calls=[];
    const response=await dispatch(args.with(0,action),req=>{calls.push(req);return accepted(req)});
    expect(calls).toEqual([{op:'paper',page,book,visit,revision:'3',action,ticket,source:page,folder:''}]);
    expect(response).toEqual({ok:true,error:''});
  }
  for(const answer of [
    req=>accepted({...req,action:'dot'}),req=>accepted({...req,ticket:visit}),
    req=>accepted({...req,source:book}),req=>accepted({...req,page:book}),
    req=>accepted({...req,revision:'4'}),req=>accepted({...req,book:page}),
    req=>accepted({...req,visit:ticket}),req=>accepted({...req,extra:''}),
    req=>{req.ticket=visit;return accepted(req)},()=>({ok:true,error:''}),
    ()=>({ok:false,error:'detail'}),()=>{throw Error('detail')}
  ]) {
    const reply=await dispatch(args,answer);
    expect(reply.ok).toBe(false);
    expect(reply.error).not.toContain('detail');
  }
});

test('unknown choices or incomplete identities never reach the writer',async()=>{
  let count=0;
  for(const input of [args.slice(1),[...args,'extra'],args.with(0,'lined'),args.with(5,'03'),
    ...[1,2,3,4].map(i=>args.with(i,''))]) {
    expect((await dispatch(input,req=>{count++;return accepted(req)})).ok).toBe(false);
  }
  expect(count).toBe(0);
});
