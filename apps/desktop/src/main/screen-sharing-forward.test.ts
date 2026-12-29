import assert from "node:assert/strict";
import { once } from "node:events";
import { connect, Server } from "node:net";
import { PassThrough, type Duplex } from "node:stream";
import test, { type TestContext } from "node:test";
import { setImmediate as nextMacrotask } from "node:timers/promises";

import { TunnelError } from "./loopback-tunnel";
import { createScreenSharingForward } from "./screen-sharing-forward";

const DEVICE = "device-1";

/** The forward over a fake tunnel whose connections the test answers, with every listener it creates on record. */
function setup(t: TestContext) {
  const connects: Array<{ port: number; resolve: (stream: Duplex) => void; reject: (error: Error) => void }> = [];
  const opened: string[] = [];
  const listeners: Server[] = [];
  const listen = Server.prototype.listen;
  t.mock.method(Server.prototype, "listen", function (this: Server, ...args: unknown[]) {
    listeners.push(this);
    return Reflect.apply(listen, this, args) as Server;
  });
  const forward = createScreenSharingForward({
    connect: (_daemonId, port) => new Promise((resolve, reject) => connects.push({ port, resolve, reject })),
    openUrl: async (url) => void opened.push(url),
    log: () => undefined,
  });
  t.after(() => forward.dispose());
  return { forward, connects, opened, listeners };
}

/** Lets promise continuations run while I/O and `nextTick` callbacks, a listener's "listening" among them, still wait. */
async function microtasks() {
  for (let i = 0; i < 10; i++) await Promise.resolve();
}

for (const teardown of ["closeDevice", "dispose"] as const) {
  test(`${teardown} during the probe opens nothing, and a later handoff works`, async (t) => {
    const { forward, connects, opened, listeners } = setup(t);
    const abandoned = forward.open(DEVICE);
    forward[teardown](DEVICE);
    connects[0].resolve(new PassThrough());
    assert.deepEqual(await abandoned, { ok: false, reason: "offline" });
    assert.equal(listeners.length, 0);
    assert.deepEqual(opened, []);

    const next = forward.open(DEVICE);
    connects[1].resolve(new PassThrough());
    assert.deepEqual(await next, { ok: true });
    assert.equal(opened.length, 1);
    assert.match(opened[0], /^vnc:\/\/127\.0\.0\.1:\d+$/);
    assert.deepEqual(connects.map((item) => item.port), [5900, 5900]);
  });

  test(`${teardown} while the listener is being set up leaves no listener and opens nothing`, async (t) => {
    const { forward, connects, opened, listeners } = setup(t);
    const abandoned = forward.open(DEVICE);
    connects[0].resolve(new PassThrough());
    await microtasks();
    assert.equal(listeners.length, 1, "the listener is being set up");
    forward[teardown](DEVICE);

    // A new handoff must not inherit the abandoned listener.
    const next = forward.open(DEVICE);
    connects[1].resolve(new PassThrough());
    assert.deepEqual(await abandoned, { ok: false, reason: "offline" });
    assert.deepEqual(await next, { ok: true });
    await nextMacrotask();
    assert.deepEqual(listeners.map((listener) => listener.listening), [false, true]);
    assert.equal(opened.length, 1);
  });
}

test("a teardown cuts the live connection and leaves no idle timer behind", async (t) => {
  const { forward, connects, opened, listeners } = setup(t);
  const handoff = forward.open(DEVICE);
  connects[0].resolve(new PassThrough());
  assert.deepEqual(await handoff, { ok: true });

  const viewer = connect(Number(new URL(opened[0]).port), "127.0.0.1");
  viewer.on("error", () => undefined);
  await once(listeners[0], "connection");
  const stream = new PassThrough();
  connects[1].resolve(stream);
  await microtasks();

  const timers = t.mock.method(globalThis, "setTimeout");
  const closed = once(viewer, "close");
  forward.closeDevice(DEVICE);
  await closed;
  await nextMacrotask();
  assert.equal(stream.destroyed, true);
  assert.equal(listeners[0].listening, false);
  assert.equal(timers.mock.calls.filter((call) => call.arguments[1] === 60_000).length, 0);
});

test("a failed probe reports the tunnel's reason and opens nothing", async (t) => {
  const { forward, connects, opened, listeners } = setup(t);
  const handoff = forward.open(DEVICE);
  connects[0].reject(new TunnelError("refused", "connection refused"));
  assert.deepEqual(await handoff, { ok: false, reason: "refused" });
  assert.equal(listeners.length, 0);
  assert.deepEqual(opened, []);
});
