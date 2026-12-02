const assert=require('node:assert/strict'), fs=require('node:fs'), vm=require('node:vm');
const code=fs.readFileSync(__dirname+'/../source/store_rate.js','utf8');
let saved=null, rate={m_strNameLocID:'MENU_OPTIONS_FRAME_RATE',m_iPropertyID:5,m_value:60,m_vecPossibleValues:[0,30,60,120].map(m_value=>({m_value}))},
    sync={m_strNameLocID:'MENU_OPTIONS_VSYNC',m_iPropertyID:2,m_value:true}, requests=[],timers=[],handlers={};
class XHR {
    open(m,url){this.m=m;this.url=url}
    send(){requests.push(this)}
}
function flush(){while(requests.length){
 const q=requests.shift();if(q.m==='POST')saved=Number(q.url.split('/').pop());
 q.responseText=JSON.stringify(saved);q.status=200;q.onloadend();
}}
function page(){
 const engine={on(k,fn){handlers[k]=fn},trigger(e,id,v){(id===5?rate:sync).m_value=v}};
 vm.runInNewContext(code,{engine,g_graphicsOptions:[{m_vecEnumProperties:[rate],m_vecBoolProperties:[sync]}],XMLHttpRequest:XHR,setTimeout:f=>timers.push(f)});
 while(timers.length)timers.shift()();
 return engine;
}
let engine=page();assert.equal(rate.m_value,60);flush();assert.equal(rate.m_value,0);assert.equal(saved,60);
engine.trigger('OnBoolGraphicsPropertySet',2,false);assert.equal(rate.m_value,60);
engine.trigger('OnEnumGraphicsPropertySet',5,120);flush();engine.trigger('OnBoolGraphicsPropertySet',2,true);flush();assert.equal(rate.m_value,0);assert.equal(saved,120);
engine=page();flush();engine.trigger('OnBoolGraphicsPropertySet',2,false);assert.equal(rate.m_value,120);
engine.trigger('OnEnumGraphicsPropertySet',5,0);flush();engine.trigger('OnBoolGraphicsPropertySet',2,true);flush();assert.equal(saved,0);
console.log('PASS initial selection, VSync off/on, explicit edit, menu reload, and user-selected Unlimited');
