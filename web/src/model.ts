/** Turns the stream of events into what the page shows. Knows nothing about drawing. */
export interface Open { t: 'open' | 'fail'; s: number; id: number; in: boolean; proc: string; port: number; peer: string; kind: 'local' | 'private' | 'public' }
export interface Close { t: 'close'; s: number; id: number; in: boolean; proc: string; port: number; received: number; sent: number; ms: number; rtt: number; again: number }
export type Event =
  | Open | Close
  | { t: 'again'; s: number; id: number; proc: string; port: number }
  | { t: 'exec' | 'oom'; s: number; proc: string }
  | { t: 'stat'; s: number; cpu: number; mem: number; load: number; lost: number }
  | { t: 'join'; s: number; name: string }
  | { t: 'leave'; s: number };
export interface Batch { at: number; skipped: number; events: Event[] }
export interface Snapshot { servers: { id: number; name: string; stat: { cpu: number; mem: number; load: number; lost: number } | null }[]; open: Open[] }

export interface Program {
  name: string; open: number; total: number; received: number; sent: number; recent: number[]; failures: number[]; last: number;
}
export interface News { key: string; text: string; bad: boolean; at: number; times: number }

export const SECONDS = 60;
const NEWS = 7;

export class Model {
  servers = new Map<number, { name: string; cpu: number; mem: number; lost: number }>();
  programs = new Map<string, Program>();
  open = new Map<string, Open>();
  /** New connections, failures and packets sent again, for each second. */
  seconds: { opened: number; failed: number; again: number }[] = [];
  news: News[] = [];
  waits: number[] = [];
  skipped = 0;
  private second = 0;

  constructor() { this.reset(); }

  reset(): void {
    this.servers.clear();
    this.programs.clear();
    this.open.clear();
    this.news = [];
    this.waits = [];
    this.skipped = 0;
    this.second = 0;
    this.seconds = Array.from({ length: SECONDS }, () => ({ opened: 0, failed: 0, again: 0 }));
  }

  load(s: Snapshot, now: number): void {
    this.reset();
    for (const x of s.servers) this.servers.set(x.id, { name: x.name, cpu: x.stat?.cpu ?? 0, mem: x.stat?.mem ?? 0, lost: x.stat?.lost ?? 0 });
    for (const o of s.open) {
      this.open.set(`${o.s}:${o.id}`, o);
      this.program(o.proc, now).open++;
    }
  }

  /** Moves on to the current second. Times are in seconds. */
  tick(now: number): void {
    const second = Math.floor(now);
    if (!this.second) this.second = second;
    for (let n = Math.min(SECONDS, second - this.second); n > 0; n--) {
      this.seconds.push({ opened: 0, failed: 0, again: 0 });
      this.seconds.shift();
      for (const p of this.programs.values()) {
        p.recent.push(0);
        p.recent.shift();
        p.failures.push(0);
        p.failures.shift();
      }
    }
    this.second = second;
    for (const [name, p] of this.programs) if (!p.open && now - p.last > SECONDS) this.programs.delete(name);
  }

  program(name: string, now: number): Program {
    let p = this.programs.get(name);
    if (!p) {
      p = { name, open: 0, total: 0, received: 0, sent: 0, recent: Array(5).fill(0), failures: Array(5).fill(0), last: now };
      this.programs.set(name, p);
    }
    p.last = now;
    return p;
  }

  apply(e: Event, now: number): void {
    const current = this.seconds[SECONDS - 1];
    switch (e.t) {
      case 'open': {
        const p = this.program(e.proc, now);
        this.open.set(`${e.s}:${e.id}`, e);
        p.open++;
        p.total++;
        p.recent[4]++;
        // Both ends of a connection inside the server report it. It counts once.
        if (!(e.in && e.kind === 'local')) current.opened++;
        break;
      }
      case 'fail': {
        const p = this.program(e.proc, now);
        p.failures[4]++;
        current.failed++;
        this.tell(`fail ${e.proc} ${e.port}`, `${e.proc} cannot reach port ${e.port}`, true, now);
        break;
      }
      case 'close': {
        const p = this.program(e.proc, now);
        // Opened before this page was, so it was never counted.
        const key = `${e.s}:${e.id}`, opened = this.open.get(key);
        if (this.open.delete(key)) p.open--;
        p.received += e.received;
        p.sent += e.sent;
        if (e.in && opened && opened.kind !== 'local') {
          this.waits.push(e.ms);
          if (this.waits.length > 200) this.waits.shift();
        }
        break;
      }
      case 'again': current.again++; break;
      case 'exec': this.tell(`exec ${e.proc}`, `${e.proc} started`, false, now); break;
      case 'oom': this.tell(`oom ${e.proc}`, `${e.proc} was stopped because the memory was full`, true, now); break;
      case 'stat': {
        const s = this.servers.get(e.s);
        if (s) Object.assign(s, { cpu: e.cpu, mem: e.mem, lost: e.lost });
        break;
      }
      case 'join':
        this.servers.set(e.s, { name: e.name, cpu: 0, mem: 0, lost: 0 });
        this.tell(`join ${e.s}`, `${e.name} connected`, false, now);
        break;
      case 'leave': {
        this.tell(`leave ${e.s}`, `${this.servers.get(e.s)?.name ?? 'A server'} disconnected`, true, now);
        this.servers.delete(e.s);
        for (const [key, o] of this.open) {
          if (o.s !== e.s) continue;
          this.open.delete(key);
          const p = this.programs.get(o.proc);
          if (p) p.open--;
        }
      }
    }
  }

  private tell(key: string, text: string, bad: boolean, now: number): void {
    const old = this.news.find((n) => n.key === key && now - n.at < 20);
    if (old) {
      old.times++;
      old.at = now;
      return;
    }
    this.news.unshift({ key, text, bad, at: now, times: 1 });
    this.news.length = Math.min(this.news.length, NEWS);
  }

  /** Connections a second, over the last three whole seconds. */
  rate(): number {
    return this.seconds.slice(-4, -1).reduce((a, s) => a + s.opened, 0) / 3;
  }

  failing(): number {
    return this.seconds.slice(-4).reduce((a, s) => a + s.failed, 0);
  }

  typicalWait(): number | null {
    if (this.waits.length < 5) return null;
    return [...this.waits].sort((a, b) => a - b)[this.waits.length >> 1];
  }
}

export function bytes(n: number): string {
  if (n < 1000) return `${n} B`;
  const units = ['kB', 'MB', 'GB', 'TB'];
  let i = -1;
  do { n /= 1000; i++; } while (n >= 999.5 && i < 3);
  return `${n < 10 ? n.toFixed(1) : Math.round(n)} ${units[i]}`;
}
