/* ===== warpgate web-terminal patch (served through an nginx asset override) =====
 * 1) font      : use a locally installed monospace font and re-measure the
 *                character cell. The bundled web font is downloaded lazily, so
 *                xterm measured the fallback font, kept those metrics forever
 *                and drew the output clipped / misaligned until the font size
 *                was changed by hand.
 * 2) clipboard : hand Ctrl+C (when there is a selection) and Ctrl+V back to the
 *                browser, so the native copy/paste events actually happen.
 *                Ctrl+C without a selection still sends ETX (SIGINT) to the host.
 * 3) IME       : speech input and Chinese IMEs use two different paths, and
 *                both used to duplicate the text.
 *                a) composition path (the one voice typing uses: underlined
 *                   pre-edit text, then the IME rewrites the sentence):
 *                   xterm's CompositionHelper.keydown() commits the pre-edit
 *                   text as soon as a key that is not one of the IME control
 *                   keys arrives while a composition is running. Voice IMEs
 *                   emit virtual keys (keyCode 252 / key "Unidentified") in the
 *                   middle of a sentence, so half of the sentence was sent to
 *                   the host right away; compositionend then sent the whole
 *                   (re-organised) sentence a second time -> the sentence shows
 *                   up twice on the command line.
 *                   Fix: while a composition is running, no key may commit
 *                   anything - only compositionend sends the text.
 *                b) plain input path: input events that delete or replace text
 *                   are translated into backspaces + the new text.
 * ============================================================================= */
(function () {
  var Terminal = ns;
  if (!Terminal || Terminal.__wgPatched) return;
  Terminal.__wgPatched = true;

  var origOpen = Terminal.prototype.open;
  Terminal.prototype.open = function (element) {
    var r = origOpen.call(this, element);
    try { install(this); } catch (e) { console.error('[wg-patch] open', e); }
    return r;
  };

  function install(term) {
    var core = term._core;
    if (!core || core.__wgPatched) return;
    core.__wgPatched = true;

    /* 0) use a locally installed monospace font -----------------------------
     * The bundled web font is downloaded lazily, so xterm would measure the
     * fallback font and keep those metrics forever -> clipped / misaligned
     * output until the font size is changed. A system font is available
     * synchronously, so measurement and rendering always agree.
     * -------------------------------------------------------------------- */
    try {
      term.options.fontFamily = '"Cascadia Mono","Cascadia Code",Consolas,"DejaVu Sans Mono","Liberation Mono",monospace';
    } catch (e) { console.error('[wg-patch] font-family', e); }

    /* 1) copy / paste ------------------------------------------------------ */
    try {
      term.attachCustomKeyEventHandler(function (e) {
        if (e.ctrlKey && !e.altKey && !e.metaKey) {
          var k = (e.key || '').toLowerCase();
          if (k === 'v') return false;                      // let the browser paste
          if (k === 'c') return term.hasSelection() ? false : true;
        }
        return true;
      });
    } catch (e) { console.error('[wg-patch] clipboard', e); }

    /* 2a) IME composition path ---------------------------------------------- */
    try {
      var helper = core._compositionHelper;
      if (helper && !helper.__wgComposingPatched) {
        helper.__wgComposingPatched = true;

        var origKeydown = helper.keydown;
        helper.keydown = function (e) {
          // While the IME is composing, every key press is part of the
          // composition. Committing on a key press is what duplicated the
          // spoken sentence, so nothing is committed here - the text is sent
          // when the composition ends.
          if (this._isComposing) return false;
          return origKeydown.call(this, e);
        };

        // Watchdog: if an IME never fires compositionend the terminal would
        // ignore every key from then on. After a minute without any
        // composition activity the stale composition is dropped so the user
        // can type again.
        var lastActivity = Date.now();
        var origUpdate = helper.compositionupdate;
        helper.compositionupdate = function (e) {
          lastActivity = Date.now();
          return origUpdate.call(this, e);
        };
        var origStart = helper.compositionstart;
        helper.compositionstart = function () {
          lastActivity = Date.now();
          return origStart.call(this);
        };
        setInterval(function () {
          if (helper._isComposing && Date.now() - lastActivity > 60000) {
            helper._isComposing = false;
            lastActivity = Date.now();
          }
        }, 5000);
      }
    } catch (e) { console.error('[wg-patch] ime-composition', e); }

    /* 2b) IME plain input path (delete / replace) --------------------------- */
    try {
      var ta = core.textarea;
      var beforeValue = null;
      ta.addEventListener('beforeinput', function () { beforeValue = ta.value; });

      function diff(before, after) {
        var max = Math.min(before.length, after.length);
        var p = 0, s = 0;
        while (p < max && before.charCodeAt(p) === after.charCodeAt(p)) p++;
        while (s < max - p &&
               before.charCodeAt(before.length - 1 - s) === after.charCodeAt(after.length - 1 - s)) s++;
        return {
          removed: before.length - p - s,
          inserted: after.slice(p, after.length - s),
          tail: s === 0
        };
      }

      // While an IME composition is running the textarea holds the *pre-edit* text,
      // which has not been sent to the shell yet. A deletion there only shortens the
      // pre-edit text (eg. backspace inside the pinyin that is not committed yet),
      // so it must not be forwarded as a backspace - that would delete a character
      // the user has already committed.
      function isComposing() {
        try {
          return !!(core._compositionHelper && core._compositionHelper.isComposing);
        } catch (e) {
          return false;
        }
      }

      var origInputEvent = core._inputEvent.bind(core);
      core._inputEvent = function (e) {
        var type = e.inputType || '';
        var before = beforeValue;
        beforeValue = null;
        if (!isComposing() && before !== null &&
            (type.indexOf('delete') === 0 || type === 'insertReplacementText')) {
          var d = diff(before, ta.value);
          if (d.removed > 0 && d.tail) {
            core.coreService.triggerDataEvent('\x7f'.repeat(d.removed), true);
            if (d.inserted) core.coreService.triggerDataEvent(d.inserted, true);
            core.cancel(e, true);
            return true;
          }
        }
        return origInputEvent(e);
      };
    } catch (e) { console.error('[wg-patch] ime', e); }

    /* 3) re-measure after web font load ------------------------------------- */
    try {
      var relayout = function () {
        try {
          var ff = term.options.fontFamily;
          term.options.fontFamily = 'monospace';
          term.options.fontFamily = ff;
          term.clearTextureAtlas();
          term.refresh(0, term.rows - 1);
        } catch (e) {}
      };
      if (document.fonts) {
        var fam = String(term.options.fontFamily || '').split(',')[0].replace(/["']/g, '').trim();
        if (fam) {
          try { document.fonts.load('14px ' + fam).then(relayout).catch(function () {}); } catch (e) {}
        }
        try { document.fonts.ready.then(function () { setTimeout(relayout, 50); }).catch(function () {}); } catch (e) {}
      }
    } catch (e) { console.error('[wg-patch] font', e); }
  }
})();
