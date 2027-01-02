// Coordinates background reads. Business mutations never pass through this helper.
export function createSyncReads({now=()=>Date.now(),onError=()=>{}}={}){
 const entries=new Map();
 function request(key,read,{interval=60000,urgent=false,force=false}={}){
  let entry=entries.get(key);
  if(!entry){entry={flight:null,last:null,retryAt:0,failures:0,dirty:false};entries.set(key,entry);}
  if(entry.flight){if(urgent)entry.dirty=true;return entry.flight;}
  if(!force&&(now()<entry.retryAt||(!urgent&&entry.last!==null&&now()-entry.last<interval)))return Promise.resolve();
  const flight=Promise.resolve().then(async()=>{
   do{
    entry.dirty=false;
    try{await read();entry.failures=0;entry.retryAt=0;entry.last=now();}
    catch(error){entry.dirty=false;entry.failures++;entry.retryAt=now()+Math.min(60000,5000*2**Math.min(entry.failures-1,4));onError(key,error);break;}
   }while(entry.dirty);
  }).finally(()=>{if(entry.flight===flight)entry.flight=null;});
  entry.flight=flight;return flight;
 }
 function clear(){entries.clear();}
 return {request,clear};
}

// Only use for reads. A timed-out mutation must be reconciled by its caller.
export async function readRpc(db,name,args,timeout=15000){
 const controller=new AbortController();
 const timer=setTimeout(()=>controller.abort(),timeout);
 try{return await db.rpc(name,args).abortSignal(controller.signal);}
 finally{clearTimeout(timer);}
}
