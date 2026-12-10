const { spawn } = require('node:child_process');
const fs = require('node:fs/promises');
const path = require('node:path');
const os = require('node:os');
const { once } = require('node:events');
const { setTimeout: delay } = require('node:timers/promises');

const input = process.stdin;
const output = process.stdout;
const ESC = '\x1b';
const image = 8271;
const quit = new AbortController();
let child, profile, ws, browserPort, tty, ready = false;

function size() {
  const cols = Math.max(1, output.columns || 80);
  const rows = Math.max(1, (output.rows || 24) - 1);
  return { cols, rows, width: cols * 9, height: rows * 18 };
}

function write(text) {
  if (!output.write(text)) return once(output, 'drain', { signal: quit.signal });
}

async function frame(data, cols, rows) {
  const prefix = `${ESC}_G`;
  const end = `${ESC}\\`;
  await write(`${ESC}[2;1H`);
  for (let i = 0; i < data.length; i += 4096) {
    const more = Number(i + 4096 < data.length);
    const first = i === 0 ? `a=T,f=100,i=${image},p=1,c=${cols},r=${rows},C=1,q=${ready ? 2 : 0},` : '';
    await write(`${prefix}${first}m=${more};${data.slice(i, i + 4096)}${end}`);
  }
}

function protocol(ws) {
  let id = 0;
  const pending = new Map();
  ws.addEventListener('message', ({ data }) => {
    const reply = JSON.parse(data);
    const handler = pending.get(reply.id);
    if (handler) handler(reply);
  });
  ws.addEventListener('close', () => quit.abort());
  return (method, params = {}) => new Promise((resolve, reject) => {
    if (ws.readyState !== WebSocket.OPEN) return reject(new Error('Browser disconnected'));
    const key = ++id;
    const timer = setTimeout(() => { pending.delete(key); reject(new Error(`${method} timed out`)); }, 5000);
    pending.set(key, (reply) => {
      clearTimeout(timer);
      pending.delete(key);
      if (reply.error) reject(new Error(`${method}: ${reply.error.message}`));
      else resolve(reply.result);
    });
    ws.send(JSON.stringify({ id: key, method, params }));
  });
}

const keys = new Map(Object.entries({
  '\r': ['Enter', 13], '\t': ['Tab', 9], '\x7f': ['Backspace', 8],
  '\x08': ['Backspace', 8], '\x1b[A': ['ArrowUp', 38], '\x1b[B': ['ArrowDown', 40],
  '\x1b[C': ['ArrowRight', 39], '\x1b[D': ['ArrowLeft', 37],
  '\x1b[5~': ['PageUp', 33], '\x1b[6~': ['PageDown', 34],
}));

function controls(cdp, acknowledge) {
  let queue = Promise.resolve();
  let buffer = '';
  let flush;
  input.setEncoding('utf8');
  input.on('data', (data) => {
    buffer += data;
    clearTimeout(flush);
    flush = setTimeout(() => {
      const batch = buffer;
      buffer = '';
      queue = queue.then(async () => {
        if (quit.signal.aborted) return;
        for (const token of batch.matchAll(/\x1b_G([^\x1b]*)\x1b\\|\x1b\[<(\d+);(\d+);(\d+)([Mm])|\x1b\[[0-9;]*[~A-Za-z]|[^]/gu)) {
          if (token[1] !== undefined) {
            if (token[1].startsWith(`i=${image},`) || token[1].startsWith(`i=${image};`)) acknowledge(token[1].endsWith(';OK'));
            continue;
          }
          const key = token[0];
          if (key === '\x03' || key === '\x1b') { quit.abort(); return; }
          if (token[2] !== undefined) {
            const code = Number(token[2]);
            const x = (Number(token[3]) - 1) * 9 + 4;
            const y = (Number(token[4]) - 2) * 18 + 9;
            if (y < 0) continue;
            if (code & 64) await cdp('Input.dispatchMouseEvent', { type: 'mouseWheel', x, y, deltaX: 0, deltaY: code & 1 ? 130 : -130 });
            else if ((code & 3) === 0) await cdp('Input.dispatchMouseEvent', { type: token[5] === 'M' ? 'mousePressed' : 'mouseReleased', x, y, button: 'left', clickCount: 1 });
            continue;
          }
          const special = keys.get(key);
          if (special) {
            const [name, windowsVirtualKeyCode] = special;
            const options = { key: name, code: name, windowsVirtualKeyCode };
            await cdp('Input.dispatchKeyEvent', { type: 'keyDown', ...options, ...(name === 'Enter' ? { text: '\r' } : {}) });
            await cdp('Input.dispatchKeyEvent', { type: 'keyUp', ...options });
          } else if (key.codePointAt(0) >= 32 && !key.startsWith(ESC)) {
            await cdp('Input.insertText', { text: key });
          }
        }
      }).catch(() => quit.abort());
    }, 10);
  });
}

async function main() {
  const url = new URL(process.argv[2]);
  if (!['http:', 'https:'].includes(url.protocol)) throw new Error('Expected an HTTP(S) URL');
  if (!input.isTTY || !output.isTTY) throw new Error('A Rex terminal is required');
  const candidates = [process.env.ProgramFiles, process.env['ProgramFiles(x86)'], process.env.LOCALAPPDATA].filter(Boolean)
    .flatMap((root) => [path.join(root, 'Google', 'Chrome', 'Application', 'chrome.exe'), path.join(root, 'Microsoft', 'Edge', 'Application', 'msedge.exe')]);
  let edge;
  for (const file of candidates) {
    if (await fs.access(file).then(() => true, () => false)) { edge = file; break; }
  }
  if (!edge) throw new Error('Chrome or Edge not found');
  profile = await fs.mkdtemp(path.join(os.tmpdir(), 'rex-browse-'));
  child = spawn(edge, ['--headless=new', '--disable-gpu', '--no-first-run', '--no-default-browser-check', '--remote-debugging-address=127.0.0.1', '--remote-debugging-port=0', `--user-data-dir=${profile}`, 'about:blank'], { stdio: 'ignore', windowsHide: true });
  let launchError;
  child.on('error', (error) => { launchError = error; });
  for (let i = 0; i < 60 && !browserPort; i++) {
    if (launchError) throw launchError;
    if (child.exitCode !== null) throw new Error(`Chromium exited (${child.exitCode})`);
    browserPort = Number((await fs.readFile(path.join(profile, 'DevToolsActivePort'), 'utf8').catch(() => '')).split(/\r?\n/)[0]);
    if (!browserPort) await delay(100, undefined, { signal: quit.signal });
  }
  if (!browserPort) throw new Error('Chromium did not start');
  const response = await fetch(`http://127.0.0.1:${browserPort}/json/new?about:blank`, { method: 'PUT', signal: AbortSignal.timeout(3000) });
  if (!response.ok) throw new Error(`Chromium did not create a page (${response.status})`);
  const target = await response.json();
  ws = new WebSocket(target.webSocketDebuggerUrl);
  await once(ws, 'open', { signal: AbortSignal.timeout(4000) });
  const cdp = protocol(ws);
  await cdp('Page.enable');
  const first = size();
  await cdp('Emulation.setDeviceMetricsOverride', { width: first.width, height: first.height, deviceScaleFactor: 1, mobile: false });
  const navigation = await cdp('Page.navigate', { url: url.href });
  if (navigation.errorText) throw new Error(`Navigation: ${navigation.errorText}`);
  input.setRawMode(true);
  tty = true;
  const graphics = Promise.withResolvers();
  controls(cdp, graphics.resolve);
  await write(`${ESC}[?1049h${ESC}[?25l${ESC}[?1000h${ESC}[?1006h`);
  let previous = first;
  while (!quit.signal.aborted) {
    const next = size();
    if (previous.cols !== next.cols || previous.rows !== next.rows) {
      await cdp('Emulation.setDeviceMetricsOverride', { width: next.width, height: next.height, deviceScaleFactor: 1, mobile: false });
      previous = next;
    }
    let screenshot;
    for (let attempt = 0; ; attempt++) {
      try {
        screenshot = await cdp('Page.captureScreenshot', { format: 'png' });
        break;
      } catch (error) {
        if (attempt === 9 || !error.message.endsWith('Not attached to an active page')) throw error;
        await delay(200, undefined, { signal: quit.signal });
      }
    }
    const { data } = screenshot;
    await frame(data, next.cols, next.rows);
    if (!ready) {
      const accepted = await Promise.race([graphics.promise, delay(1500, false, { ref: false })]);
      if (!accepted) throw new Error('Rex did not acknowledge native browser graphics');
      ready = true;
      await write(`${ESC}[1;1HRexBrowse ready | Esc: close${ESC}[K`);
    }
    await delay(250, undefined, { signal: quit.signal });
  }
}

main().catch((error) => {
  if (!quit.signal.aborted) {
    process.exitCode = 1;
    if (tty) output.write(`${ESC}[?1049l`);
    console.error(`RexBrowse: ${error.message}`);
  }
}).finally(async () => {
  if (tty) {
    output.write(`${ESC}_Ga=d,d=I,i=${image}${ESC}\\${ESC}[?1000l${ESC}[?1006l${ESC}[?25h${ESC}[?1049l`);
    input.setRawMode(false);
    input.pause();
  }
  ws?.close();
  if (child?.pid && child.exitCode === null) {
    const exited = once(child, 'exit').then(() => true, () => false);
    if (browserPort) {
      const signal = AbortSignal.timeout(1000);
      let browser;
      try {
        const response = await fetch(`http://127.0.0.1:${browserPort}/json/version`, { signal });
        const info = await response.json();
        browser = new WebSocket(info.webSocketDebuggerUrl);
        await once(browser, 'open', { signal });
        browser.send(JSON.stringify({ id: 1, method: 'Browser.close' }));
        await Promise.race([exited, delay(800)]);
      } catch {} finally { browser?.close(); }
    }
    if (child.exitCode === null) child.kill();
    await Promise.race([exited, delay(1500, undefined, { ref: false })]);
  }
  if (profile) await fs.rm(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 150 }).catch(() => {});
});
