const {test}=require('node:test');
const assert=require('node:assert/strict');

test('location help gives device-specific bilingual instructions',async()=>{
 const {locationHelpContent:h}=await import('../play/location-policy.mjs');
 assert.match(h('iPhone','',0,'zh',1).steps.join(' '),/定位服务/);
 assert.match(h('','MacIntel',5,'en',1).steps.join(' '),/Safari Websites/);
 assert.match(h('Android','',0,'en',3).steps.join(' '),/Permissions.*Location/);
 assert.match(h('Android MicroMessenger','',0,'zh',2).steps[0],/Safari 或 Chrome/);
 assert.match(h('Desktop','',0,'en',4).message,/HTTPS/);
});

class Element extends EventTarget{
 constructor(tag){super();this.tag=tag;this.children=[];this.dataset={};this.attrs={};this.classList={add:()=>{}};this.isConnected=true;}
 append(...items){this.children.push(...items);}
 setAttribute(k,v){this.attrs[k]=v;}
 showModal(){this.open=true;}
 close(){this.open=false;}
 remove(){this.isConnected=false;}
 focus(){}
}
function environment(getCurrentPosition){
 const saved=new Map(['navigator','window','document'].map(k=>[k,Object.getOwnPropertyDescriptor(globalThis,k)]));
 const body=new Element('body'),win=new EventTarget();
 win.isSecureContext=true;
 const doc={body,documentElement:{lang:'zh'},activeElement:null,createElement:tag=>new Element(tag)};
 for(const [k,v] of Object.entries({navigator:{userAgent:'Android',geolocation:{getCurrentPosition}},window:win,document:doc}))Object.defineProperty(globalThis,k,{configurable:true,value:v});
 return {body,restore(){for(const [k,d] of saved){if(d)Object.defineProperty(globalThis,k,d);else delete globalThis[k];}}};
}
const tick=()=>new Promise(r=>setImmediate(r));
test('failed location shows help and explicit retry resumes with fresh coordinates',async()=>{
 const {serviceLocation}=await import('../play/location-policy.mjs');let calls=0;
 const env=environment((ok,fail,opts)=>{calls++;assert.equal(opts.maximumAge,0);if(calls===1)fail({code:1});else ok({coords:{latitude:2,longitude:3}});});
 try{
  const result=serviceLocation(true);await tick();
  const dialog=env.body.children[0];assert.equal(dialog.open,true);assert.equal(calls,1);
  const actions=dialog.children.at(-1);await actions.children[1].onclick();
  assert.deepEqual(await result,{lat:2,lng:3});assert.equal(calls,2);assert.equal(dialog.isConnected,false);
 }finally{env.restore();}
});
test('cancelling help does not request location again',async()=>{
 const {serviceLocation}=await import('../play/location-policy.mjs');let calls=0;
 const env=environment((ok,fail)=>{calls++;fail({code:3});});
 try{
  const result=serviceLocation(true);const rejected=assert.rejects(result,e=>e.code==='location_cancelled');
  await tick();env.body.children[0].children.at(-1).children[0].onclick();
  await rejected;assert.equal(calls,1);
  assert.deepEqual(await serviceLocation(false),{lat:null,lng:null});assert.equal(calls,1);
 }finally{env.restore();}
});
