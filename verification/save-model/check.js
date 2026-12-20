// Folio bounded save/Retry abstraction; no imports, I/O, or dependencies.
// Run: node verification/save-model/check.js
"use strict";
function verifyFolio() {
  const MAX_EDITS=2, MAX_ATTEMPTS=4, MAX_RESTARTS=2;
  const copy=x=>JSON.parse(JSON.stringify(x)), equal=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
  const initial=()=>({disk:0,rev:0,neighbor:[11,22],active:0,ar:0,
    pending:0,failed:false,ticket:0,issued:0,session:0,edits:0,attempts:0,
    stage:"idle",req:null,confirmed:0,acknowledged:0,readbackEdit:0,reads:0,commits:0,oldTicket:null});
  function edges(s,m) {
    const out=[], add=(label,change)=>{const t=copy(s);change(t);out.push([label,t]);};
    if(s.stage==="idle" && !s.pending && s.edits<MAX_EDITS)
      add("capture",t=>{t.pending=++t.edits;t.failed=false;t.ticket=0;});
    if(s.stage==="idle" && s.pending && s.attempts<MAX_ATTEMPTS) {
      add(s.failed?"retry_before_action":"initial_save",t=>{
        t.attempts++; if(!t.ticket)t.ticket=++t.issued;
        t.req={edit:t.pending,revision:t.ticket,session:t.session,retry:t.failed};
        t.oldTicket=copy(t.req);t.stage="write";
      });
      // Malformed origin requests bypass neither the bridge nor receiver in good mode.
      for(const kind of ["old_edit","other_book","neighbor_page","old_visit"])
        add("reject_"+kind,t=>{if(m==="stale_origin"){t.disk=t.pending;t.commits++;}});
      add("blocked_navigation",t=>{if(m==="allow_navigation"){t.pending=0;}});
    }
    if(s.stage==="write"){
      add("io_refusal",t=>{
        t.stage="idle";t.failed=true;t.req=null;
        if(m==="lose_pending")t.pending=0;
      });
      add("delay",()=>{});
      add("durable_commit",t=>{
        t.disk=t.req.edit;t.rev=t.req.revision;t.commits++;t.stage="receipt";
        if(m==="neighbor_write")t.neighbor[1]=99;
      });
      if(m==="early_ack")add("ack_before_commit",t=>{
        t.active=t.req.edit;t.ar=t.req.revision;t.pending=0;t.failed=false;
        t.acknowledged=t.req.edit;t.stage="after";
      });
    }
    if(s.stage==="receipt"){
      // PageStore has returned, but receiver/bridge reply can still be lost.
      add("success_receipt",t=>{
        t.active=t.req.edit;t.ar=t.req.revision;t.pending=0;t.failed=false;t.ticket=0;
        t.acknowledged=t.req.edit;t.stage="after";
      });
    }
    if(s.stage==="after"){
      add("drop_reply_or_readback",t=>{t.stage="idle";t.req=null;});
      add("duplicate_action",t=>{
        // admitted is consumed; duplicate action does not reach persist.
        if(m==="duplicate_action"){t.rev++;t.commits++;}
      });
      if(s.req.retry){
        add("after_read_confirm",t=>{
          t.reads++;t.readbackEdit=t.req.edit;t.confirmed=t.req.edit;t.stage="idle";t.req=null;
        });
        if(m==="confirm_without_read")add("confirm_lost_read",t=>{
          t.confirmed=t.req.edit;t.stage="idle";t.req=null;
        });
      } else add("save_return",t=>{t.stage="idle";t.req=null;});
    }
    if(s.session<MAX_RESTARTS) add("restart_reopen",t=>{
      t.session++;t.active=t.disk;t.ar=t.rev;t.pending=0;t.failed=false;
      t.ticket=0;t.issued=t.rev;t.req=null;t.stage="idle";
      if(m==="reopen_old")t.active=0;
    });
    if(s.oldTicket && s.oldTicket.session!==s.session) add("reject_previous_session_ticket",t=>{
      if(m==="old_session"){t.disk=t.oldTicket.edit;t.rev=t.oldTicket.revision;t.commits++;}
    });
    return out;
  }
  function violation(s,prev,label) {
    if(label.startsWith("reject_") && !equal(s,prev))return "rejected_request_has_no_effect";
    if(label==="blocked_navigation" && !equal(s,prev))return "pending_navigation";
    if(label==="duplicate_action" && !equal(s,prev))return "duplicate_has_no_effect";
    if(s.confirmed>s.readbackEdit)return "confirmation_requires_read";
    if(!equal(s.neighbor,[11,22]))return "unchanged_neighbors";
    if(s.acknowledged>s.disk)return "receipt_implies_saved";
    if(s.confirmed>s.disk)return "confirmation_implies_saved";
    if(label==="io_refusal" && (!s.pending || !s.failed ||
       s.pending!==prev.pending || s.ticket!==prev.ticket ||
       s.disk!==prev.disk || s.rev!==prev.rev))return "refusal_preserves";
    if(label==="restart_reopen" && (s.active!==s.disk || s.ar!==s.rev))
      return "reopen_saved_snapshot";
    if(label==="durable_commit" && (s.disk!==prev.req.edit || s.rev!==prev.req.revision))
      return "exact_commit";
    return null;
  }
  function search(m="good"){
    const root=initial(), queue=[{s:root,trace:[]}],seen=new Set([JSON.stringify(root)]),coverage={};
    let transitions=0, maxDepth=0;
    for(let i=0;i<queue.length;i++){
      const {s,trace}=queue[i]; maxDepth=Math.max(maxDepth,trace.length);
      for(const [label,t] of edges(s,m)){
        transitions++;coverage[label]??=[...trace,label];
        const fail=violation(t,s,label);
        if(fail)return {mutant:m,property:fail,trace:[...trace,label],states:seen.size};
        const k=JSON.stringify(t);
        if(!seen.has(k)){seen.add(k);queue.push({s:t,trace:[...trace,label]});}
      }
    }
    // Every eligible failed pending state has a bounded successful recovery
    // under an explicitly cooperative suffix, independently of safety.
    let recoveryStates=0;
    for(const {s} of queue)if(s.stage==="idle" && s.pending && s.failed && s.attempts<MAX_ATTEMPTS){
      let t=s;
      for(const label of ["retry_before_action","durable_commit","success_receipt","after_read_confirm"]){
        const edge=edges(t,m).find(e=>e[0]===label);
        if(!edge)throw Error("missing recovery edge "+label);
        t=edge[1];
      }
      if(t.disk!==s.pending || t.confirmed!==s.pending || t.pending || t.failed)
        throw Error("recovery failed");
      recoveryStates++;
    }
    return {mutant:m,states:seen.size,transitions,maxDepth,recoveryStates,coverage};
  }
  function witness(labels) {
    let s=initial();
    for(const label of labels){
      const edge=edges(s,"good").find(e=>e[0]===label);
      if(!edge)throw Error("witness blocked: "+label);
      const fail=violation(edge[1],s,label);
      if(fail)throw Error("witness violates "+fail);
      s=edge[1];
    }
    return s;
  }
  const interruptedRetry=["capture","initial_save","io_refusal","retry_before_action",
    "delay","durable_commit","success_receipt","after_read_confirm","restart_reopen",
    "reject_previous_session_ticket","capture","initial_save","io_refusal",
    "retry_before_action","durable_commit","success_receipt","drop_reply_or_readback",
    "restart_reopen"];
  const reopened=witness(interruptedRetry);
  if(reopened.active!==2 || reopened.disk!==2 || reopened.confirmed!==1 ||
    reopened.rev!==2 || !equal(reopened.neighbor,[11,22]))throw Error("interrupted witness");
  const good=search();
  if(good.property)throw Error(JSON.stringify(good));
  for(const label of ["capture","initial_save","io_refusal","retry_before_action","delay",
    "durable_commit","success_receipt","drop_reply_or_readback","duplicate_action",
    "after_read_confirm","restart_reopen","reject_previous_session_ticket",
    "reject_old_edit","reject_other_book","reject_neighbor_page","reject_old_visit","blocked_navigation"])
    if(!good.coverage[label])throw Error("uncovered "+label);
  const mutants=["early_ack","lose_pending","stale_origin","allow_navigation","neighbor_write",
    "duplicate_action","confirm_without_read","reopen_old","old_session"].map(search);
  for(const r of mutants)if(!r.property)throw Error("surviving mutant "+r.mutant);
  return {bounds:{MAX_EDITS,MAX_ATTEMPTS,MAX_RESTARTS},good,witness:{trace:interruptedRetry,final:reopened},mutants};
}
console.log(JSON.stringify(verifyFolio(),null,2));
