// One voice channel for the POS. Lower priority numbers play first.
export const VOICE_PRIORITY={bell:0,overdue:1,order:2};
export function createVoiceQueue({
 getSynth=()=>globalThis.speechSynthesis,getUtterance=()=>globalThis.SpeechSynthesisUtterance,
 now=()=>Date.now(),setTimer=(fn,ms)=>setTimeout(fn,ms),clearTimer=id=>clearTimeout(id)
}={}){
 let waiting=[],active=null,sequence=0,token=0,watchdog=null;
 const valid=item=>{try{return now()-item.created<item.ttl&&item.isValid();}catch{return false;}};
 function stopWatch(){if(watchdog!==null)clearTimer(watchdog);watchdog=null;}
 function finish(id,failed=false){
  if(id!==token||!active)return;
  const item=active;active=null;token++;stopWatch();
  if(failed)try{item.onError?.();}catch{}
  pump();
 }
 function pump(){
  if(active)return;
  waiting=waiting.filter(valid).sort((a,b)=>a.priority-b.priority||a.sequence-b.sequence);
  const item=waiting.shift();if(!item)return;
  const synth=getSynth(),Utterance=getUtterance();
  if(!synth||!Utterance){try{item.onError?.();}catch{}pump();return;}
  active=item;const id=++token;
  try{
   const utterance=new Utterance(item.text);utterance.lang='zh-CN';utterance.volume=1;utterance.rate=1;
   const voice=synth.getVoices?.().find(v=>/^zh[-_]/i.test(v.lang));if(voice)utterance.voice=voice;
   utterance.onstart=()=>{if(id!==token)return;stopWatch();watchdog=setTimer(()=>{if(id!==token)return;token++;active=null;try{synth.cancel();}catch{}finishAborted(item);},Math.min(60000,Math.max(12000,item.text.length*700)));};
   utterance.onend=()=>finish(id);utterance.onerror=()=>finish(id,true);
   watchdog=setTimer(()=>{if(id!==token)return;token++;active=null;try{synth.cancel();}catch{}finishAborted(item);},5000);
   synth.resume?.();synth.speak(utterance);
  }catch{finish(id,true);}
 }
 function finishAborted(item){stopWatch();try{item.onError?.();}catch{}pump();}
 function enqueue({key,text,priority=VOICE_PRIORITY.order,isValid=()=>true,ttl=120000,onError}={}){
  if(!key||!text||active?.key===key||waiting.some(x=>x.key===key))return false;
  const item={key,text,priority,isValid,ttl,onError,created:now(),sequence:sequence++};
  if(!valid(item))return false;
  waiting.push(item);
  if(active&&priority<active.priority){
   const interrupted=active;active=null;token++;stopWatch();
   try{getSynth()?.cancel();}catch{}
   if(valid(interrupted))waiting.push(interrupted);
  }
  pump();return true;
 }
 function clear(){
  waiting=[];const hadActive=!!active;active=null;token++;stopWatch();
  if(hadActive)try{getSynth()?.cancel();}catch{}
 }
 function prune(){waiting=waiting.filter(valid);if(active&&!valid(active)){active=null;token++;stopWatch();try{getSynth()?.cancel();}catch{}pump();}}
 return {enqueue,clear,prune};
}
