// Linux test host for the primary entry. Swift supplies the drawing commands
// and editable mark rectangles. No style, navigation or paper state lives here.
import * as writer from './previews.js';
export const {abi,roster,connect}=writer;
let sheet;
export async function later(packet) {
  const result=await writer.later(packet);
  if(packet.op==='state') sheet?.refresh();
  return result;
}
export function create(name,element,json) {
  const instance=writer.create(name,element,json);
  if(name!=='folio-ink') return instance;
  const root=element.shadowRoot ?? element.attachShadow({mode:'open'});
  const canvas=document.createElement('canvas');
  canvas.style.cssText='display:block;width:100%;height:100%;pointer-events:none';
  root.replaceChildren(canvas);
  const dark=matchMedia('(prefers-color-scheme: dark)');
  let props=JSON.parse(json);
  let generation=0, queued=0;
  const refresh=()=>{
    if(queued) return;
    queued=requestAnimationFrame(async ()=>{
      queued=0;
      const current=++generation;
      const width=element.clientWidth,height=element.clientHeight;
      if(!width || !height) return;
      const source=props;
      const frame=await window.folioFixture({fixture:'paperFrame',width,height,dark:dark.matches});
      if(current!==generation) return;
      delete canvas.dataset.painted;
      canvas.width=width;
      canvas.height=height;
      canvas.dataset.style=frame.style??'';
      canvas.dataset.scale=String(frame.scale??'');
      canvas.dataset.ink=String(frame.ink?.length??0);
      if(!frame.style && !frame.ink) return;
      const ctx=canvas.getContext('2d');
      ctx.save();
      ctx.beginPath();
      ctx.rect(...frame.clip);
      ctx.clip();
      ctx.save();
      ctx.globalAlpha=frame.alpha??1;
      ctx.fillStyle=ctx.strokeStyle=frame.gray===1?'white':'black';
      ctx.lineWidth=frame.width;
      ctx.beginPath();
      for(const [x,y,u,v] of frame.lines??[]) { ctx.moveTo(x,y); ctx.lineTo(u,v); }
      ctx.stroke();
      for(const [x,y,w,h] of frame.dots??[]) {
        ctx.beginPath();
        ctx.ellipse(x+w/2,y+h/2,w/2,h/2,0,0,2*Math.PI);
        ctx.fill();
      }
      ctx.restore();
      for(const [color,...rect] of frame.ink) {
        ctx.fillStyle='#'+color.toString(16).padStart(6,'0');
        ctx.fillRect(...rect);
      }
      ctx.restore();
      // Publish only after drawing. A props change during the await must
      // never label an older bitmap with a newer visit or presentation.
      if(source===props) canvas.dataset.painted=JSON.stringify([
        source.bookId,source.pageId,source.visitId,source.sourceRevision,source.presentation
      ]);
    });
  };
  const resize=new ResizeObserver(refresh);
  resize.observe(element);
  dark.addEventListener('change',refresh);
  sheet={instance,refresh,update(json){props=JSON.parse(json);refresh()},detach(){
    generation++;
    cancelAnimationFrame(queued);
    resize.disconnect();
    dark.removeEventListener('change',refresh);
    root.replaceChildren();
  }};
  return instance;
}
export function setProps(instance,json) {
  writer.setProps(instance,json);
  if(sheet?.instance===instance) sheet.update(json);
}
export function destroy(instance) {
  if(sheet?.instance===instance) { sheet.detach(); sheet=undefined; }
  writer.destroy(instance);
}
