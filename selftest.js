// Self-test + event tracer for the patched warpgate terminal.
//
// The tracer records every input-related event that reaches xterm's hidden
// textarea (composition / beforeinput / input / keydown / keyup) and ships it
// to the router's nginx access log via /wg-trace?i=<seq>&d=<chunk>, so the
// exact event order can be reconstructed from the server side.
//
// Console helpers:
//   __measure()      cell metrics / font state
//   __voiceTest()    scripted "speak then rewrite" simulation
//   __armCopyProbe() install copy listener + select text (then press Ctrl+C)
//   __trace()        returns the recorded events
//   __clearTrace()   resets the recorder
import { t as Terminal } from '/@warpgate/assets/xterm-DjUtgNOr.js';

const term = new Terminal({
  allowProposedApi: true,
  cursorBlink: false,
  fontFamily: 'monospace-fallback, monospace',
  fontSize: 14,
  cols: 90,
  rows: 22,
  theme: { foreground: '#cacaca', background: '#171717', cursor: '#bbbbbb' },
});
window.__sent = [];
window.__term = term;
term.onData(d => window.__sent.push(d));
term.open(document.getElementById('t'));

term.write([
  '+--------+--------+',
  '| name   | value  |',
  '+--------+--------+',
  '| alpha  | 111111 |',
  '| beta   | 222222 |',
  '+--------+--------+',
].join('\r\n') + '\r\n$ ');

/* ---------------- event tracer ---------------- */
const trace = [];
let seq = 0;
let pending = [];
let timer = null;

function rec(kind, detail) {
  const ta = term._core.textarea;
  const ev = {
    t: Math.round(performance.now()),
    k: kind,
    d: detail == null ? '' : String(detail).slice(0, 60),
    v: ta ? ta.value.slice(0, 60) : '',
    vl: ta ? ta.value.length : -1,
  };
  trace.push(ev);
  pending.push(ev);
  if (!timer) {
    timer = setTimeout(flush, 350);
  }
}

function flush() {
  timer = null;
  if (!pending.length) return;
  const payload = JSON.stringify(pending);
  pending = [];
  // busybox syslogd truncates long lines -> send small chunks
  const CH = 160;
  for (let i = 0; i < payload.length; i += CH) {
    const chunk = payload.slice(i, i + CH);
    const url = '/wg-trace?i=' + seq + '&d=' + encodeURIComponent(chunk);
    seq++;
    try { void fetch(url, { mode: 'no-cors' }); } catch (e) { /* ignore */ }
  }
}

const ta = term._core.textarea;
const on = (type, fn) => ta.addEventListener(type, fn, true);
on('compositionstart', e => rec('compositionstart', e.data));
on('compositionupdate', e => rec('compositionupdate', e.data));
on('compositionend', e => rec('compositionend', e.data));
on('beforeinput', e => rec('beforeinput', e.inputType + '|' + (e.data == null ? '' : e.data)));
on('input', e => rec('input', e.inputType + '|' + (e.data == null ? '' : e.data) + '|c=' + e.composed));
on('keydown', e => rec('keydown', 'key=' + e.key + '|code=' + e.keyCode + '|comp=' + e.isComposing + '|keyCode229=' + (e.keyCode === 229)));
on('keyup', e => rec('keyup', 'key=' + e.key + '|code=' + e.keyCode + '|comp=' + e.isComposing));
on('focus', () => rec('focus', ''));
on('blur', () => rec('blur', ''));
// xterm data that actually reaches the shell
const origPush = window.__sent.push.bind(window.__sent);
window.__sent.push = function (d) { rec('SENT', JSON.stringify(d)); return origPush(d); };
window.addEventListener('beforeunload', flush);

window.__trace = () => trace.slice();
window.__clearTrace = () => { trace.length = 0; pending.length = 0; };

window.__measure = () => {
  const c = term._core;
  const d = c._renderService.dimensions.css.cell;
  return {
    cellW: d.width, cellH: d.height,
    fontFamily: term.options.fontFamily,
    fonts: [...document.fonts].map(f => f.family + '/' + f.weight + '=' + f.status),
  };
};

window.__voiceTest = async () => {
  const ta = term._core.textarea;
  ta.focus();
  window.__sent.length = 0;
  const ev = (t, d) => ta.dispatchEvent(new InputEvent('input', { inputType: t, data: d, bubbles: true, composed: false, cancelable: true }));
  const bi = () => ta.dispatchEvent(new InputEvent('beforeinput', { inputType: 'insertText', data: null, bubbles: true, composed: false, cancelable: true }));
  ta.value = '';
  bi(); ta.value = '今天天气很好'; ev('insertText', '今天天气很好');
  await new Promise(r => setTimeout(r, 30));
  bi(); ta.value = ''; ev('deleteContentBackward', null);
  bi(); ta.value = '今天天气不错啊'; ev('insertText', '今天天气不错啊');
  await new Promise(r => setTimeout(r, 60));
  let buf = '';
  for (const d of window.__sent) for (const ch of d) buf = (ch === '\x7f') ? buf.slice(0, -1) : buf + ch;
  return { sent: window.__sent.slice(), shellLineBuffer: buf };
};

// Simulates the voice-typing flow that used to duplicate the sentence:
//   compositionstart -> compositionupdate (pre-edit text grows)
//   -> keydown keyCode 252 / key "Unidentified" (a virtual key the IME emits
//      while the sentence is being spoken)
//   -> compositionupdate (the IME re-organises the sentence)
//   -> compositionend
// Before the fix the half spoken sentence was sent on the 252 keydown and the
// re-organised sentence again on compositionend -> the sentence appeared twice.
window.__voiceCompTest = async () => {
  const ta = term._core.textarea;
  ta.focus();
  window.__sent.length = 0;
  const tick = (ms) => new Promise(r => setTimeout(r, ms));
  const comp = (type, data) => ta.dispatchEvent(
    new CompositionEvent(type, { data: data == null ? '' : data, bubbles: true, composed: true }));
  const key = (k, code) => ta.dispatchEvent(new KeyboardEvent('keydown', {
    key: k, keyCode: code, which: code, bubbles: true, cancelable: true, isComposing: true }));

  ta.value = '';
  comp('compositionstart', '');
  await tick(30);
  ta.value = '今天天气很好';
  comp('compositionupdate', '今天天气很好');
  await tick(30);
  key('Unidentified', 252);                       // virtual key during composition
  await tick(30);
  ta.value = '今天天气不错啊';
  comp('compositionupdate', '今天天气不错啊');
  await tick(30);
  comp('compositionend', '今天天气不错啊');
  await tick(120);

  let buf = '';
  for (const d of window.__sent) for (const ch of d) buf += ch;
  return {
    sent: window.__sent.slice(),
    shellLineBuffer: buf,
    duplicated: window.__sent.length > 1,
    ok: window.__sent.length === 1 && buf === '今天天气不错啊',
  };
};

// Regression check: pressing backspace inside an IME composition (to erase the
// pinyin that is not committed yet) must NOT send a backspace to the shell - the
// characters that are already committed have to survive.
window.__backspaceCompTest = async () => {
  const ta = term._core.textarea;
  ta.focus();
  window.__sent.length = 0;
  const tick = (ms) => new Promise(r => setTimeout(r, ms));
  const comp = (type, data) => ta.dispatchEvent(
    new CompositionEvent(type, { data: data == null ? '' : data, bubbles: true, composed: true }));
  const key = (k, code) => ta.dispatchEvent(new KeyboardEvent('keydown', {
    key: k, keyCode: code, which: code, bubbles: true, cancelable: true, isComposing: true }));
  const bi = (type) => ta.dispatchEvent(new InputEvent('beforeinput', {
    inputType: type, data: null, bubbles: true, composed: false, cancelable: true }));
  const inp = (type) => ta.dispatchEvent(new InputEvent('input', {
    inputType: type, data: null, bubbles: true, composed: false, cancelable: true }));

  ta.value = '';
  bi('insertText');
  ta.value = 'abc';
  ta.dispatchEvent(new InputEvent('input', {
    inputType: 'insertText', data: 'abc', bubbles: true, composed: false, cancelable: true }));
  await tick(60);
  comp('compositionstart', '');
  await tick(20);
  ta.value = 'nihao';
  comp('compositionupdate', 'nihao');
  await tick(20);
  key('Backspace', 8);
  await tick(20);
  bi('deleteContentBackward');
  ta.value = 'nih';
  inp('deleteContentBackward');
  await tick(120);

  const joined = window.__sent.join('');
  return { sent: window.__sent.slice(), shellLineBuffer: joined, ok: joined === 'abc' };
};

window.__armCopyProbe = () => {
  window.__copyProbe = null;
  document.addEventListener('copy', e => {
    window.__copyProbe = { data: e.clipboardData ? e.clipboardData.getData('text/plain') : null };
  });
  term.select(1, 1, 6, 4);
  term._core.textarea.focus();
  window.__sent.length = 0;
};

document.getElementById('st').textContent =
  'ready — click into the terminal area, then speak one short sentence (Win+H), then wait 2 s';

// automatic checks of the composition fix (no microphone needed)
(async () => {
  try {
    const r = await window.__voiceCompTest();
    const b = await window.__backspaceCompTest();
    document.getElementById('st').textContent =
      'composition test: ' + (r.ok ? 'PASS' : 'FAIL') +
      '  sent=' + JSON.stringify(r.sent) +
      '\nbackspace-in-composition test: ' + (b.ok ? 'PASS' : 'FAIL') +
      '  sent=' + JSON.stringify(b.sent) +
      '\nstill open: click into the terminal, speak one short sentence (Win+H), wait 2 s, then check __trace()';
  } catch (e) {
    document.getElementById('st').textContent = 'composition test error: ' + e;
  }
})();
window.__ready = true;
