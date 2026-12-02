setTimeout(function advanceTitle() {
    var prompt = document.querySelector(".splash-text");
    if (document.hidden || !prompt || !prompt.getBoundingClientRect().width) {
        setTimeout(advanceTitle, 200);
        return;
    }
    var request = new XMLHttpRequest();
    request.open("POST", "__CONTROL_METALFX_ENDPOINT__/startup/title", true);
    request.onload = function () { if (request.status !== 200) setTimeout(advanceTitle, 250); };
    request.onerror = function () { setTimeout(advanceTitle, 250); };
    request.send();
}, 750);
