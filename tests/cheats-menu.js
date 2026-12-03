const { strict: assert } = require("node:assert");
const fs = require("node:fs");
const vm = require("node:vm");
class Options {
    constructor() { this.props = { sectionType: "Cheats" }; }
    forceUpdate() { this.rows = this.renderOptions(); }
}
Options.prototype.renderProperty = function () { return {}; };
class Grid {
    get focusedLink(){return this.selectionGraph[this.focusedIndex];}
    setSelectedChild(child){this.focusedIndex=this.selectionGraph.indexOf(child);}
    navigate(direction){
        if(!this.link.selected || !this.link.active)return;
        const step=direction===0?-this.columns:direction===1?this.columns:direction===2?-1:1;
        for(let i=this.focusedIndex+step;i>=0 && i<this.selectionGraph.length;i+=step){
            if(this.selectionGraph[i] && this.selectionGraph[i]!==this.focusedLink){
                this.setSelectedChild(this.selectionGraph[i]);return;
            }
        }
    }
}
class ConfirmBox {}
const options = {
    default: Options,
    renderToggle: (property, eventType, sectionType) => ({ property, eventType, sectionType }),
    renderSlider: property => ({property})
};
const react = {
    createElement: (type, props, ...children) => ({ type, props, text: children[0], children }),
    cloneElement: (row, extra) => ({...row, ...extra})
};
const names = {
    "OptionsTab.tsx": options,
    "types.ts": { DataType: {BOOLEAN: 1}, OptionsEventType: { Bool: "Bool", Int: "Int" } },
    "translate.ts": { default: x => x },
    "index.js": react,
    "GridSelection.ts": { default: Grid },
    "grid-selection.ts": { Direction: { UP:0, DOWN:1, LEFT:2, RIGHT:3 } },
    "Description.ts": { default: class {}, DescriptionMode: { TITLE_ONLY: 2 } },
    "ConfirmBox.tsx": { default: ConfirmBox }
};
const requests = [], timers = [];
const events = [], listeners = {};
const engine = { on() {}, trigger(...args) { events.push(args); } };
const environment = {
    window: { addEventListener(name, fn) { listeners[name] = fn; }, webpackJsonp: { push(bundle) {
        bundle[1]["control-metal-settings"]({}, {}, path => names[path.split("/").pop()] || {default: class {}});
    } } },
    XMLHttpRequest: class {
        open(method, url) { this.method = method; this.url = url; }
        send() { requests.push(this); }
        reply(status, body) { this.status = status; this.responseText = body; this.onload(); }
    },
    engine,
    setTimeout: fn => timers.push(fn),
    clearTimeout() {}
};
vm.runInNewContext(fs.readFileSync(process.argv[2], "utf8"), environment);
const page = new Options();
page.forceUpdate();
const disabled = { available: true, enabled: false, borrowingAvailable: true };
const enabled = {...disabled, enabled: true};
function toggle() {
    engine.trigger("OnBoolControlCheatsPropertySet", "81200", !page.rows[0].property.m_value);
    const modal = page.rows.find(row => row.type === ConfirmBox);
    if (modal) modal.props.onConfirm();
}
requests.shift().reply(200, JSON.stringify(disabled));
assert.equal(page.rows[0].descriptionMode, 2);
timers.shift()();
const oldPoll = requests.shift();
toggle();
assert.equal(page.rows[0].property.m_bIsDisabled, true);
let req = requests.shift();
assert.match(req.url, /\/cheats\/enabled\/on$/);
req.reply(200, JSON.stringify(enabled));
oldPoll.reply(200, JSON.stringify(disabled));
assert.equal(page.rows[0].property.m_value, true);
assert.equal(page.rows[0].property.m_bIsDisabled, false);
assert.ok(page.rows.some(row => row.text && row.text.includes("Choose Continue")));
toggle();
req = requests.shift();
req.ontimeout();
assert.equal(page.rows[0].property.m_bIsDisabled, false);
assert.equal(page.rows[0].property.m_value, true);
assert.ok(page.rows.some(row => row.props && row.props.key === "cheat-toggle-error"));
toggle();
requests.shift().reply(200, "garbled response");
assert.equal(page.rows[0].property.m_bIsDisabled, false);
toggle();
requests.shift().reply(200, JSON.stringify(disabled));
assert.equal(page.rows[0].property.m_value, false);
console.log("Cheat confirmation, stale-poll protection, timeout recovery and retry passed");
toggle();
requests.shift().reply(200, JSON.stringify(enabled));
assert.equal(page.rows.length, 2);
timers.shift()();
requests.shift().reply(200, JSON.stringify({
    ...enabled,
    melee: {earned: true, override: false, applied: false},
    evade: {earned: false, override: false, applied: false}
}));
assert.equal(page.rows.length, 3);
assert.equal(page.rows[1].property.m_bIsDisabled, true);
assert.equal(page.rows[2].property.m_bIsDisabled, false);
engine.trigger("OnBoolControlCheatsPropertySet", 81002, true);
const evadeRequest = requests.shift();
assert.match(evadeRequest.url, /\/cheats\/evade\/on$/);
console.log("Title hint, checkpoint transition, natural unlock, and borrow routing passed");
evadeRequest.reply(200, JSON.stringify(enabled));
timers.shift()();
requests.shift().reply(200, JSON.stringify({...enabled,
    melee: {earned: null, override: false, applied: false},
    spin: {earned: null, override: false, applied: false}
}));
const spin = page.rows.find(row => row.property && row.property.m_strNameLocID === "CONTROL_CHEAT_spin");
assert.ok(spin);
assert.equal(spin.property.m_bIsDisabled, false);
engine.trigger("OnBoolControlCheatsPropertySet", spin.property.m_iPropertyID, true);
const spinRequest = requests.shift();
assert.match(spinRequest.url, /\/cheats\/spin\/on$/);
spinRequest.reply(200, JSON.stringify(enabled));
console.log("Steam pre-checkpoint weapon selection passed");
const graphics = new Options();
graphics.props.sectionType = "Graphics";
Options.prototype.renderProperty.call(graphics,{m_strNameLocID:"MENU_OPTIONS_OUTPUT_RESOLUTION",
    m_value:{m_iResolutionX:5120,m_iResolutionY:2160},m_vecPossibleValues:[]},0);
const renderSetting={m_strNameLocID:"MENU_OPTIONS_RENDER_RESOLUTION",m_iPropertyID:2,
    m_value:{m_iResolutionX:2000,m_iResolutionY:850}};
const scaleWrapper=graphics.renderProperty(renderSetting,1);
const [,scaleRow,legend]=scaleWrapper.children;
const marks=legend.children[1].children[0].children[0];
assert.deepEqual(Array.from(marks,m=>m.children[1]),["25%","33%","50%","67%","75%","100%"]);
const scaleID=scaleRow.property.m_iPropertyID;
graphics.forceUpdate=()=>{};
marks[3].props.onClick();
timers.pop()();
assert.deepEqual(events.pop(),["OnDisplayModeGraphicsPropertySet",2,3413,1440]);
const stops=Array.from({length:301},(_,i)=>25+i/4).concat([25,100/3,50,200/3,75,100],[25,100/3,50,200/3,75,100]).sort((a,b)=>a-b);
for (const [percent,w,h] of [[25,1280,540],[100/3,1707,720],[50,2560,1080],[62.5,3200,1350],
                          [200/3,3413,1440],[75,3840,1620],[100,5120,2160],[62.75,3213,1355],[50.25,2573,1085]]) {
    engine.trigger("OnIntControlTrialPropertySet",scaleID,stops.indexOf(percent));
    timers.pop()();
    assert.deepEqual(events.pop(),["OnDisplayModeGraphicsPropertySet",2,w,h]);
}
assert.equal(scaleRow.strValues[stops.indexOf(200/3)],"67%\n3413 × 1440");
assert.equal(scaleRow.strValues[stops.indexOf(62.5)],"62.5%\n3200 × 1350");
console.log("Render slider anchors and intermediate resolutions passed");

graphics.forceUpdate = () => {};
function checkDisplay(panel, current, expected, refocus) {
    if (refocus) listeners.focus();
    const req = requests.shift();
    assert.match(req.url, /\/state$/);
    req.reply(200, JSON.stringify({panel}));
    const mode = (w,h) => ({m_iResolutionX:w,m_iResolutionY:h});
    const rows = graphics.renderProperty({m_strNameLocID:"MENU_OPTIONS_OUTPUT_RESOLUTION",
        m_iPropertyID:11, m_value:mode(...current), m_vecPossibleValues:[
            {m_value:mode(3413,1400)},{m_value:mode(2560,1080)}]},0);
    if (rows[0].props.initialValue.value === "Native") {
        const target = panel.slice(0,2).map(n => Math.round(n*0.75));
        const key = target.join("x");
        assert.equal(names["translate.ts"].default(rows[1].props.label),"Display Resolution");
        assert.equal(rows[1].props.options.filter(o => o.value === key).length,1);
        engine.trigger("OnStringControlTrialPropertySet",80006,key);
        assert.deepEqual(events.at(-1),["OnDisplayModeGraphicsPropertySet",11,...target]);
        const change = requests.shift();
        assert.ok(change.url.endsWith("/output/"+key));
        change.reply(200,JSON.stringify({panel}));
    }
    for (const [aspect, width, height] of expected) {
        assert.ok(rows[0].props.options.some(o => o.value === aspect));
        engine.trigger("OnStringControlTrialPropertySet",80005,aspect);
        assert.deepEqual(events.at(-1),["OnDisplayModeGraphicsPropertySet",11,width,height]);
        const selection = requests.shift();
        assert.ok(selection.url.endsWith("/output/"+(aspect==="Native"?"native":width+"x"+height)));
        selection.reply(200,JSON.stringify({panel}));
    }
    return rows;
}
const ultrawide = [["Native",5120,2160],["21:9",5040,2160],["32:9",5120,1440],["4:3",2880,2160]];
checkDisplay([5120,2160,0,0],[5120,2160],ultrawide,false);
checkDisplay([5120,2160,0,0],[3413,1400],ultrawide,true);
const laptop = checkDisplay([3024,1890,3024,1964],[3024,1890],[["4:3",2520,1890],["Native",3024,1890]],true);
assert.ok(laptop[0].props.options.some(o => o.value === "Native (Full Height)"));
const other = checkDisplay([3000,2000,0,0],[3000,2000],[["Native",3000,2000],["16:9",3000,1688]],true);
assert.ok(!other[0].props.options.some(o => o.value === "Native (Full Height)"));
console.log("Physical display fit, focus refresh, and camera-safe/full-height choices passed");

options.renderChoices = property => ({property});
const grainState = {depthOfFieldSupported:true,depthOfField:true,grainSupported:true,grain:1,grainStrength:85,grainSize:3};
listeners.focus();
requests.shift().reply(200, JSON.stringify(grainState));
function grainRows() {
    return graphics.renderProperty({m_strNameLocID:"MENU_OPTIONS_FILM_GRAIN"},0).map(row=>row.property);
}
const [grainCheck, amount, diameter] = grainRows();
assert.equal(grainCheck.m_value,true);
assert.deepEqual([amount.m_minValue,amount.m_maxValue,amount.m_valueStep,amount.m_value],[1,100,1,85]);
assert.deepEqual(Array.from(diameter.m_vecPossibleValues,x=>names["translate.ts"].default(x.m_strLabelLocID)),["Fine","Medium","Coarse"]);
for (const [event,id,value,path] of [
    ["Int",amount.m_iPropertyID,100,"grainStrength/100"],
    ["Enum",diameter.m_iPropertyID,2,"grainSize/2"],
    ["Bool",grainCheck.m_iPropertyID,false,"grain/off"]
]) {
    engine.trigger("On"+event+"ControlTrialPropertySet",id,value);
    const req=requests.shift();
    assert.ok(req.url.endsWith("/"+path));
    req.reply(200,JSON.stringify({...grainState,grain:event!=="Bool"}));
}
assert.ok(grainRows().slice(1,3).every(p=>p.m_bIsDisabled));
console.log("Film Grain toggle, strength, size and disabled state passed");

const dof=grainRows()[3];
assert.equal(dof.m_value,true);
assert.equal(dof.m_bIsDisabled,false);
for(const enabled of [false,true]){
    engine.trigger("OnBoolControlTrialPropertySet",dof.m_iPropertyID,enabled);
    const request=requests.shift();
    assert.ok(request.url.endsWith("/depthOfField/"+(enabled?"on":"off")));
    request.reply(200,JSON.stringify({...grainState,grain:false,depthOfField:enabled}));
    assert.equal(grainRows()[3].m_value,enabled);
}
console.log("Depth of Field checkbox works independently of grain");

const grid=new Grid();
Object.assign(grid,{columns:1,link:{active:true,selected:true},selectionGraph:[null,"first",null,"last",null],focusedIndex:1});
grid.navigate(0);assert.equal(grid.focusedLink,"last");
grid.navigate(1);assert.equal(grid.focusedLink,"first");
grid.navigate(1);assert.equal(grid.focusedLink,"last");
grid.link.selected=false;grid.navigate(1);assert.equal(grid.focusedLink,"last");
grid.link.selected=true;grid.columns=2;grid.navigate(1);assert.equal(grid.focusedLink,"last");
console.log("Vertical menus wrap at both ends and skip disabled rows");

function enhancedGlobalRow(quality, rt) {
    graphics.renderProperty({m_strNameLocID:"MENU_OPTIONS_RT_REFLECTION_QUALITY", m_value:rt}, 1);
    const [stock, enhanced] = graphics.renderProperty({m_strNameLocID:"MENU_OPTIONS_SDF_QUALITY", m_value:quality}, 2);
    assert.ok(stock);
    return enhanced.property;
}
listeners.focus();
requests.shift().reply(200, JSON.stringify({enhancedGlobalSupported:1, enhancedGlobal:0}));
assert.equal(enhancedGlobalRow(0, 0).m_bIsDisabled, true);
for (const quality of [1, 2]) {
    assert.equal(enhancedGlobalRow(quality, 0).m_bIsDisabled, false);
    assert.equal(enhancedGlobalRow(quality, 1).m_bIsDisabled, true);
}
const enhanced = enhancedGlobalRow(2, 0);
assert.equal(enhanced.m_value, false);
engine.trigger("OnBoolControlTrialPropertySet", enhanced.m_iPropertyID, true);
const toggleEnhanced = requests.shift();
assert.ok(toggleEnhanced.url.endsWith("/enhancedGlobal/on"));
toggleEnhanced.reply(200, JSON.stringify({enhancedGlobalSupported:1, enhancedGlobal:1}));
assert.equal(enhancedGlobalRow(2, 0).m_value, true);
listeners.focus();
requests.shift().reply(200, JSON.stringify({enhancedGlobalSupported:0, enhancedGlobal:0}));
assert.equal(enhancedGlobalRow(2, 0).m_bIsDisabled, true);
console.log("Enhanced Global Reflections menu gates and preference routing passed");

const choices=["LOW","MEDIUM","HIGH","ULTRA","CUSTOM"].map((name,i)=>({m_value:i+7,m_strLabelLocID:"MENU_OPTIONS_"+name}));
const preset = {m_iPropertyID:572, m_strNameLocID:"MENU_OPTIONS_QUALITY_PRESET",m_vecPossibleValues:choices};
const menu=graphics.renderProperty(preset,0);
const labels=["Custom","Ultra Low","Low","Medium","High","Ultra","RT","RT Ultra"];
assert.deepEqual(Array.from(menu.props.options,choice=>choice.label),labels);
for(const [index,name] of labels.slice(1).entries()){
    const start=events.length;
    engine.trigger("OnStringControlTrialPropertySet",String(menu.props.propertyId),name);
    assert.ok(events.slice(start).some(e=>e[0]==="OnEnumGraphicsPropertySet" && e[1]===572 && e[2]===[7,7,8,9,10,9,10][index]));
    const routes=[];
    while(requests.length){
        const request=requests.shift();routes.push(request.url);request.reply(200,"{}");
    }
    assert.ok(routes.some(url=>url.endsWith("/graphicsPreset/"+name.toLowerCase().replace(/ /g,""))));
}
console.log("Seven quality presets route to their native base tier and mod settings");
