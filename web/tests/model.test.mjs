import assert from 'node:assert/strict';
import test from 'node:test';
import { bytes, Model, SECONDS } from '../src/model.ts';

const open = (id, more = {}) => ({ t: 'open', s: 1, id, in: true, proc: 'api', port: 80, peer: '203.0.x.x', kind: 'public', ...more });
const close = (id, more = {}) => ({ t: 'close', s: 1, id, in: true, proc: 'api', port: 80, received: 10, sent: 20, ms: 5, rtt: 1, again: 0, ...more });

test('counts connections that open and close', () => {
  const m = new Model();
  m.tick(1);
  m.apply(open(1), 1);
  m.apply(open(2), 1);
  m.apply(close(1), 1);
  assert.equal(m.open.size, 1);
  assert.deepEqual([m.programs.get('api').open, m.programs.get('api').total, m.programs.get('api').sent], [1, 2, 20]);
});

test('a connection that was open before the page never makes the count negative', () => {
  const m = new Model();
  m.apply(close(9), 1);
  assert.equal(m.programs.get('api').open, 0);
});

test('continues from a snapshot', () => {
  const m = new Model();
  m.load({ servers: [{ id: 1, name: 'a', stat: null }], open: [open(1), open(2)] }, 1);
  m.apply(close(2), 1);
  assert.equal(m.programs.get('api').open, 1);
});

test('forgets a server that leaves, and only that one', () => {
  const m = new Model();
  m.apply({ t: 'join', s: 1, name: 'one' }, 1);
  m.apply({ t: 'join', s: 2, name: 'two' }, 1);
  m.apply(open(1), 1);
  m.apply(open(1, { s: 2 }), 1);
  m.apply({ t: 'leave', s: 1 }, 2);
  assert.deepEqual([m.open.size, m.servers.size, m.programs.get('api').open], [1, 1, 1]);
});

test('puts the same news together', () => {
  const m = new Model();
  for (let i = 0; i < 12; i++) m.apply({ ...open(i), t: 'fail', port: 5432 }, 1);
  assert.equal(m.news.length, 1);
  assert.equal(m.news[0].times, 12);
  assert.equal(m.failing(), 12);
});

test('keeps one minute and removes quiet programs', () => {
  const m = new Model();
  m.tick(10);
  m.apply({ ...open(1), t: 'fail' }, 10);
  m.tick(11);
  assert.equal(m.seconds.at(-2).failed, 1);
  m.tick(500);
  assert.equal(m.seconds.length, SECONDS);
  assert.ok(m.seconds.every((s) => s.failed === 0));
  assert.equal(m.programs.size, 0);
});

test('writes sizes for people', () => {
  assert.deepEqual([0, 999, 1000, 999_600, 12_345_678].map(bytes), ['0 B', '999 B', '1.0 kB', '1.0 MB', '12 MB']);
});

test('a connection inside the server counts once, and only visits have a duration', () => {
  const m = new Model();
  m.apply(open(1, { kind: 'local', in: false, proc: 'web' }), 1);
  m.apply(open(2, { kind: 'local' }), 1);
  m.apply(close(2, { ms: 999 }), 1);
  assert.equal(m.seconds.at(-1).opened, 1);
  assert.equal(m.waits.length, 0);
  m.apply(open(3), 1);
  m.apply(close(3), 1);
  assert.deepEqual(m.waits, [5]);
});
