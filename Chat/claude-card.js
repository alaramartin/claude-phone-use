// The chat card's view of claude.ai. The card loads Alara's own claude.ai in
// a web view and this script, which runs in its own content world, turns the
// page into the cream card: it covers the page with the card's thread, copies
// each question and Claude's rendered answer into it, and drives claude.ai's
// composer with the text typed in the card's field.
//
// Everything that depends on how claude.ai builds its page is in `find` and
// `CSS` below, so a change on claude.ai's side is fixed here.

(() => {
  if (window.__card) return;

  // Where things are on claude.ai. Each list is tried in order.
  const find = {
    // /new first shows a static placeholder composer (#static-composer-input)
    // that the app swaps for the real one once it starts. Only the real one
    // counts.
    editor: ['[data-testid="chat-input"][contenteditable="true"]', 'div.ProseMirror[contenteditable="true"]', '[contenteditable="true"][role="textbox"]', 'fieldset [contenteditable="true"]', '[contenteditable="true"]', 'fieldset textarea:not(#static-composer-input)'],
    send: ['button[data-testid="chat-input-send"]', 'button[aria-label="Send message"]', 'button[aria-label="Send Message"]', 'button[aria-label*="Send" i]', 'fieldset button[type="submit"]'],
    stop: ['button[data-testid="chat-input-stop"]', 'button[aria-label*="Stop" i]'],
    file: ['input[data-testid="file-upload"]', 'input#chat-input-file-upload-onpage', 'fieldset input[type="file"]', 'input[type="file"][multiple]', 'input[type="file"]'],
    turns: '[data-testid="user-message"], [data-is-streaming], .font-claude-response, .font-claude-message',
    user: '[data-testid="user-message"]',
    answerBody: ['.font-claude-response', '.font-claude-message', '.standard-markdown', '.progressive-markdown'],
    streaming: '[data-is-streaming="true"]',
    signIn: ['input[data-testid="email"]', 'button[data-testid="login-with-google"]', 'form.si-form'],
    alert: '[role="alert"], [data-sonner-toast], [data-testid*="error" i]',
  };

  const CSS = `
    #pu-thread {
      position: fixed; inset: 0; z-index: 2147483647;
      background: #FAF9F5; color: #292624;
      overflow-y: auto; -webkit-overflow-scrolling: touch; overscroll-behavior: contain;
      box-sizing: border-box; padding: 2px 16px 14px;
      font: 15px/1.25 -apple-system, system-ui, sans-serif;
      -webkit-text-size-adjust: 100%; text-align: left;
    }
    #pu-thread .pu-entry + .pu-entry { margin-top: 14px; }
    #pu-thread .pu-q {
      font-size: 13px; font-weight: 600; line-height: 1.25;
      color: rgba(41, 38, 36, 0.55); margin: 0 0 6px; white-space: pre-wrap; word-wrap: break-word;
    }
    #pu-thread .pu-a, #pu-thread .pu-a * {
      font-family: -apple-system, system-ui, sans-serif !important;
      color: #292624 !important; background: transparent !important;
      letter-spacing: normal !important;
    }
    #pu-thread .pu-a { font-size: 15px; line-height: 1.3; word-wrap: break-word; }
    #pu-thread .pu-a * { font-size: inherit !important; line-height: inherit !important; max-width: 100% !important; }
    #pu-thread .pu-a p, #pu-thread .pu-a ul, #pu-thread .pu-a ol, #pu-thread .pu-a pre,
    #pu-thread .pu-a blockquote, #pu-thread .pu-a table { margin: 0 0 8px !important; padding-top: 0 !important; }
    #pu-thread .pu-a > :last-child, #pu-thread .pu-a > :last-child > :last-child { margin-bottom: 0 !important; }
    #pu-thread .pu-a ul, #pu-thread .pu-a ol { padding-left: 20px !important; }
    #pu-thread .pu-a li { margin: 0 0 2px !important; }
    #pu-thread .pu-a h1, #pu-thread .pu-a h2, #pu-thread .pu-a h3, #pu-thread .pu-a h4,
    #pu-thread .pu-a strong, #pu-thread .pu-a b { font-weight: 600 !important; }
    #pu-thread .pu-a h1, #pu-thread .pu-a h2, #pu-thread .pu-a h3, #pu-thread .pu-a h4 { margin: 0 0 4px !important; }
    #pu-thread .pu-a pre, #pu-thread .pu-a code, #pu-thread .pu-a pre * {
      font-family: ui-monospace, Menlo, monospace !important; font-size: 13px !important;
    }
    #pu-thread .pu-a pre { white-space: pre-wrap !important; overflow-x: auto !important; }
    #pu-thread .pu-a a { text-decoration: underline !important; }
    #pu-thread .pu-a button, #pu-thread .pu-a svg, #pu-thread .pu-a [aria-hidden="true"] { display: none !important; }
    #pu-thread .pu-a img { height: auto !important; border-radius: 8px; }
    #pu-thread .pu-btns { display: flex; gap: 0; height: 26px; margin-top: 2px; }
    #pu-thread .pu-btns button {
      -webkit-appearance: none; appearance: none; border: 0; background: none; padding: 0; margin: 0;
      font: 600 13px -apple-system, system-ui, sans-serif; color: #D97757; text-align: left;
      height: 26px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
    }
    #pu-thread .pu-btns .pu-copy { width: 64px; flex: none; }
    #pu-thread .pu-btns .pu-do { width: 60px; flex: none; }
    #pu-thread .pu-btns .pu-act { flex: 0 1 auto; }
  `;

  const post = (type, body) => {
    try { window.webkit.messageHandlers.card.postMessage(Object.assign({ type }, body || {})); } catch (e) {}
  };
  const log = (text) => post('log', { text });
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const first = (list, root) => {
    for (const s of list) {
      const el = (root || document).querySelector(s);
      if (el) return el;
    }
    return null;
  };
  const matched = (list) => list.find((s) => document.querySelector(s)) || null;
  async function waitFor(test, ms, step) {
    const end = Date.now() + ms;
    for (;;) {
      const value = test();
      if (value) return value;
      if (Date.now() > end) return null;
      await sleep(step || 100);
    }
  }

  // The card's thread, laid over the page. It sits outside <body>, so the
  // page's own code never touches it and its changes aren't observed below.
  const style = document.createElement('style');
  style.textContent = CSS;
  const thread = document.createElement('div');
  thread.id = 'pu-thread';
  function mount() {
    if (!style.isConnected) (document.head || document.documentElement).appendChild(style);
    if (!thread.isConnected) document.documentElement.appendChild(thread);
  }
  mount();

  let asked = [];          // questions sent from the card, in order
  let shown = [];          // per entry: { q, a, btns, html, text, done, act }
  let pageTurns0 = null;   // how many turns the page had when the card first asked
  let lastHeight = -1;
  let following = true;    // whether the thread keeps its newest line in view

  thread.addEventListener('scroll', () => {
    following = thread.scrollTop + thread.clientHeight >= thread.scrollHeight - 24;
  }, { passive: true });

  thread.addEventListener('click', (event) => {
    const link = event.target.closest && event.target.closest('a[href]');
    if (link) {
      event.preventDefault();
      post('open', { url: link.href });
      return;
    }
    const button = event.target.closest && event.target.closest('.pu-btns button');
    if (!button) return;
    const index = Number(button.dataset.index);
    if (button.classList.contains('pu-copy')) {
      post('copy', { index, text: shown[index] ? shown[index].text : '' });
      button.textContent = 'Copied';
      setTimeout(() => { button.textContent = 'Copy'; }, 1500);
    } else if (button.classList.contains('pu-do')) {
      const e = shown[index];
      post('doit', { index, question: e ? e.q.textContent : '', text: e ? e.text : '' });
    } else post('act', { index });
  }, true);

  // The page's questions and answers, in order.
  function pageTurns() {
    const turns = [];
    let current = null;
    const seen = new Set();
    for (const el of document.querySelectorAll(find.turns)) {
      if (el.closest('#pu-thread')) continue;
      if (el.matches(find.user)) {
        current = { user: el, answer: null };
        turns.push(current);
        continue;
      }
      const body = el.matches('[data-is-streaming]') ? (first(find.answerBody, el) || el) : el;
      const outer = body.closest('[data-is-streaming]') || body;
      if (seen.has(outer)) continue;
      seen.add(outer);
      if (!current) { current = { user: null, answer: null }; turns.push(current); }
      if (!current.answer) current.answer = { body, outer };
    }
    return turns;
  }

  function entry(index) {
    if (shown[index]) return shown[index];
    const box = document.createElement('div');
    box.className = 'pu-entry';
    const q = document.createElement('div');
    q.className = 'pu-q';
    const a = document.createElement('div');
    a.className = 'pu-a';
    box.append(q, a);
    thread.appendChild(box);
    shown[index] = { box, q, a, btns: null, html: null, text: '', done: false, act: null, stableSince: 0 };
    return shown[index];
  }

  function showButtons(index) {
    const e = shown[index];
    if (!e || e.btns) return;
    e.btns = document.createElement('div');
    e.btns.className = 'pu-btns';
    const copy = document.createElement('button');
    copy.className = 'pu-copy';
    copy.dataset.index = index;
    copy.textContent = 'Copy';
    e.btns.appendChild(copy);
    const doIt = document.createElement('button');
    doIt.className = 'pu-do';
    doIt.dataset.index = index;
    doIt.textContent = 'Do it';
    e.btns.appendChild(doIt);
    e.box.appendChild(e.btns);
    if (e.act) addAct(index, e.act);
  }

  function addAct(index, label) {
    const e = shown[index];
    if (!e) return;
    e.act = label;
    if (!e.btns) return;
    const existing = e.btns.querySelector('.pu-act');
    if (existing) { existing.textContent = label; update(); return; }
    const act = document.createElement('button');
    act.className = 'pu-act';
    act.dataset.index = index;
    act.textContent = label;
    e.btns.appendChild(act);
    update();
  }

  // Copies the page's turns since the card's first question into the thread.
  function render() {
    mount();
    if (!asked.length) return;
    const turns = pageTurns().slice(pageTurns0 || 0);
    const now = Date.now();
    for (let i = 0; i < asked.length; i++) {
      const e = entry(i);
      const turn = turns[i];
      const question = asked[i];
      if (e.q.textContent !== question) e.q.textContent = question;
      const body = turn && turn.answer ? turn.answer.body : null;
      if (!body || !body.innerText.trim()) {
        if (!e.html && e.a.textContent !== (e.failed || '…')) e.a.textContent = e.failed || '…';
        continue;
      }
      const html = body.innerHTML;
      if (html !== e.html) {
        e.html = html;
        e.a.innerHTML = '';
        e.a.appendChild(body.cloneNode(true));
        e.text = body.innerText.trim();
        e.stableSince = now;
      }
      if (!e.done) {
        const outer = turn.answer.outer;
        const streamingKnown = outer.hasAttribute('data-is-streaming');
        const streaming = streamingKnown ? outer.getAttribute('data-is-streaming') === 'true' : (first(find.stop) || now - e.stableSince < 1500);
        if (!streaming && e.text) {
          e.done = true;
          showButtons(i);
          post('answered', { index: i, question, text: e.text });
        }
      }
    }
    update();
  }

  function update() {
    const height = Math.ceil(thread.scrollHeight);
    if (height !== lastHeight) {
      lastHeight = height;
      post('height', { height });
    }
    if (following) thread.scrollTop = thread.scrollHeight;
  }

  let queued = false;
  function soon() {
    if (queued) return;
    queued = true;
    setTimeout(() => { queued = false; render(); }, 60);
  }
  new MutationObserver(soon).observe(document.documentElement, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['data-is-streaming', 'aria-label', 'disabled'] });

  // What the page is: signed out, ready to chat, or still loading.
  let lastState = null;
  function state() {
    if (/^\/(login|logout|magic-link)/.test(location.pathname) || first(find.signIn)) return 'signedOut';
    if (first(find.editor)) return 'ready';
    return 'loading';
  }
  function checkState() {
    const now = state();
    if (now !== lastState) {
      lastState = now;
      post('state', { state: now, path: location.pathname });
      if (now === 'ready') { report(); dump('ready'); }
    }
  }
  setInterval(checkState, 250);
  checkState();

  // The page's structure without its text, for fixing `find` when claude.ai
  // changes: element names, test ids, data attribute names and button
  // labels, and the ancestors of the composer and of the latest question.
  function describe(el) {
    if (!el || !el.tagName) return '';
    const testid = el.getAttribute('data-testid');
    const data = [...el.attributes].map((a) => a.name).filter((n) => n.startsWith('data-') && n !== 'data-testid');
    const cls = typeof el.className === 'string' ? el.className.trim().split(/\s+/).slice(0, 6).join('.') : '';
    return el.tagName.toLowerCase() + (el.id ? '#' + el.id : '') + (testid ? '[testid=' + testid + ']' : '') +
      (el.getAttribute('role') ? '[role=' + el.getAttribute('role') + ']' : '') +
      (el.getAttribute('aria-label') ? '[aria=' + el.getAttribute('aria-label') + ']' : '') +
      (data.length ? '[' + data.join(',') + ']' : '') + (cls ? '.' + cls : '');
  }
  function chain(el, levels) {
    const out = [];
    for (let i = 0; el && i < levels; i++, el = el.parentElement) out.push(describe(el));
    return out.join(' < ');
  }
  function dump(why) {
    const editor = first(find.editor);
    const testids = [...new Set([...document.querySelectorAll('[data-testid]')].map((e) => e.getAttribute('data-testid')))];
    const dataNames = new Set();
    for (const e of document.body.querySelectorAll('*')) for (const a of e.attributes) if (a.name.startsWith('data-')) dataNames.add(a.name);
    const buttons = [...new Set([...document.querySelectorAll('button')].map((b) => b.getAttribute('aria-label') || ('(' + (b.getAttribute('data-testid') || b.type || '') + ')')))];
    const files = [...document.querySelectorAll('input[type="file"]')].map(describe);
    const lines = [
      'dump ' + why + ' at ' + location.pathname,
      'editor: ' + chain(editor, 9),
      'composer buttons: ' + (editor ? [...composerOf(editor).querySelectorAll('button')].map(describe).join(' | ') : ''),
      'file inputs: ' + files.join(' | '),
      'testids: ' + testids.join(', '),
      'data attributes: ' + [...dataNames].join(', '),
      'button labels: ' + buttons.slice(0, 60).join(', '),
    ];
    const question = asked[asked.length - 1];
    if (question) {
      let best = null;
      for (const e of document.body.querySelectorAll('*')) {
        if ((e.textContent || '').trim() === question.trim()) best = e;
      }
      lines.push('question: ' + chain(best, 10));
      const prose = [...document.querySelectorAll('[class*="markdown"], [class*="prose"], [class*="font-claude"], [class*="response"], [data-message-author-role]')];
      lines.push('answer-like: ' + prose.slice(-4).map((e) => chain(e, 6)).join(' || '));
    }
    for (const line of lines) log(line.slice(0, 1500));
  }

  function report() {
    post('report', {
      path: location.pathname,
      editor: matched(find.editor), send: matched(find.send), file: matched(find.file),
      answerBody: matched(find.answerBody), turns: pageTurns().length,
      streamingAttr: !!document.querySelector('[data-is-streaming]'),
      fileInputs: document.querySelectorAll('input[type="file"]').length,
    });
  }

  // Signs of the composer holding an attachment: a preview, a file name or a
  // remove button that wasn't there before.
  function composerOf(editor) {
    return editor.closest('fieldset') || editor.closest('form') || editor.parentElement.parentElement.parentElement;
  }
  function attachmentSigns(root) {
    if (!root) return 0;
    return root.querySelectorAll('img, [data-testid*="file" i], [data-testid*="attachment" i], button[aria-label*="Remove" i]').length;
  }

  async function attach(base64, name, type) {
    const editor = await waitFor(() => first(find.editor), 15000);
    if (!editor) return { ok: false, how: 'none', why: 'no composer on the page' };
    const composer = composerOf(editor);
    const before = attachmentSigns(document.body);
    const bytes = Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
    const file = new File([bytes], name, { type, lastModified: Date.now() });
    const tries = [];

    const input = first(find.file);
    if (input) {
      try {
        const dt = new DataTransfer();
        dt.items.add(file);
        input.files = dt.files;
        input.dispatchEvent(new Event('input', { bubbles: true }));
        input.dispatchEvent(new Event('change', { bubbles: true }));
        if (await waitFor(() => attachmentSigns(document.body) > before, 4000)) return { ok: true, how: 'file input' };
        tries.push('file input: no preview appeared');
      } catch (e) { tries.push('file input: ' + e.message); }
    } else tries.push('no file input');

    try {
      const dt = new DataTransfer();
      dt.items.add(file);
      editor.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
      if (await waitFor(() => attachmentSigns(document.body) > before, 3000)) return { ok: true, how: 'paste' };
      tries.push('paste: no preview appeared');
    } catch (e) { tries.push('paste: ' + e.message); }

    try {
      const dt = new DataTransfer();
      dt.items.add(file);
      const target = composer || editor;
      for (const kind of ['dragenter', 'dragover', 'drop']) {
        target.dispatchEvent(new DragEvent(kind, { dataTransfer: dt, bubbles: true, cancelable: true }));
      }
      if (await waitFor(() => attachmentSigns(document.body) > before, 3000)) return { ok: true, how: 'drop' };
      tries.push('drop: no preview appeared');
    } catch (e) { tries.push('drop: ' + e.message); }

    return { ok: false, how: 'none', why: tries.join('; ') };
  }

  function sendButton() {
    const button = first(find.send);
    if (!button || button.disabled || button.getAttribute('aria-disabled') === 'true') return null;
    return button;
  }

  // `question` is what Alara typed, and the thread shows only that. `note`,
  // when given, goes after it in the message sent to claude.ai.
  async function ask(question, note) {
    const editor = first(find.editor);
    if (!editor) return { ok: false, why: 'no composer on the page' };
    if (pageTurns0 === null) pageTurns0 = pageTurns().length;
    const index = asked.length;
    asked.push(question);
    const text = note ? question + '\n\n' + note : question;
    const flat = (value) => value.replace(/\s+/g, ' ').trim();
    following = true;
    render();

    // A paste event puts the text in without focusing the composer, so the
    // card's field keeps the keyboard.
    let how = 'paste';
    if (editor.isContentEditable) {
      try {
        const dt = new DataTransfer();
        dt.setData('text/plain', text);
        editor.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
      } catch (e) {}
      await sleep(30);
      if (flat(editor.innerText) !== flat(text)) {
        how = 'insertText';
        editor.focus();
        document.execCommand('selectAll', false, null);
        document.execCommand('insertText', false, text);
        await sleep(30);
      }
      if (flat(editor.innerText) !== flat(text)) {
        how = 'replace';
        const p = document.createElement('p');
        p.textContent = text;
        editor.replaceChildren(p);
        editor.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: text }));
        await sleep(30);
      }
    } else {
      const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set;
      setter.call(editor, text);
      editor.dispatchEvent(new Event('input', { bubbles: true }));
      how = 'value';
    }
    const typed = flat(editor.isContentEditable ? editor.innerText : editor.value);
    if (typed !== flat(text)) {
      fail(index, 'The text did not reach claude.ai.');
      return { ok: false, why: 'composer holds "' + typed.slice(0, 40) + '"' };
    }

    // Waits for uploads to finish, which keeps the send button disabled.
    const button = await waitFor(sendButton, 60000, 150);
    if (!button) {
      fail(index, 'claude.ai would not send this.');
      return { ok: false, why: 'send button stayed disabled' };
    }
    log('send button: ' + describe(button));
    button.click();
    if (document.activeElement === editor) editor.blur();
    setTimeout(() => dump('4 s after asking'), 4000);
    setTimeout(() => dump('12 s after asking'), 12000);
    watchFor(index);
    return { ok: true, how };
  }

  function fail(index, words) {
    const e = entry(index);
    e.failed = words;
    render();
  }

  // Says so in the thread if claude.ai shows no answer.
  async function watchFor(index) {
    const started = await waitFor(() => {
      const turn = pageTurns().slice(pageTurns0 || 0)[index];
      return turn && turn.answer && turn.answer.body.innerText.trim();
    }, 45000, 250);
    if (started) return;
    const alert = [...document.querySelectorAll(find.alert)].map((el) => el.innerText.trim()).filter(Boolean).pop();
    fail(index, alert || 'Claude didn’t answer.');
    post('failed', { index, why: alert || 'no answer after 45 s' });
  }

  window.__card = {
    attach,
    ask,
    setAction: addAct,
    report,
    state: () => lastState,
  };
  log('script running on ' + location.pathname);
})();
