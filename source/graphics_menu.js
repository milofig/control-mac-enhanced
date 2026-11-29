(function () {
    var url = "__CONTROL_METALFX_ENDPOINT__";
    var state = {}, tab, cheatsTab, pending = [], busy = false;
    function send(action) {
        if (action.indexOf("rate/") === 0 && pending.length && pending[pending.length-1].indexOf("rate/") === 0)
            pending.pop();
        pending.push(action);
        pump();
    }
    function pump() {
        if (busy || !pending.length) return;
        busy = true;
        var action = pending.shift(), req = new XMLHttpRequest();
        req.open(action === "state" ? "GET" : "POST", url + "/" + action, true);
        req.timeout = 3000;
        req.onloadend = function () {
            var cheatAction = action.indexOf("cheats/") === 0;
            if (req.status === 200) {
                if (cheatAction) cheatStates = JSON.parse(req.responseText);
                else if (!pending.length) state = JSON.parse(req.responseText);
            }
            if (action.indexOf("cheats/enabled/") === 0) {
                cheatMasterPending = false;
                if (req.status !== 200) cheatMasterFailed = true;
            }
            busy = false;
            if (tab && !pending.length) tab.forceUpdate();
            if (cheatsTab && !pending.length) cheatsTab.forceUpdate();
            pump();
        };
        req.send();
    }
    window.webpackJsonp.push([["control-metal-menu"], {
        "control-metal-settings": function (module, exports, require) {
            var options = require("./northlight/LinkComponents/OptionsTab/OptionsTab.tsx");
            var types = require("./northlight/types.ts");
            var tr = require("./northlight/utils/translate.ts");
            var originalTranslate = tr.default;
            var labels = {
                CONTROL_FPS: "Enable In-Game HUD",
                CONTROL_FPS_INFO: "Shows displayed FPS, average time between displayed frames, output resolution, and whether generated frames are reaching the display.",
                CONTROL_ASPECT: "Aspect Ratio",
                CONTROL_ASPECT_INFO: "Choose the shape of the output image. Native uses the usable display area. Native (Full Height) uses the camera area after restarting the game. Move the pointer to the top edge to show the menu bar.",
                CONTROL_MFX_FG: "Frame Generation (MetalFX)",
                CONTROL_MFX_RR: "MetalFX Ray Denoising",
                CONTROL_MFX_RR_INFO: "Uses the MetalFX temporal denoised upscaler to reduce noise in ray-traced lighting during upscaling. Enabling this turns off MSAA. We recommend leaving MSAA off, but you can turn it back on.",
                CONTROL_MFX_FG_INFO: "Inserts interpolated frames between rendered gameplay frames. Pausing returns presentation to the game.",
                CONTROL_MFX_REFLECTION_INFO: "Off disables ray-traced reflections. Medium uses half the reflection filter passes of High at the same ray sample count.",
                CONTROL_RATE_INFO: "Sets the gameplay frame-rate target with VSync enabled, from 30 to 120 FPS.",
                CONTROL_OUTPUT_INFO: "Sets the output resolution within the selected aspect ratio.",
                CONTROL_MFX_REFLECTION: "Ray Traced Reflection Quality"
            };
            tr.default = function (key) { if(key==="CONTROL_RATE")return originalTranslate.call(this,"MENU_OPTIONS_FRAME_RATE");
                if(key==="CONTROL_OUTPUT")return originalTranslate.call(this,"MENU_OPTIONS_OUTPUT_RESOLUTION");
                return labels[key] || originalTranslate.apply(this, arguments); };
            var proto = options.default.prototype;
            var render = proto.renderProperty, unmount = proto.componentWillUnmount;
            var ids = { fg: 80001, rr: 80002, quality: 80003, rate: 80004, aspect: 80005, output: 80006, fps: 80007 };
            function model(key, label, type, value) {
                return {m_iPropertyID:ids[key], m_strNameLocID:label, m_eDataType:type, m_value:value};
            }
            function toggle(key, label) {
                var p = model(key,label,types.DataType.BOOLEAN,!!state[key]);
                p.m_bIsDisabled = !state[key+"Supported"];
                var row=options.renderToggle(p,types.OptionsEventType.Bool,"ControlTrial",false);
                return React.cloneElement(row,{key:key+(p.m_bIsDisabled?"-disabled":"-enabled")});
            }
            var React=require("./node_modules/react/index.js");
            var DropDown=require("./northlight/LinkComponents/OptionsTab/OptionsDropDown.tsx").default;
            var groups=[], output, selectedGroup="", lastSelection="";
            var ratios=[[4,3],[16,10],[16,9],[21,9],[32,9]];
            function groupFor(w,h){
                var closest=ratios.reduce(function(best,ratio){
                    function error(r){return Math.abs(Math.log((w/h)/(r[0]/r[1])));}
                    return error(ratio)<error(best)?ratio:best;
                });
                return closest.join(":");
            }
            function dropdown(id,label,values,current,disabled,key){
                var initial=values.filter(function(o){return o.value===current;})[0] || values[0];
                var property=model(id,label,types.DataType.STRING,current);
                return React.createElement(DropDown,{
                    key:key,property:property,propertyId:ids[id],section:"ControlTrial",valueDataType:types.DataType.STRING,
                    options:values,initialValue:initial,label:label,localizeLabels:false,isDisabled:disabled
                });
            }
            function dimensions(v){return [v.m_iResolutionX,v.m_iResolutionY];}
            function buildGroups(p){
                output=p;groups=[];
                var panel=state.panel || [0,0],current=dimensions(p.m_value);
                function add(w,h,name){
                    if(!(w>0 && h>0))return;
                    var group=groups.filter(function(g){return g.name===name;})[0];
                    if(!group){group={name:name,modes:[]};groups.push(group);}
                    var key=w+"x"+h;
                    if(!group.modes.some(function(v){return v.value===key;}))
                        group.modes.push({value:key,label:w+" × "+h,w:w,h:h});
                }
                function addMode(w,h){
                    if(w===panel[2] && h===panel[3]){add(w,h,"Native (Full Height)");return;}
                    var standard=groupFor(w,h);
                    var native=panel[0]>0 && Math.abs(w*panel[1]/panel[0]-h)<=1;
                    var ratio=standard.split(":");
                    if(!native || Math.abs(w/h/(ratio[0]/ratio[1])-1)<0.016)add(w,h,standard);
                    if(native)add(w,h,"Native");
                }
                Array.from(p.m_vecPossibleValues).forEach(function(o){var v=dimensions(o.m_value);addMode(v[0],v[1]);});
                if(panel[0]>0 && panel[1]>0){
                    ratios.forEach(function(r){
                        var w=panel[0],h=panel[1];
                        if(w*r[1]<=h*r[0])h=Math.round(w*r[1]/r[0]);
                        else w=Math.round(h*r[0]/r[1]);
                        add(w,h,r.join(":"));
                    });
                    add(panel[0],panel[1],"Native");
                    add(panel[2],panel[3],"Native (Full Height)");
                }
                addMode(current[0],current[1]);
                var cur=current.join("x"), selectionKey=cur+"/"+panel.join("x");
                var matching=groups.filter(function(g){return g.modes.some(function(o){return o.value===cur;});});
                var actual=matching.filter(function(g){return g.name===selectedGroup;})[0] ||
                           matching.filter(function(g){return g.name==="Native";})[0] || matching[0];
                if(lastSelection!==selectionKey){selectedGroup=actual.name;lastSelection=selectionKey;}
                if(state.heightPending && panel[2]>0)selectedGroup="Native (Full Height)";
                var g=groups.filter(function(g){return g.name===selectedGroup;})[0] || actual;
                selectedGroup=g.name;
                return [dropdown("aspect","CONTROL_ASPECT",groups.map(function(g){return {value:g.name,label:g.name==="Native (Full Height)"?g.name+" — restart required":g.name};}),g.name,p.m_bIsDisabled,"control-aspect-"+groups.map(function(g){return g.name;}).join("/")),
                        dropdown("output","CONTROL_OUTPUT",g.modes,cur,p.m_bIsDisabled,"control-output-"+g.name)];
            }
            function applyMode(mode){
                if(state.panel && mode.w===state.panel[2] && mode.h===state.panel[3]){
                    if(output.m_value.m_iResolutionY!==mode.h || output.m_value.m_iResolutionX!==mode.w){
                        state.heightPending=true;send("height/on");
                    }
                    return;
                }
                if(state.heightPending){state.heightPending=false;send("height/off");}
                trigger.call(engine,"OnDisplayModeGraphicsPropertySet",output.m_iPropertyID,mode.w,mode.h);
            }
            window.addEventListener("resize",function(){if(tab)send("state");});
            window.addEventListener("focus",function(){if(tab)send("state");});
            // The controller grid follows link registration order by default. Rows
            // mounted again after a capability or resolution update register last.
            var Grid=require("./northlight/Behaviours/GridSelection.ts").default;
            var Description=require("./northlight/Link/Description.ts").default;
            var stockChildren=Grid.prototype.getSortedChildren, rowLabels=[];
            Grid.prototype.getSortedChildren=function(){
                var children=stockChildren.call(this);
                function label(link){
                    var d=link.getBehaviour(Description);
                    return d && d.mainDescription;
                }
                if(!children.some(function(link){return label(link)==="CONTROL_ASPECT";}))return children;
                function rank(link){
                    var i=rowLabels.indexOf(label(link));
                    return i<0?rowLabels.length:i;
                }
                return children.sort(function(a,b){return rank(a)-rank(b);});
            };
            var stockOptions=proto.renderOptions;
            proto.renderOptions=function(){
                if(this.props.sectionType!=="Graphics")return stockOptions.call(this);
                rowLabels=[];
                return React.Children.toArray(stockOptions.call(this));
            };
            var reflection, syncProperty, msaaProperty;
            proto.renderProperty = function (p, index) {
                var row = render.call(this,p,index);
                if (this.props.sectionType !== "Graphics") return row;
                if (tab !== this) {tab = this; send("state");}
                var names={
                    MENU_OPTIONS_OUTPUT_RESOLUTION:["CONTROL_ASPECT","CONTROL_OUTPUT"],
                    MENU_OPTIONS_VSYNC:["CONTROL_MFX_FG",p.m_strNameLocID,"CONTROL_FPS"],
                    MENU_OPTIONS_RT_REFLECTION_QUALITY:["CONTROL_MFX_REFLECTION","CONTROL_MFX_RR"],
                    MENU_OPTIONS_FRAME_RATE:[syncProperty && syncProperty.m_value?"CONTROL_RATE":p.m_strNameLocID]
                };
                rowLabels.push.apply(rowLabels,names[p.m_strNameLocID] || [p.m_strNameLocID]);
                switch (p.m_strNameLocID) {
                case "MENU_OPTIONS_ANTI_ALIASING_QUALITY":msaaProperty=p;return row;
                case "MENU_OPTIONS_OUTPUT_RESOLUTION":return buildGroups(p);
                case "MENU_OPTIONS_VSYNC":
                    syncProperty = p;
                    return [toggle("fg","CONTROL_MFX_FG"),row,toggle("fps","CONTROL_FPS")];
                case "MENU_OPTIONS_FRAME_RATE":
                    if (!syncProperty || !syncProperty.m_value) return row;
                    var slider = model("rate","CONTROL_RATE",types.DataType.INTEGER,state.rate || p.m_value || 120);
                    slider.m_maxValue=120; slider.m_minValue=30; slider.m_valueStep=1;
                    return options.renderSlider(slider,types.OptionsEventType.Int,"ControlTrial");
                case "MENU_OPTIONS_RT_REFLECTION_QUALITY":
                    reflection=p;
                    var quality=model("quality","CONTROL_MFX_REFLECTION",types.DataType.ENUM,p.m_value ? (state.medium !== false ? 1 : 2) : 0);
                    quality.m_bIsDisabled=p.m_bIsDisabled;
                    quality.m_vecPossibleValues=["MENU_OPTIONS_OFF","MENU_OPTIONS_MEDIUM","MENU_OPTIONS_HIGH"].map(function(label,i){
                        return {m_value:i,m_strLabelLocID:label};
                    });
                    var choices=options.renderChoices(quality,types.OptionsEventType.Enum,true,"ControlTrial");
                    var titleMode=require("./northlight/Link/Description.ts").DescriptionMode.TITLE_ONLY;
                    return [React.cloneElement(choices,{descriptionMode:titleMode}),toggle("rr","CONTROL_MFX_RR")];
                }
                return row;
            };
            proto.componentWillUnmount=function(){
                if(tab===this){tab=null;reflection=null;syncProperty=null;msaaProperty=null;}
                if(unmount)unmount.call(this);
            };
            var trigger=engine.trigger;
            engine.trigger=function(event,id,value){
                if(event==="OnStringControlTrialPropertySet" && output){
                    if(id===ids.aspect){
                        var group=groups.filter(function(g){return g.name===value;})[0];
                        if(group){selectedGroup=value;
                            var width=output.m_value.m_iResolutionX;
                            var closest=group.modes.reduce(function(a,b){return Math.abs(a.w-width)<=Math.abs(b.w-width)?a:b;});
                            if(value==="Native")closest=group.modes.filter(function(m){return m.w===state.panel[0] && m.h===state.panel[1];})[0] || closest;
                            applyMode(closest);tab.forceUpdate();}
                        return;
                    }
                    if(id===ids.output){
                        groups.filter(function(g){return g.name===selectedGroup;}).forEach(function(g){g.modes.forEach(function(m){if(m.value===value)applyMode(m);});});
                        return;
                    }
                }
                if (event==="OnBoolGraphicsPropertySet" && syncProperty && syncProperty.m_iPropertyID===id)
                    send("sync/"+(value?"on":"off"));
                if (event==="OnEnumControlTrialPropertySet" && id===ids.quality && reflection){
                    if (!!reflection.m_value !== !!value)
                        trigger.call(engine,"OnBoolGraphicsPropertySet",reflection.m_iPropertyID,!!value);
                    if(value){state.medium=value===1;send("medium/"+(state.medium?"on":"off"));}return;
                }
                if (event==="OnIntControlTrialPropertySet" && id===ids.rate){
                    state.rate=Math.min(120,Math.max(30,Math.round(value)));
                    send("rate/"+state.rate);return;
                }
                if (event==="OnBoolControlTrialPropertySet" && (id===ids.rr || id===ids.fg || id===ids.fps)){
                    var key=id===ids.rr?"rr":id===ids.fps?"fps":"fg";
                    if(key==="rr" && value && msaaProperty){
                        var off=Array.from(msaaProperty.m_vecPossibleValues).filter(function(choice){
                            return choice.m_strLabelLocID==="MENU_OPTIONS_OFF";
                        })[0];
                        if(off && msaaProperty.m_value!==off.m_value)
                            trigger.call(engine,"OnEnumGraphicsPropertySet",msaaProperty.m_iPropertyID,off.m_value);
                    }
                    state[key]=!!value;
                    send(key+"/"+(value?"on":"off"));return;
                }
                return trigger.apply(this,arguments);
            };
var cheatItems = [
    ["melee", "Melee"], ["launch", "Launch"], ["evade", "Evade"],
    ["shield", "Shield"], ["seize", "Seize"], ["levitate", "Levitate"],
    ["ground_slam", "Ground Slam"], ["shape", "Shape"], ["fracture", "Fracture"],
    ["grip", "Grip"], ["shatter", "Shatter"], ["spin", "Spin"],
    ["pierce", "Pierce"], ["charge", "Charge"], ["surge", "Surge"],
    ["restricted_areas", "Allow powers and weapons in restricted areas"]
];
labels.CONTROL_CHEATS = "Cheats";
var cheatStates = {};
var cheatReadStatus = "loading";
var cheatRefreshTimer;
var cheatMasterPending = false;
var cheatMasterFailed = false;
function readCheatStates(page) {
    var request = new XMLHttpRequest();
    request.open("GET", url + "/cheats/state", true);
    request.timeout = 3000;
    function finish(status, states) {
        if (page !== cheatsTab) return;
        var changed = status !== cheatReadStatus || JSON.stringify(states) !== JSON.stringify(cheatStates);
        cheatReadStatus = status;
        cheatStates = states;
        if (changed) page.forceUpdate();
        cheatRefreshTimer = setTimeout(function () {
            if (page === cheatsTab) readCheatStates(page);
        }, 3000);
    }
    request.onload = function () {
        if (request.status === 200) {
            try { finish("ready", JSON.parse(request.responseText)); return; }
            catch (error) {}
        }
        finish("failed", {});
    };
    request.onerror = request.ontimeout = function () { finish("failed", {}); };
    request.send();
}
var cheatPromptOpen = false;
labels.CONTROL_CHEATS_FIRST = "We recommend playing Control normally first.";
labels.CONTROL_CHEATS_SECOND = "Selected cheats stay active across play sessions until disabled.";
labels.CONTROL_CHEATS_CONFIRM = "Borrowed powers and weapons are temporary. Story progress still saves normally. Enable cheats?";

function finishCheatPrompt(enable) {
    if (!cheatPromptOpen) return;
    cheatPromptOpen = false;
    if (enable && cheatsTab && cheatStates.available) {
        cheatMasterPending = true;
        cheatMasterFailed = false;
        send("cheats/enabled/on");
    }
    if (cheatsTab) cheatsTab.forceUpdate();
}
var flightAxes = ["height", "duration"];
labels.CONTROL_FLIGHT_HEIGHT = "Levitate maximum height";
labels.CONTROL_FLIGHT_HEIGHT_INFO = "Hold Jump to ascend. 100% uses the normal ascent limit.";
labels.CONTROL_FLIGHT_DURATION = "Levitate hover duration";
labels.CONTROL_FLIGHT_DURATION_INFO = "Scales hover time with your current upgrades. 100% uses normal duration.";

function renderCheatSwitch(item, index, label) {
    var property = {m_iPropertyID:81000+index, m_eDataType:types.DataType.BOOLEAN,
        m_strNameLocID:label, m_value:!!(item && (item.earned || item.override)),
        m_bIsDisabled:!item || item.earned || typeof item.override !== "boolean"};
    var row = options.renderToggle(property,types.OptionsEventType.Bool,"ControlCheats",false);
    return React.cloneElement(row,{descriptionMode:require("./northlight/Link/Description.ts").DescriptionMode.TITLE_ONLY});
}

function renderFlightSlider(axis,index) {
    var label = "CONTROL_FLIGHT_"+axis.toUpperCase();
    var property = {m_iPropertyID:81100+index,m_eDataType:types.DataType.INTEGER,
        m_strNameLocID:label,m_value:cheatStates.flight[axis],
        m_minValue:100,m_maxValue:200,m_valueStep:1};
    var row = options.renderSlider(property,types.OptionsEventType.Int,"ControlCheats");
    return React.cloneElement(row,{strValuePostfix:"%"});
}
var renderOtherOptions = proto.renderOptions;
proto.renderOptions = function () {
    if (this.props.sectionType !== "Cheats") return renderOtherOptions.call(this);
    if (cheatsTab !== this) { cheatsTab = this; cheatStates = {}; cheatReadStatus = "loading"; readCheatStates(this); }
    if (cheatReadStatus !== "ready" || !Object.keys(cheatStates).length) {
        var message = cheatReadStatus === "loading" ? "Reading checkpoint…" :
            cheatReadStatus === "failed" ? "Could not read cheat settings. Retrying…" :
            "No verified unlocks to display for this checkpoint. Manual unlocks are not available in this build.";
        return [React.createElement("div", {key:"cheat-status"}, message)];
    }
    if (!cheatStates.available && cheatStates.unavailableReason)
        return [React.createElement("div", {key:"cheats-unavailable"}, cheatStates.unavailableReason)];
    labels.CONTROL_ENABLE_CHEATS = "Enable Cheats Use";
    labels.CONTROL_ENABLE_CHEATS_INFO = "Enabled cheats. Cheats, when enabled, persist across play sessions, but do not affect game saves (abilities enabled do not get saved to your save file). Cheat options become grayed out and cannot be selected once that ability has been unlocked within the story.";
    var master = options.renderToggle({m_iPropertyID:81200,m_eDataType:types.DataType.BOOLEAN,
        m_strNameLocID:"CONTROL_ENABLE_CHEATS",m_value:!!cheatStates.enabled,
        m_bIsDisabled:!cheatStates.available || cheatMasterPending},types.OptionsEventType.Bool,"ControlCheats",true);
    var rows = [master];
    if (cheatMasterFailed)
        rows.push(React.createElement("div", {key:"cheat-toggle-error"}, "Could not update cheats. Try again."));
    if (cheatPromptOpen) {
        rows.push(React.createElement(require("./northlight/components/ConfirmBox/ConfirmBox.tsx").default, {
            key:"cheats-enable-confirm", titleLocId:"CONTROL_CHEATS",
            warningStepsLocIds:["CONTROL_CHEATS_FIRST","CONTROL_CHEATS_SECOND","CONTROL_CHEATS_CONFIRM"],
            hold:false, onConfirm:function () { finishCheatPrompt(true); },
            onCancel:function () { finishCheatPrompt(false); }
        }));
        return rows;
    }
    if(!cheatStates.enabled) return rows;
    if (cheatStates.borrowingAvailable === false)
        rows.push(React.createElement("div",{key:"borrow-status"},
            "Borrowed powers and weapons are currently unavailable."));
    cheatItems.forEach(function (entry,index) {
        var item = cheatStates[entry[0]], label = "CONTROL_CHEAT_" + entry[0];
        labels[label] = entry[1];
        labels[label + "_INFO"] = item && item.earned ? "Unlocked in game." :
            item ? "Temporarily grant this item during play." : "Manual unlock unavailable.";
        if (entry[0] === "restricted_areas") labels[label + "_INFO"] = "Keep combat controls available in areas that normally holster the Service Weapon.";
        rows.push(renderCheatSwitch(item,index,label));
        if (entry[0] === "levitate" && cheatStates.flight)
            flightAxes.forEach(function (axis,i) { rows.push(renderFlightSlider(axis,i)); });
    });
    return rows;
};
var unmountOptions = proto.componentWillUnmount;
proto.componentWillUnmount = function () {
    if (cheatsTab === this) { cheatsTab = null; cheatPromptOpen = false; clearTimeout(cheatRefreshTimer); }
    if (unmountOptions) unmountOptions.call(this);
};
var triggerOther = engine.trigger;
engine.trigger = function (event, id, value) {
    if (event === "OnIntControlCheatsPropertySet") {
        var axis = flightAxes[id-81100], percent = Number(value);
        if (!axis || !cheatStates.flight || percent !== Math.round(percent) || percent<100 || percent>200) return;
        if(cheatStates.enabled){cheatStates.flight[axis]=percent;send("cheats/flight/"+axis+"/"+percent); }
        return;
    }
    if (event !== "OnBoolControlCheatsPropertySet") return triggerOther.apply(this, arguments);
    if (id === 81200) {
        if (!cheatsTab || !cheatStates.available || cheatPromptOpen || cheatMasterPending) return;
        if (value && !cheatStates.enabled) {
            cheatPromptOpen = true;
        } else if (!value && cheatStates.enabled) {
            cheatMasterPending = true;
            cheatMasterFailed = false;
            send("cheats/enabled/off");
        }
        cheatsTab.forceUpdate();
        return;
    }
    if(!cheatStates.enabled)return;
    var entry = cheatItems[id-81000], item = entry && cheatStates[entry[0]];
    if (item && item.earned === false && typeof item.override === "boolean")
        {item.override=!!value;send("cheats/"+entry[0]+(value?"/on":"/off"));}
};

        }
    },[["control-metal-settings",0]]]);
})();
