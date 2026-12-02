(function () {
    // The stock frame-rate selection also limits the producer behind the
    // custom slider. Retain the user's selection for unsynchronized play.
    var original = null, initialized = false, reading = false;
    var managed = null;
    var rawTrigger = engine.trigger;
    var revision = 0, recorded = null, writing = false;
    function load() {
        if (reading || initialized) return;
        reading = true;
        var req = new XMLHttpRequest(), at = revision;
        req.open("GET", "__CONTROL_METALFX_ENDPOINT__/stockRate", true);
        req.timeout = 1000;
        req.onloadend = function () {
            reading = false;
            if (req.status !== 200) return;
            var saved;
            try { saved = JSON.parse(req.responseText); } catch (error) { return; }
            if (saved !== null && typeof saved !== "number") return;
            if (at === revision && saved !== null) {
                recorded = original = saved;
                var rate = properties().rate;
                if (rate && rate.m_value === 0) managed = 0;
            }
            initialized = true;
            apply();
        };
        req.send();
    }
    function record(value, done) {
        if (writing) return;
        writing = true;
        var req = new XMLHttpRequest();
        req.open("POST", "__CONTROL_METALFX_ENDPOINT__/stockRate/" + value, true);
        req.timeout = 1000;
        req.onloadend = function () {
            writing = false;
            if (req.status !== 200) return;
            recorded = value;
            if (original !== recorded) record(original, function () { apply(); });
            else if (done) done();
        };
        req.send();
    }
    function properties() {
        if (typeof g_graphicsOptions === "undefined") return {};
        var groups = g_graphicsOptions.m_vecEnumProperties ? [g_graphicsOptions] : g_graphicsOptions;
        var found = {};
        Array.from(groups || []).forEach(function (group) {
            Array.from(group.m_vecEnumProperties || []).forEach(function (p) {
                if (p.m_strNameLocID === "MENU_OPTIONS_FRAME_RATE") found.rate = p;
            });
            Array.from(group.m_vecBoolProperties || []).forEach(function (p) {
                if (p.m_strNameLocID === "MENU_OPTIONS_VSYNC") found.sync = p;
            });
        });
        return found;
    }
    function apply(forcedSync) {
        if (!initialized) { load(); return; }
        var p = properties();
        if (!p.rate || !p.sync) return;
        var choices = Array.from(p.rate.m_vecPossibleValues || []).map(function (v) {return v.m_value;});
        if (choices.indexOf(0) < 0) return;
        var current = p.rate.m_value;
        if (original === null) original = current;
        var syncing = forcedSync === undefined ? p.sync.m_value : forcedSync;
        if (!syncing && managed === null) return;
        var next = syncing ? 0 : original;
        if (choices.indexOf(next) < 0) return;
        if (syncing && current !== next && recorded !== original) {
            var at = revision;
            record(original, function () { if (at === revision) apply(); });
            return;
        }
        managed = syncing ? 0 : null;
        if (current !== next) rawTrigger.call(engine, "OnEnumGraphicsPropertySet", p.rate.m_iPropertyID, next);
    }
    engine.trigger = function (event, id, value) {
        if (event === "OnBoolGraphicsPropertySet" || event === "OnEnumGraphicsPropertySet") {
            var p = properties();
            if (p.rate && event === "OnEnumGraphicsPropertySet" && id === p.rate.m_iPropertyID) {
                original = value;
                ++revision;
                if (initialized && recorded !== null) record(value);
            }
            var result = rawTrigger.apply(this, arguments);
            if (p.sync && event === "OnBoolGraphicsPropertySet" && id === p.sync.m_iPropertyID) { ++revision; apply(!!value); }
            return result;
        }
        return rawTrigger.apply(this, arguments);
    };
    engine.on("ShowMenu", function () { setTimeout(apply, 0); });
    [0, 250, 1000, 2500].forEach(function (delay) {setTimeout(apply, delay);});
})();
