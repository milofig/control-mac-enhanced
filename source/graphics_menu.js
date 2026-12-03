(function () {
    var url = "__CONTROL_METALFX_ENDPOINT__";
    var state = {depthOfField:true}, tab, cheatsTab, pending = [], busy = false, cheatRevision = 0;
    var cheatStates = {}, cheatMasterPending = false, cheatMasterFailed = false;
    function send(action) {
        if ((action.indexOf("rate/") === 0 || action.indexOf("grainStrength/") === 0) && pending.length &&
            pending[pending.length-1].split("/")[0] === action.split("/")[0])
            pending.pop();
        if (action.indexOf("cheats/") === 0) ++cheatRevision;
        pending.push(action);
        pump();
    }
    function pump() {
        if (busy || !pending.length) return;
        busy = true;
        var action = pending.shift(), req = new XMLHttpRequest(), finished = false;
        req.open(action === "state" ? "GET" : "POST", url + "/" + action, true);
        req.timeout = 3000;
        function finish(ok) {
            if (finished) return;
            finished = true;
            var cheatAction = action.indexOf("cheats/") === 0;
            var response;
            if (ok && req.status === 200) {
                try { response = JSON.parse(req.responseText); }
                catch (error) {}
            }
            if (response) {
                if (cheatAction) {
                    ++cheatRevision;
                    cheatStates = response;
                } else if (!pending.length) state = response;
            }
            if (action.indexOf("cheats/enabled/") === 0) {
                cheatMasterPending = false;
                cheatMasterFailed = !response;
            }
            busy = false;
            if (tab && !pending.length) tab.forceUpdate();
            if (cheatsTab && !pending.length) cheatsTab.forceUpdate();
            pump();
        }
        req.onload = function () { finish(true); };
        req.onerror = req.ontimeout = req.onabort = function () { finish(false); };
        try { req.send(); }
        catch (error) { finish(false); }
    }
    window.webpackJsonp.push([["control-metal-menu"], {
        "control-metal-settings": function (module, exports, require) {
            var options = require("./northlight/LinkComponents/OptionsTab/OptionsTab.tsx");
            var types = require("./northlight/types.ts");
            var tr = require("./northlight/utils/translate.ts");
            var originalTranslate = tr.default;
            var labels = {
                CONTROL_GRAIN_STRENGTH: "Grain Strength", CONTROL_GRAIN_SIZE: "Grain Size",
                CONTROL_DOF: "Depth of Field",
                CONTROL_FINE: "Fine", CONTROL_MEDIUM: "Medium", CONTROL_COARSE: "Coarse",
                CONTROL_FPS: "Enable In-Game HUD",
                CONTROL_FPS_INFO: "Shows displayed FPS, average time between displayed frames, output resolution, and whether generated frames are reaching the display.",
                CONTROL_ASPECT: "Aspect Ratio",
                CONTROL_ASPECT_INFO: "Choose the shape of the output image. Native uses the usable display area. Native (Full Height) uses the camera area after restarting the game. Move the pointer to the top edge to show the menu bar.",
                CONTROL_MFX_FG: "Frame Generation (MetalFX)",
                CONTROL_MFX_FG_INFO: "Inserts interpolated frames between rendered gameplay frames. Pausing returns presentation to the game.",
                CONTROL_ENHANCED_GLOBAL:"Enhanced Global Reflections",
                CONTROL_ENHANCED_GLOBAL_INFO:"Reduces sparkle on rough reflective surfaces. Applies with Global Reflections set to Medium or High and ray-traced reflections off.",
                CONTROL_MFX_REFLECTION_INFO: "Start with No Smoothing with MetalFX upscaling. Choose 1×, 2× or 4× to add filter passes if reflections look grainy. More passes soften reflection detail.",
                CONTROL_REMEMBER_RATE: "Remember refresh rate when reconnecting to this display",
                CONTROL_REMEMBER_RATE_INFO: "Restore this display’s selected FPS cap when the game returns to it.",
                CONTROL_RATE_INFO: "Caps the frame rate when VSync is enabled. The game can run below this limit.",
                CONTROL_OUTPUT: "Display Resolution",
                CONTROL_OUTPUT_INFO: "Sets the output resolution within the selected aspect ratio.",
                CONTROL_MFX_REFLECTION: "RT Reflection Smoothing",
                CONTROL_SMOOTH_NONE: "No Smoothing", CONTROL_SMOOTH_ONE: "1×", CONTROL_SMOOTH_TWO: "2×", CONTROL_SMOOTH_FOUR: "4×"
            };
            tr.default = function (key) { if(key==="CONTROL_RATE")return originalTranslate.call(this,"MENU_OPTIONS_FRAME_RATE");
                return labels[key] || originalTranslate.apply(this, arguments); };
            var proto = options.default.prototype;
            var render = proto.renderProperty, unmount = proto.componentWillUnmount;
            var ids = { fg: 80001, quality: 80003, rate: 80004, aspect: 80005, output: 80006, fps: 80007, renderSize: 80008, rememberRate: 80009, grain: 80010, grainStrength: 80011, grainSize: 80012, depthOfField: 80013, enhancedGlobal: 80014, preset: 80015 };
            function model(key, label, type, value) {
                return {m_iPropertyID:ids[key], m_strNameLocID:label, m_eDataType:type, m_value:value};
            }
            function toggle(key, label, disabled) {
                var p = model(key,label,types.DataType.BOOLEAN,!!state[key]);
                p.m_bIsDisabled = !!disabled || (key==="rememberRate" ? !state.maxRate : !state[key+"Supported"]);
                var row=options.renderToggle(p,types.OptionsEventType.Bool,"ControlTrial",false);
                return React.cloneElement(row,{key:key+(p.m_bIsDisabled?"-disabled":"-enabled")});
            }
            var React=require("./node_modules/react/index.js");
            var DropDown=require("./northlight/LinkComponents/OptionsTab/OptionsDropDown.tsx").default;
            var groups=[], output, renderProperty, renderScale, pendingScale, scaleTimer, selectedGroup="", lastSelection="";
            var ratios=[[4,3],[16,10],[16,9],[21,9],[32,9]];
            function groupFor(w,h){
                var match=ratios.find(function(r){return Math.abs(h-w*r[1]/r[0])<=1;});
                return match && match.join(":");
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
                    if(panel[0]>0 && (w>panel[0] || h>panel[1]))return;
                    if(standard)add(w,h,standard);
                    if(native)add(w,h,"Native");
                    if(!native && !standard && w===current[0] && h===current[1])add(w,h,"Current");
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
                    add(Math.round(panel[0]*0.75),Math.round(panel[1]*0.75),"Native");
                    add(panel[2],panel[3],"Native (Full Height)");
                }
                addMode(current[0],current[1]);
                if(!groups.some(function(g){return g.modes.some(function(m){return m.w===current[0] && m.h===current[1];});}))
                    add(current[0],current[1],"Current");
                if(!groups.length)return null;
                groups.forEach(function(group){group.modes.sort(function(a,b){return b.w-a.w || b.h-a.h;});});
                var cur=current.join("x"), selectionKey=cur+"/"+panel.join("x");
                var matching=groups.filter(function(g){return g.modes.some(function(o){return o.value===cur;});});
                var actual=matching.filter(function(g){return g.name===selectedGroup;})[0] ||
                           matching.filter(function(g){return g.name==="Native";})[0] || matching[0] || groups.find(function(g){return g.name==="Native";}) || groups[0];
                if(lastSelection!==selectionKey){selectedGroup=actual.name;lastSelection=selectionKey;}
                if(state.heightPending && panel[2]>0)selectedGroup="Native (Full Height)";
                var g=groups.filter(function(g){return g.name===selectedGroup;})[0] || actual;
                selectedGroup=g.name;
                return [dropdown("aspect","CONTROL_ASPECT",groups.map(function(g){return {value:g.name,label:g.name==="Native (Full Height)"?g.name+" — restart required":g.name};}),g.name,p.m_bIsDisabled,"control-aspect-"+g.name+"-"+groups.map(function(g){return g.name;}).join("/")),
                        dropdown("output","CONTROL_OUTPUT",g.modes,cur,p.m_bIsDisabled,"control-output-"+g.name+"-"+panel.join("x")+"-"+cur)];
            }
            // Each slider tick is a quarter percent. A narrow detent keeps the
            // six common scales easy to hit. Keep the thumb's tick while it
            // crosses the detent so controller navigation can leave either side.
            function buildScale(size) {
                var anchors=[25,100/3,50,200/3,75,100];
                var modes=[], labels=[], stops=anchors.slice();
                for(var tick=0;tick<=300;tick++){
                    stops.push(25+tick/4);
                }
                // Additional thumb travel at each anchor preserves every ordinary step.
                stops=stops.concat(anchors).sort(function(a,b){return a-b;});
                stops.forEach(function(percent){
                    var fraction=percent/100;
                    var w=Math.max(1,Math.round(size[0]*fraction)),h=Math.max(1,Math.round(size[1]*fraction));
                    modes.push({w:w,h:h});
                    labels.push((anchors.indexOf(percent)>=0 ? Math.round(percent) : percent)+"%\n"+w+" × "+h);
                });
                var marks=anchors.map(function(percent){
                    var middle=(stops.indexOf(percent)+stops.lastIndexOf(percent))/2;
                    return {percent:Math.round(percent),tick:Math.round(middle),position:100*middle/(stops.length-1)};
                });
                return {size:size,modes:modes,labels:labels,marks:marks,tick:-1};
            }
            function flushScale(){
                clearTimeout(scaleTimer);
                var change=pendingScale;
                pendingScale=null;
                if(change && renderProperty && !renderProperty.m_bIsDisabled &&
                   (renderProperty.m_value.m_iResolutionX!==change.w || renderProperty.m_value.m_iResolutionY!==change.h) &&
                   dimensions(output.m_value).join("x")===change.output)
                    trigger.call(engine,"OnDisplayModeGraphicsPropertySet",renderProperty.m_iPropertyID,change.w,change.h);
            }
            function renderResolution(p) {
                if(!output || !output.m_value) return null;
                var size=dimensions(output.m_value), current=dimensions(p.m_value);
                if(!(size[0]>0 && size[1]>0)) return null;
                renderProperty=p;
                if(!renderScale || renderScale.size.join("x")!==size.join("x")){
                    pendingScale=null;
                    renderScale=buildScale(size);
                }
                var scale=renderScale, selected=scale.modes[scale.tick];
                if(!pendingScale && (!selected || selected.w!==current[0] || selected.h!==current[1])){
                    var closest=Infinity;
                    scale.modes.forEach(function(m,i){
                        var error=Math.abs(m.w-current[0])+Math.abs(m.h-current[1]);
                        if(error<closest){scale.tick=i;closest=error;}
                    });
                }
                labels.CONTROL_RENDER_SCALE=originalTranslate.call(tr,"MENU_OPTIONS_RENDER_RESOLUTION");
                var slider=model("renderSize","CONTROL_RENDER_SCALE",types.DataType.INTEGER,scale.tick);
                slider.m_minValue=0; slider.m_maxValue=scale.modes.length-1; slider.m_valueStep=1; slider.m_bIsDisabled=p.m_bIsDisabled;
                var control=React.cloneElement(options.renderSlider(slider,types.OptionsEventType.Int,"ControlTrial"),{
                    key:"render-scale-"+size.join("x"),strValues:scale.labels
                });
                // Match the stock label column, value box, and half-thumb inset.
                var ticks=scale.marks.map(function(mark){
                    return React.createElement("span",{key:mark.percent,onClick:function(){
                        if(p.m_bIsDisabled)return;
                        engine.trigger("OnIntControlTrialPropertySet",ids.renderSize,mark.tick);
                        if(tab)tab.forceUpdate();
                    },style:{
                        position:"absolute",left:mark.position+"%",top:0,transform:"translateX(-50%)",
                        fontSize:"1.25vh",whiteSpace:"nowrap",textAlign:"center",cursor:p.m_bIsDisabled?"default":"pointer",pointerEvents:"auto"
                    }},React.createElement("div",{style:{width:"1px",height:"0.6vh",backgroundColor:"currentColor",margin:"0 auto"}}),mark.percent+"%");
                });
                var legend=React.createElement("div",{className:"option",key:"render-stops","aria-hidden":true,
                    style:{minHeight:"2.5vh",pointerEvents:"none",alignItems:"flex-start"}},
                    React.createElement("div",{className:"options-tab__control-label"}),
                    React.createElement("div",{style:{width:"var(--options-tile-width)",position:"relative"}},
                        React.createElement("div",{style:{position:"absolute",left:"0.463vh",right:"13.463vh",top:0}},ticks)));
                return React.createElement("div",{className:"control-render-scale",key:"scale-"+size.join("x")},
                    React.createElement("style",null,
                        ".control-render-scale .slider__value{box-sizing:border-box;min-width:13vh;max-width:13vh;white-space:pre;line-height:1.06;font-size:1.45vh;}"+
                        ".control-render-scale .slider__range{min-width:0;} .control-render-scale .option:first-of-type{margin-bottom:0;}"),
                    control,legend);
            }
            function applyMode(mode){
                flushScale();
                if(state.panel && mode.w===state.panel[2] && mode.h===state.panel[3]){
                    if(output.m_value.m_iResolutionY!==mode.h || output.m_value.m_iResolutionX!==mode.w){
                        state.heightPending=true;send("height/on");
                    }
                    return;
                }
                if(state.heightPending){state.heightPending=false;send("height/off");}
                var follows=selectedGroup==="Native" && state.panel && mode.w===state.panel[0] && mode.h===state.panel[1];
                send("output/"+(follows?"native":mode.value));
                trigger.call(engine,"OnDisplayModeGraphicsPropertySet",output.m_iPropertyID,mode.w,mode.h);
            }
            window.addEventListener("resize",function(){if(tab)send("state");});
            window.addEventListener("focus",function(){if(tab)send("state");});
            // The controller grid follows link registration order by default. Rows
            // mounted again after a capability or resolution update register last.
            var Grid=require("./northlight/Behaviours/GridSelection.ts").default;
            var Description=require("./northlight/Link/Description.ts").default;
            var directions=require("./northlight/utils/grid-selection.ts").Direction;
            var stockNavigate=Grid.prototype.navigate;
            Grid.prototype.navigate=function(direction){
                if(!this.link.active || !this.link.selected || this.columns!==1 ||
                   (direction!==directions.UP && direction!==directions.DOWN))
                    return stockNavigate.call(this,direction);
                var before=this.focusedLink;
                stockNavigate.call(this,direction);
                if(!before || before!==this.focusedLink)return;
                var cells=this.selectionGraph, down=direction===directions.DOWN;
                for(var i=down?0:cells.length-1;i>=0 && i<cells.length;i+=down?1:-1){
                    if(cells[i]){
                        if(cells[i]!==before)this.setSelectedChild(cells[i]);
                        break;
                    }
                }
            };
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
            var reflection, syncProperty, upscaleProperty, reportedUpscale;
            var tiers=[
                {label:"Ultra Low", base:"LOW", scale:1/3},
                {label:"Low", base:"LOW", scale:0.4},
                {label:"Medium", base:"MEDIUM", scale:0.5},
                {label:"High", base:"HIGH", scale:2/3},
                {label:"Ultra", base:"ULTRA", scale:0.75},
                {label:"RT", base:"HIGH", scale:2/3, samples:1},
                {label:"RT Ultra", base:"ULTRA", scale:0.75, samples:2}
            ];
            var tierProperties={}, managedIDs={}, applying=false;
            var managedNames=/^MENU_OPTIONS_(QUALITY_PRESET|LOD.*|FAR_OBJECT.*|TEXTURE_.*|SHADOW_.*|VOLUMETRIC.*|VOLUME_LIGHT.*|FOLIAGE_QUALITY|HIGH_QUALITY_POST|VSYNC|SSR|SDF_QUALITY|SCREEN_SPACE_AMBIENT_OCCLUSION|ANTI_ALIASING_QUALITY|MOTION_BLUR|SSAA_METALFX|RT_.*|RENDER_RESOLUTION)$/;
            function setNative(name,desired){
                var p=tierProperties[name];
                if(!p)return;
                var value=desired,kind;
                if(p.m_eDataType===types.DataType.BOOLEAN || typeof p.m_value==="boolean"){
                    kind="Bool";value=typeof desired==="boolean"?desired:desired!=="OFF";
                }else if(p.m_eDataType===types.DataType.ENUM && p.m_vecPossibleValues && p.m_vecPossibleValues.length){
                    kind="Enum";
                    var choice=Array.from(p.m_vecPossibleValues).find(function(c){
                        var label=String(c.m_strLabelLocID).replace(/^MENU_OPTIONS_/,"");
                        return label===String(desired) || (desired==="OFF" && (label==="DISABLED" || label==="NONE")) ||
                            (typeof desired==="number" && (label==="X"+desired || Number(c.m_value)===desired && !isNaN(Number(label))));
                    });
                    if(!choice)return;
                    value=choice.m_value;
                }else {kind=p.m_eDataType===types.DataType.FLOAT?"Float":"Int";}
                engine.trigger("On"+kind+"GraphicsPropertySet",p.m_iPropertyID,value);
            }
            function applyTier(label){
                var index=tiers.findIndex(function(t){return t.label===label;});
                if(index<0)return;
                var tier=tiers[index],rt=!!tier.samples;
                var samples=tier.samples || (tierProperties.RT_SAMPLES_COUNT && tierProperties.RT_SAMPLES_COUNT.m_value);
                applying=true;
                try{
                    setNative("QUALITY_PRESET",tier.base);
                    setNative("RT_QUALITY_PRESET",rt?"HIGH":"OFF");
                    if(index===0){
                        setNative("TEXTURE_RESOLUTION","LOW");setNative("TEXTURE_FILTERING","LOW");
                        setNative("SCREEN_SPACE_AMBIENT_OCCLUSION",false);
                    }
                    if(index<2)setNative("SSR","OFF");
                    setNative("ANTI_ALIASING_QUALITY","OFF");
                    setNative("SSAA_METALFX",true);
                    setNative("MOTION_BLUR",false);
                    setNative("VSYNC",true);
                    ["RT_REFLECTION_QUALITY","RT_TRANSPARENT_QUALITY","RT_INDIRECT_DIFFUSE_QUALITY"].forEach(function(key){setNative(key,rt);});
                    setNative("RT_SPOT_CONTACT_SHADOW_QUALITY",index===6);
                    setNative("RT_DEBRIS_QUALITY",index===6);
                    if(samples)setNative("RT_SAMPLES_COUNT",samples);
                    if(output && renderProperty){
                        clearTimeout(scaleTimer);pendingScale=null;
                        var size=dimensions(output.m_value);
                        trigger.call(engine,"OnDisplayModeGraphicsPropertySet",renderProperty.m_iPropertyID,
                            Math.round(size[0]*tier.scale),Math.round(size[1]*tier.scale));
                    }
                    send("graphicsPreset/"+label.toLowerCase().replace(/ /g,""));
                }finally{applying=false;}
            }
            proto.renderProperty = function (p, index) {
                var row = render.call(this,p,index);
                if (this.props.sectionType !== "Graphics") return row;
                if (tab !== this) {tab = this; send("state");}
                tierProperties[p.m_strNameLocID.replace(/^MENU_OPTIONS_/,"")]=p;
                if(managedNames.test(p.m_strNameLocID))managedIDs[p.m_iPropertyID]=true;
                var names={
                    MENU_OPTIONS_OUTPUT_RESOLUTION:["CONTROL_ASPECT","CONTROL_OUTPUT"],
                    MENU_OPTIONS_RENDER_RESOLUTION:["CONTROL_RENDER_SCALE"],
                    MENU_OPTIONS_SDF_QUALITY:[p.m_strNameLocID,"CONTROL_ENHANCED_GLOBAL"],
                    MENU_OPTIONS_FILM_GRAIN:[p.m_strNameLocID,"CONTROL_GRAIN_STRENGTH","CONTROL_GRAIN_SIZE","CONTROL_DOF"],
                    MENU_OPTIONS_VSYNC:["CONTROL_MFX_FG",p.m_strNameLocID,"CONTROL_FPS"],
                    MENU_OPTIONS_RT_REFLECTION_QUALITY:[p.m_strNameLocID,"CONTROL_MFX_REFLECTION"],
                    MENU_OPTIONS_FRAME_RATE:syncProperty && syncProperty.m_value ? ["CONTROL_RATE","CONTROL_REMEMBER_RATE"] : [p.m_strNameLocID]
                };
                rowLabels.push.apply(rowLabels,names[p.m_strNameLocID] || [p.m_strNameLocID]);
                switch (p.m_strNameLocID) {
                case "MENU_OPTIONS_QUALITY_PRESET":
                    var tierIndex=(state.selectedTier || 0)-1;
                    var active=tiers[tierIndex] && (state.graphicsPresetMask & (1<<tierIndex)) ? tiers[tierIndex].label : "Custom";
                    return dropdown("preset",p.m_strNameLocID,["Custom"].concat(tiers.map(function(t){return t.label;})).map(function(name){
                        return {label:name,value:name};
                    }),active,p.m_bIsDisabled,"quality-tier-"+active);
                case "MENU_OPTIONS_SDF_QUALITY":
                    return [row,toggle("enhancedGlobal","CONTROL_ENHANCED_GLOBAL",p.m_bIsDisabled || !Number(p.m_value) || (reflection && Number(reflection.m_value)))];
                case "MENU_OPTIONS_FILM_GRAIN":
                    var strength=model("grainStrength","CONTROL_GRAIN_STRENGTH",types.DataType.INTEGER,state.grainStrength || 30);
                    strength.m_minValue=1; strength.m_maxValue=100; strength.m_valueStep=1;
                    var size=model("grainSize","CONTROL_GRAIN_SIZE",types.DataType.ENUM,state.grainSize || 1);
                    strength.m_bIsDisabled=size.m_bIsDisabled=!state.grain;
                    size.m_vecPossibleValues=["CONTROL_FINE","CONTROL_MEDIUM","CONTROL_COARSE"].map(function(label,i){
                        return {m_value:i+1,m_strLabelLocID:label};
                    });
                    return [toggle("grain",p.m_strNameLocID),options.renderSlider(strength,types.OptionsEventType.Int,"ControlTrial"),
                        options.renderChoices(size,types.OptionsEventType.Enum,true,"ControlTrial"),toggle("depthOfField","CONTROL_DOF")];
                case "MENU_OPTIONS_SSAA_METALFX":
                    upscaleProperty=p;
                    if(reportedUpscale!==!!p.m_value){reportedUpscale=!!p.m_value;send("upscaling/"+(reportedUpscale?"on":"off"));}
                    return row;
                case "MENU_OPTIONS_OUTPUT_RESOLUTION":return buildGroups(p);
                case "MENU_OPTIONS_RENDER_RESOLUTION":return renderResolution(p) || row;
                case "MENU_OPTIONS_VSYNC":
                    syncProperty = p;
                    return [toggle("fg","CONTROL_MFX_FG"),row,toggle("fps","CONTROL_FPS")];
                case "MENU_OPTIONS_FRAME_RATE":
                    if (!syncProperty || !syncProperty.m_value) return row;
                    var slider = model("rate","CONTROL_RATE",types.DataType.INTEGER,state.rate || state.maxRate || 60);
                    slider.m_maxValue=state.maxRate || 60; slider.m_minValue=Math.min(30,slider.m_maxValue); slider.m_valueStep=1;
                    return [options.renderSlider(slider,types.OptionsEventType.Int,"ControlTrial"),toggle("rememberRate","CONTROL_REMEMBER_RATE")];
                case "MENU_OPTIONS_RT_REFLECTION_QUALITY":
                    reflection=p;
                    var quality=model("quality","CONTROL_MFX_REFLECTION",types.DataType.ENUM,state.smoothing || 0);
                    quality.m_bIsDisabled=p.m_bIsDisabled || !p.m_value || state.smoothing===undefined;
                    quality.m_vecPossibleValues=["CONTROL_SMOOTH_NONE","CONTROL_SMOOTH_ONE","CONTROL_SMOOTH_TWO","CONTROL_SMOOTH_FOUR"].map(function(label,i){
                        return {m_value:[0,1,2,4][i],m_strLabelLocID:label};
                    });
                    var smoothing=options.renderChoices(quality,types.OptionsEventType.Enum,true,"ControlTrial");
                    var titleMode=require("./northlight/Link/Description.ts").DescriptionMode.TITLE_ONLY;
                    return [row,React.cloneElement(smoothing,{key:"rt-smoothing",descriptionMode:titleMode}),
                        React.createElement("div",{key:"rt-smoothing-help"},labels.CONTROL_MFX_REFLECTION_INFO)];
                }
                return row;
            };
            proto.componentWillUnmount=function(){
                if(tab===this){flushScale();renderScale=null;renderProperty=null;tab=null;tierProperties={};managedIDs={};reflection=null;syncProperty=null;}
                if(unmount)unmount.call(this);
            };
            var trigger=engine.trigger;
            engine.on("ShowMenu",function(menu){
                send(menu && menu.m_bIsPauseMenu ? "scene/off" : "scene/menu");
            });
            engine.trigger=function(event,id,value){
                if(event==="OnStringControlTrialPropertySet" && Number(id)===ids.preset){
                    if(value==="Custom")send("graphicsPreset/custom");else applyTier(value);
                    return;
                }
                if(!applying && state.selectedTier && ((managedIDs[id] && /^On(Bool|Int|Enum|DisplayMode)GraphicsPropertySet$/.test(event)) ||
                    (/ControlTrialPropertySet$/.test(event) && [ids.quality,ids.grain,ids.grainSize,ids.grainStrength,ids.depthOfField,ids.enhancedGlobal,ids.renderSize].indexOf(Number(id))>=0))){
                    state.selectedTier=0;send("graphicsPreset/custom");
                }
                if(event==="OnContinueGameClicked" || event==="OnNewGameClicked" || event==="OnResumeClicked")
                    send("scene/on");
                if(event==="OnStringControlTrialPropertySet" && output){
                    if(id===ids.aspect){
                        var group=groups.filter(function(g){return g.name===value;})[0];
                        if(group){selectedGroup=value;
                            applyMode(group.modes[0]);tab.forceUpdate();}
                        return;
                    }
                    if(id===ids.output){
                        groups.filter(function(g){return g.name===selectedGroup;}).forEach(function(g){g.modes.forEach(function(m){if(m.value===value)applyMode(m);});});
                        return;
                    }
                }
                if(event==="OnIntControlTrialPropertySet" && id===ids.renderSize){
                    if(!renderScale || !renderProperty || renderProperty.m_bIsDisabled || !isFinite(value))return;
                    var tick=Math.max(0,Math.min(renderScale.modes.length-1,Math.round(value)));
                    var next=renderScale.modes[tick];
                    renderScale.tick=tick;
                    clearTimeout(scaleTimer);
                    pendingScale={output:renderScale.size.join("x"),w:next.w,h:next.h};
                    scaleTimer=setTimeout(flushScale,140);
                    return;
                }
                if (event==="OnBoolGraphicsPropertySet" && syncProperty && syncProperty.m_iPropertyID===id)
                    send("sync/"+(value?"on":"off"));
                if (event==="OnEnumControlTrialPropertySet" && id===ids.quality && reflection){
                    if([0,1,2,4].indexOf(value)>=0){state.smoothing=value;send("smoothing/"+value);}
                    return;
                }
                if ((event==="OnIntControlTrialPropertySet" && id===ids.grainStrength) ||
                    (event==="OnEnumControlTrialPropertySet" && id===ids.grainSize)){
                    var grainKey=id===ids.grainSize?"grainSize":"grainStrength";
                    if(state.grain){state[grainKey]=value;send(grainKey+"/"+value);}
                    return;
                }
                if (event==="OnBoolControlTrialPropertySet" && (id===ids.grain || id===ids.depthOfField || id===ids.enhancedGlobal)){
                    var toggleKey=id===ids.enhancedGlobal?"enhancedGlobal":id===ids.grain?"grain":"depthOfField";
                    state[toggleKey]=!!value;send(toggleKey+"/"+(value?"on":"off"));return;
                }
                if (event==="OnIntControlTrialPropertySet" && id===ids.rate){
                    state.rate=Math.min(state.maxRate,Math.max(Math.min(30,state.maxRate),Math.round(value)));
                    send("rate/"+state.rate);return;
                }
                if (event==="OnBoolControlTrialPropertySet" && (id===ids.fg || id===ids.fps || id===ids.rememberRate)){
                    var key=id===ids.rememberRate?"rememberRate":id===ids.fps?"fps":"fg";
                    state[key]=!!value;
                    send(key+"/"+(value?"on":"off"));return;
                }
                if((event==="OnBoolGraphicsPropertySet" || event==="OnEnumGraphicsPropertySet") && upscaleProperty && upscaleProperty.m_iPropertyID===id){
                    reportedUpscale=!!value;
                    send("upscaling/"+(reportedUpscale?"on":"off"));
                }
                var result=trigger.apply(this,arguments);
                if(tab && (event==="OnBoolGraphicsPropertySet" || event==="OnEnumGraphicsPropertySet"))setTimeout(function(){if(tab)send("state");},250);
                return result;
            };
var cheatItems = [
    ["melee", "Melee"], ["launch", "Launch"], ["evade", "Evade"],
    ["shield", "Shield"], ["seize", "Seize"], ["levitate", "Levitate"],
    ["ground_slam", "Ground Slam"], ["shape", "Shape"], ["fracture", "Fracture"],
    ["grip", "Grip"], ["shatter", "Shatter"], ["spin", "Spin"],
    ["pierce", "Pierce"], ["charge", "Charge"], ["surge", "Surge"],
    ["restricted_areas", "Enable powers and weapons in restricted areas"]
];
labels.CONTROL_CHEATS = "Cheats";
var cheatReadStatus = "loading";
var cheatRefreshTimer;
function readCheatStates(page) {
    var request = new XMLHttpRequest();
    var revision = cheatRevision;
    request.open("GET", url + "/cheats/state", true);
    request.timeout = 3000;
    function finish(status, states) {
        if (page !== cheatsTab) return;
        if (revision === cheatRevision && !cheatMasterPending) {
            var changed = status !== cheatReadStatus || JSON.stringify(states) !== JSON.stringify(cheatStates);
            cheatReadStatus = status;
            cheatStates = states;
            if (changed) page.forceUpdate();
        }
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
labels.CONTROL_CHEATS_FIRST = "For a first playthrough, consider leaving cheats off.";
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
        m_minValue:100,m_maxValue:300,m_valueStep:1};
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
    var rows = [React.cloneElement(master, {
        descriptionMode:require("./northlight/Link/Description.ts").DescriptionMode.TITLE_ONLY
    })];
    if (cheatMasterPending)
        rows.push(React.createElement("div", {key:"cheat-toggle-progress"}, "Updating cheats…"));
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
    if (cheatStates.borrowingAvailable === false) {
        rows.push(React.createElement("div",{key:"borrow-status"},
            "Borrowed powers and weapons are currently unavailable."));
        return rows;
    }
    if (cheatStates.borrowingAvailable === true && !cheatStates.melee) {
        rows.push(React.createElement("div",{key:"borrow-status"},
            "Choose Continue or start a game, then open Cheats from the pause menu."));
        return rows;
    }
    cheatItems.forEach(function (entry,index) {
        var item = cheatStates[entry[0]], label = "CONTROL_CHEAT_" + entry[0];
        if (!item) return;
        if(entry[0]==="grip") rows.push(React.createElement("div",{key:"weapon-forms-heading"},"Service Weapon forms"));
        labels[label] = entry[1];
        labels[label + "_INFO"] = item.earned === null ? "Applies when gameplay starts if this item is still locked." : item.earned ? "Unlocked in game." :
            "Temporarily grant this item during play.";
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
        if (!axis || !cheatStates.flight || percent !== Math.round(percent) || percent<100 || percent>300) return;
        if(cheatStates.enabled){cheatStates.flight[axis]=percent;send("cheats/flight/"+axis+"/"+percent); }
        return;
    }
    if (event !== "OnBoolControlCheatsPropertySet") return triggerOther.apply(this, arguments);
    if (Number(id) === 81200) {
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
    if (item && item.earned !== true && typeof item.override === "boolean")
        {item.override=!!value;send("cheats/"+entry[0]+(value?"/on":"/off"));}
};

        }
    },[["control-metal-settings",0]]]);
})();
