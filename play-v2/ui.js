(()=>{
 function scoped(name){
 const prefix='yt2:'
 const keys=()=>Object.keys(window[name]).filter(k=>k.startsWith(prefix))
 return {getItem:k=>window[name].getItem(prefix+k),setItem:(k,v)=>window[name].setItem(prefix+k,v),removeItem:k=>window[name].removeItem(prefix+k),key:i=>keys()[i]?.slice(prefix.length)??null,get length(){return keys().length}}
 }
 window.v2Local=scoped('localStorage')
 window.v2Session=scoped('sessionStorage')
 document.addEventListener('DOMContentLoaded',()=>{
 const bar=document.createElement('div')
 bar.className='labBadge';bar.textContent='V2 · 测试库　请使用测试资料'
 document.body.prepend(bar)
 const focus=document.getElementById('focusKds')
 if(!focus)return
 focus.onclick=()=>{const on=document.body.classList.toggle('focusedKds');focus.textContent=on?'退出专注':'专注出杯';focus.setAttribute('aria-pressed',String(on))}
 document.addEventListener('keydown',e=>{
 if(e.key==='Escape'&&document.body.classList.contains('focusedKds'))focus.click()
 if(e.key==='/'&&!e.ctrlKey&&!e.altKey&&!e.metaKey&&!e.target.closest('input,select,textarea,[contenteditable]')){
 const field=document.querySelector('#ffGroupSearch')||document.querySelector('#searchProduct')
 if(field?.offsetWidth&&!document.querySelector('dialog[open],[role=dialog]:not([hidden]):not(.hidden)')){e.preventDefault();field.select()}
 }
 })
 })
})()
