const { strict: assert } = require("node:assert");
const fs = require("node:fs");
const vm = require("node:vm");
class Options {
    constructor() { this.props = { sectionType: "Cheats" }; }
    forceUpdate() { this.rows = this.renderOptions(); }
}
Options.prototype.renderProperty = function () { return {}; };
class Grid {}
class ConfirmBox {}
const options = {
    default: Options,
    renderToggle: (property, eventType, sectionType) => ({ property, eventType, sectionType }),
    renderSlider: property => ({property})
};
const react = {
    createElement: (type, props, text) => ({ type, props, text }),
    cloneElement: (row, extra) => ({...row, ...extra})
};
const names = {
    "OptionsTab.tsx": options,
    "types.ts": { DataType: {BOOLEAN: 1}, OptionsEventType: { Bool: "Bool", Int: "Int" } },
    "translate.ts": { default: x => x },
    "index.js": react,
    "GridSelection.ts": { default: Grid },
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
const resolutions=Options.prototype.renderProperty.call(graphics,{m_strNameLocID:"MENU_OPTIONS_RENDER_RESOLUTION",
    m_iPropertyID:2,m_value:{m_iResolutionX:1707,m_iResolutionY:700}},1).props.options;
assert.ok(resolutions.some(m=>m.value==="2560x1080" && m.label.includes("50%")));
assert.equal(resolutions[0].value,"5120x2160");
assert.ok(resolutions[0].label.includes("100%"));
assert.ok(resolutions.some(m=>m.value==="3413x1440" && m.label.endsWith("(67%)")));
assert.ok(resolutions.some(m=>m.value==="1707x720" && m.label.endsWith("(33%)")));
console.log("Ultrawide render fractions passed");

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
const grainState = {grainSupported:true,grain:1,grainStrength:85,grainSize:3};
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
assert.ok(grainRows().slice(1).every(p=>p.m_bIsDisabled));
console.log("Film Grain toggle, strength, size and disabled state passed");
