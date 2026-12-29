// Linux paper fixture. Attachment precedes the first browser measurement.
// Synchronize on publication only. Never poll for a passing viewport or ink.
import assert from 'node:assert/strict';

const identity=s=>[s.book,s.active,s.visit,s.revision];
function sample(points) {
  const paper=document.querySelector('folio-ink');
  const c=paper?.shadowRoot?.querySelector('canvas');
  if(!c?.dataset.painted)return null;
  const ctx=c.getContext('2d');
  return {
    source:JSON.parse(c.dataset.painted),
    paper:[paper.clientWidth,paper.clientHeight],
    canvas:[c.clientWidth,c.clientHeight], bitmap:[c.width,c.height],
    scale:Number(c.dataset.scale), marks:Number(c.dataset.ink),
    pixels:points.map(([x,y])=>[...ctx.getImageData(x,y,1,1).data])
  };
}

function verify({a,b,before,after},live,fit,expected) {
  for(const s of [before,after]){
    assert(s.ready && s.canvasMounted && !s.inLibrary && !s.dirty && !s.failed);
    assert.deepEqual(identity(s),identity(live));
    assert.deepEqual(a.source,[...identity(s),s.thumbnailSession]);
    assert.equal(s.visibleStrokeCount,expected.length);
  }
  assert.deepEqual(a,b);
  for(const size of [a.paper,a.canvas,a.bitmap])assert.deepEqual(size,[1024,644]);
  assert.equal(a.scale,fit.scale);
  assert.equal(a.marks,expected.length);
  assert.deepEqual(a.pixels,expected);
}

// Corrupt copies only. A stale but internally consistent paint must also fail.
function controls(snapshot,live,fit,expected) {
  const changes=[
    x=>x.before.visit='expired', x=>x.after.revision='wrong',
    x=>x.after.thumbnailSession='retired', x=>x.b.source[1]='other',
    x=>x.after.canvasMounted=false,
    ...[c=>c.source[0]='wrong', c=>c.bitmap=[800,900], c=>c.canvas[1]--,
        c=>c.paper[0]--, c=>c.scale*=2, c=>c.pixels[0][3]=0]
      .map(change=>x=>[x.a,x.b].forEach(change))
  ];
  for(const change of changes){
    const copy=structuredClone(snapshot);
    change(copy);
    assert.throws(()=>verify(copy,live,fit,expected),assert.AssertionError);
  }
}

export async function coldPaint({page,state,send},live,fit,marks,deadline=performance.now()+6000) {
  const points=marks.map(([x,y])=>[Math.floor(x*fit.scale-fit.offset[0]),Math.floor(y*fit.scale-fit.offset[1])]);
  const expected=marks.map(([,,rgb])=>[rgb>>16,(rgb>>8)&255,rgb&255,255]);
  while(performance.now()<deadline) {
    await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>resolve(true))));
    const a=await page.evaluate(sample,points);
    if(!a?.source[4])continue;
    const before=await state();
    assert.deepEqual(identity(before),identity(live));
    if(before.thumbnailSession!==a.source[4])continue;
    const viewport=()=>send({fixture:'viewport'});
    assert.deepEqual(await viewport(),fit);
    const b=await page.evaluate(sample,points);
    const after=await state();
    const snapshot={a,b,before,after};
    verify(snapshot,live,fit,expected);
    assert(performance.now()<deadline,'Cold paint missed the original deadline');
    controls(snapshot,live,fit,expected);
    return after;
  }
  assert.fail('No current measured cold paint within 6000 ms');
}
