import { bytes, Model, SECONDS, type Batch, type Event, type Program, type Snapshot } from './model';
import { World } from './world';

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const make = (tag: string, className = '', text = '') => {
  const e = document.createElement(tag);
  if (className) e.className = className;
  e.textContent = text;
  return e;
};

const model = new Model();
let world: World | null = null;
let clock = 0;
let paused = false;
let play: ((passed: number) => void) | null = null;

function apply(e: Event): void {
  model.apply(e, clock);
  world?.show(e);
}

function frame(passed: number): void {
  if (paused) return;
  clock += passed;
  model.tick(clock + 1);
  play?.(passed);
}

try {
  world = new World($<HTMLCanvasElement>('scene'), $('labels'), model);
  world.onFrame = frame;
} catch {
  // The numbers and lists work without 3D graphics.
  document.body.classList.add('flat');
  let last = performance.now();
  setInterval(() => { const now = performance.now(); frame((now - last) / 1000); last = now; }, 100);
}

// ---- Where the events come from

function status(kind: 'live' | 'recording' | 'waiting' | 'lost', text: string): void {
  $('status').className = kind;
  $('status').textContent = text;
}

function live(): void {
  const source = new EventSource('events');
  // While the page is paused or hidden, the past is not kept.
  let missed = false;
  source.addEventListener('state', (e) => {
    const s = JSON.parse((e as MessageEvent<string>).data) as Snapshot;
    model.load(s, clock);
    world?.clear();
    for (const o of s.open) world?.show(o);
    if (s.servers.length) status('live', 'Live'); else status('waiting', 'Waiting for a server');
  });
  source.onmessage = (e: MessageEvent<string>) => {
    if (paused || document.hidden) { missed = true; return; }
    if (missed) {
      missed = false;
      source.close();
      live();
      return;
    }
    const batch = JSON.parse(e.data) as Batch;
    model.skipped += batch.skipped;
    batch.events.forEach(apply);
    if (model.servers.size) status('live', 'Live'); else status('waiting', 'Waiting for a server');
  };
  source.onerror = () => status('lost', 'Connecting again');
}

function replay(batches: Batch[]): void {
  status('recording', 'Recording');
  $('about').hidden = false;
  let i = 0, at = batches[0].at / 1000;
  const start = at, end = batches[batches.length - 1].at / 1000 + 2;
  play = (passed) => {
    at += passed;
    while (i < batches.length && batches[i].at / 1000 <= at) batches[i++].events.forEach(apply);
    if (at > end) {
      // From the beginning, without the news of the last round.
      model.reset();
      world?.clear();
      at = start;
      i = 0;
    }
  };
}

async function begin(): Promise<void> {
  // Only the hub knows this address. Without one the page shows a recording.
  const hub = !location.hostname.endsWith('.github.io') && await fetch('state', { headers: { Accept: 'application/json' } }).then((r) => r.ok && r.headers.get('content-type') === 'application/json', () => false);
  if (hub) return live();
  const demo = await fetch('demo.json').then((r) => (r.ok ? (r.json() as Promise<Batch[]>) : null), () => null);
  if (demo?.length) replay(demo); else status('lost', 'No hub and no recording found');
}

// ---- Numbers and lists, four times a second

const row = (p: Program) => {
  const tr = document.createElement('tr');
  const bad = p.failures.reduce((a, b) => a + b, 0);
  if (bad) tr.className = 'bad';
  const th = make('th', '', p.name) as HTMLTableCellElement;
  th.scope = 'row';
  tr.append(th, make('td', '', String(p.open)), make('td', '', (p.recent.reduce((a, b) => a + b, 0) / 5).toFixed(1)), make('td', '', bytes(p.sent)));
  return tr;
};

let headline = '';
function lists(): void {
  const rate = model.rate(), failing = model.failing(), wait = model.typicalWait();
  const worst = model.news.find((n) => n.bad && clock - n.at < 4);
  const text = !model.servers.size ? 'Waiting for the first heartbeat'
    : worst ? worst.text
    : rate < 0.4 ? 'Quiet' : `${Math.round(rate) || 1} new ${Math.round(rate) > 1 ? 'connections' : 'connection'} a second`;
  if (text !== headline) $('headline').textContent = headline = text;
  $('headline').classList.toggle('bad', !!worst);
  // Screen readers hear about trouble, and not about every number.
  const alarm = worst?.text ?? '';
  if ($('alarm').textContent !== alarm) $('alarm').textContent = alarm;

  const servers = [...model.servers.values()];
  const cpu = servers.length ? Math.max(...servers.map((s) => s.cpu)) : 0, mem = servers.length ? Math.max(...servers.map((s) => s.mem)) : 0;
  $('names').textContent = servers.map((s) => s.name).join(', ') || 'none';
  $('open').textContent = String(model.open.size);
  $('wait').textContent = wait === null ? 'none yet' : wait < 1000 ? `${wait} ms` : `${(wait / 1000).toFixed(1)} s`;
  $('cpu').textContent = `${Math.round(cpu)}%`;
  $('mem').textContent = `${Math.round(mem)}%`;
  $('cpu').classList.toggle('bad', cpu > 90);
  $('mem').classList.toggle('bad', mem > 90);
  const lost = servers.reduce((a, s) => a + s.lost, 0) + model.skipped;
  $('lost').textContent = lost ? `Missing: ${lost} ${lost === 1 ? 'event' : 'events'}. More happened than could be sent.` : '';

  const programs = [...model.programs.values()].sort((a, b) => b.total + b.open - a.total - a.open || a.name.localeCompare(b.name)).slice(0, 12);
  $('programs').replaceChildren(...programs.map(row));
  $('news').replaceChildren(...model.news.map((n) => {
    const li = make('li', n.bad ? 'bad' : '');
    const ago = Math.max(0, Math.round(clock - n.at));
    li.append(make('span', '', n.times > 1 ? `${n.text}, ${n.times} times` : n.text), make('time', '', ago < 2 ? 'now' : `${ago} s ago`));
    return li;
  }));
  $('no-news').hidden = model.news.length > 0;
  $('chart').classList.toggle('bad', failing > 0);
  draw();
}

function draw(): void {
  const chart = $<HTMLCanvasElement>('chart');
  const w = chart.clientWidth, h = chart.clientHeight, ratio = Math.min(devicePixelRatio, 2);
  if (!w || !h) return;
  if (chart.width !== Math.round(w * ratio) || chart.height !== Math.round(h * ratio)) {
    chart.width = Math.round(w * ratio);
    chart.height = Math.round(h * ratio);
  }
  const x = chart.getContext('2d')!;
  x.setTransform(ratio, 0, 0, ratio, 0, 0);
  x.clearRect(0, 0, w, h);
  // The current second is not over yet, so it is left out.
  const list = model.seconds.slice(0, -1), n = list.length;
  const top = Math.max(5, ...list.map((s) => s.opened + s.failed));
  const step = w / n, wide = Math.max(1, step - 2);
  list.forEach((s, i) => {
    const good = (s.opened / top) * (h - 2), bad = s.failed ? Math.max(3, (s.failed / top) * (h - 2)) : 0;
    x.fillStyle = '#2bbfa3';
    x.fillRect(i * step, h - good, wide, good);
    x.fillStyle = '#ff6a5e';
    x.fillRect(i * step, h - good - bad, wide, bad);
  });
  $('peak').textContent = `Most in one second: ${Math.max(...list.map((s) => s.opened + s.failed))}`;
}

$('pause').addEventListener('click', () => {
  paused = !paused;
  $('pause').textContent = paused ? 'Continue' : 'Pause';
});
$('span').textContent = `Last ${SECONDS} seconds`;
setInterval(() => { if (!paused && !document.hidden) lists(); }, 250);
lists();
begin();
