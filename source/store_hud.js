(function () {
    var endpoint = "__CONTROL_METALFX_ENDPOINT__/gameplay/";
    var last = null, reported = 0, pending = false;
    function report(active) {
        if (pending || (active === last && (!active || Date.now() - reported < 350))) return;
        pending = true;
        var request = new XMLHttpRequest();
        request.open("POST", endpoint + (active ? "on" : "off"), true);
        request.timeout = 500;
        request.onload = function () {
            pending = false;
            if (request.status === 200) { last = active; reported = Date.now(); }
        };
        request.onerror = request.ontimeout = request.onabort = function () { pending = false; };
        try { request.send(); }
        catch (error) { pending = false; }
    }
    function update() {
        report(!document.hidden && typeof g_HUDMode !== "undefined" && !!g_HUDMode.m_bIsHudVisible);
        requestAnimationFrame(update);
    }
    document.addEventListener("visibilitychange", function () { if (document.hidden) report(false); });
    window.addEventListener("pagehide", function () { report(false); });
    requestAnimationFrame(update);
})();
