import assert from "node:assert/strict";
import { once } from "node:events";
import { connect, createServer, Server, type AddressInfo } from "node:net";
import { PassThrough, type Duplex } from "node:stream";
import test, { type TestContext } from "node:test";

import { TunnelError } from "./loopback-tunnel";
import { createScreenSharingForward, preferredPort } from "./screen-sharing-forward";

const DEVICE = "device-1";

/** The forward over a fake tunnel, with every connection asked of it, URL opened and listener created on record. */
function setup(t: TestContext, tunnel: () => Promise<Duplex> = async () => new PassThrough()) {
  const ports: number[] = [];
  const opened: URL[] = [];
  const listeners: Server[] = [];
  const listen = Server.prototype.listen;
  t.mock.method(Server.prototype, "listen", function (this: Server, ...args: unknown[]) {
    listeners.push(this);
    return Reflect.apply(listen, this, args) as Server;
  });
  const forward = createScreenSharingForward({
    connect: (_daemonId, port) => (ports.push(port), tunnel()),
    openUrl: async (url) => void opened.push(new URL(url)),
    log: () => undefined,
  });
  t.after(() => forward.dispose());
  return { forward, ports, opened, listeners };
}

test("a failed probe reports the tunnel's reason and opens nothing", async (t) => {
  const { forward, opened, listeners } = setup(t, () => Promise.reject(new TunnelError("refused", "connection refused")));
  assert.deepEqual(await forward.open(DEVICE), { ok: false, reason: "refused" });
  assert.equal(listeners.length, 0);
  assert.deepEqual(opened, []);
});

test("a device keeps one loopback-only listener on its own port across opens", async (t) => {
  const { forward, ports, opened, listeners } = setup(t);
  assert.deepEqual(await Promise.all([forward.open(DEVICE), forward.open(DEVICE)]), [{ ok: true }, { ok: true }]);
  assert.deepEqual(await forward.open(DEVICE), { ok: true });
  assert.equal(listeners.length, 1);
  assert.equal((listeners[0].address() as AddressInfo).address, "127.0.0.1");
  assert.deepEqual(new Set(opened.map((url) => url.href)), new Set([`vnc://127.0.0.1:${preferredPort(DEVICE)}`]));
  assert.deepEqual(new Set(ports), new Set([5900]));
});

test("a device whose port is taken is served from another one", async (t) => {
  const squatter = createServer().listen(preferredPort(DEVICE), "127.0.0.1");
  t.after(() => squatter.close());
  await once(squatter, "listening");
  const { forward, opened } = setup(t);
  assert.deepEqual(await forward.open(DEVICE), { ok: true });
  assert.equal(opened[0].hostname, "127.0.0.1");
  assert.notEqual(Number(opened[0].port), preferredPort(DEVICE));
});

test("a viewer that arrives while the device is away is connected once it is back", async (t) => {
  const back = new PassThrough();
  back.write("RFB 003.889\n");
  const answers: Array<() => Promise<Duplex>> = [
    async () => new PassThrough(),
    () => Promise.reject(new TunnelError("offline", "the device changed network")),
    async () => back,
  ];
  const { forward, opened } = setup(t, () => answers.shift()!());
  assert.deepEqual(await forward.open(DEVICE), { ok: true });
  const viewer = connect(Number(opened[0].port), "127.0.0.1");
  t.after(() => viewer.destroy());
  const [banner] = await once(viewer, "data");
  assert.equal(String(banner), "RFB 003.889\n");
  assert.equal(answers.length, 0);
});

test("quitting closes the listener and cuts what is live on it", async (t) => {
  const streams: PassThrough[] = [];
  const { forward, opened, listeners } = setup(t, async () => {
    const stream = new PassThrough();
    streams.push(stream);
    return stream;
  });
  assert.deepEqual(await forward.open(DEVICE), { ok: true });
  const viewer = connect(Number(opened[0].port), "127.0.0.1");
  viewer.on("error", () => undefined);
  await once(listeners[0], "connection");

  const closed = once(viewer, "close");
  forward.dispose();
  await closed;
  assert.equal(streams.length, 2, "the probe and the viewer each had their own stream");
  assert.ok(streams.every((stream) => stream.destroyed));
  assert.equal(listeners[0].listening, false);
});
