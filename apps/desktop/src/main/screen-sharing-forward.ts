/**
 * A remote Mac's screen through macOS Screen Sharing (plan 20261229-locked-screen-sharing-unlock).
 * Apple's app shows and drives the remote, its lock screen included; Coflux only carries the
 * connection, from a listener on this Mac's loopback through the device's loopback tunnel to the
 * remote's own Screen Sharing. The two Macs need no network in common, and Coflux never sees a
 * password: Apple's window talks to the remote directly.
 *
 * Main probes the remote first, so a Screen Sharing that is off, an old runtime or an unreachable
 * device comes back as a reason the page can explain, then opens `vnc://127.0.0.1:<port>`. The
 * listener has no authentication of its own; what bounds it is the loopback-only bind, the idle
 * close and the macOS account the remote still asks for.
 */
import { createHash } from "node:crypto";
import { createServer, type Server, type Socket } from "node:net";
import type { Duplex } from "node:stream";
import { setTimeout as delay } from "node:timers/promises";

import { splice } from "./browser-proxy";
import { TunnelError, type TunnelFailureReason } from "./loopback-tunnel";

/** The remote's Screen Sharing (VNC) port on its own loopback; fixed here, never taken from the page. */
const REMOTE_VNC_PORT = 5900;
/**
 * A listener with no open connection for this long closes; live connections are never cut by it.
 * Long enough for a password prompt left waiting and for Apple's app to reconnect by itself after a
 * dropped tunnel.
 */
const IDLE_CLOSE_MS = 10 * 60_000;
/**
 * How long a viewer waits for a device that is away. A device that changes network drops the tunnel and
 * is back within seconds; turning the viewer away meanwhile would end Apple's own reconnect.
 */
const AWAY_HOLD_MS = 60_000;
const AWAY_RETRY_MS = 1_000;
/** Below macOS's ephemeral range (49152 and up), clear of this repository's development ports. */
const FIRST_PORT = 41_000;
const PORT_COUNT = 8_000;

export type ScreenSharingResult = { ok: true } | { ok: false; reason: TunnelFailureReason };

export type ScreenSharingForwardOptions = {
  /** A connection to `port` on the device's loopback; rejects with a `TunnelError`. */
  connect: (daemonId: string, port: number) => Promise<Duplex>;
  /** Opens a URL in its handler app; called only with the `vnc:` URL built here. */
  openUrl: (url: string) => Promise<void>;
  log: (message: string, detail?: unknown) => void;
};

type Forward = {
  daemonId: string;
  server: Server;
  port: number;
  sockets: Set<Socket>;
  idleTimer: ReturnType<typeof setTimeout> | undefined;
};

/** One port per device on every run: a password saved for `127.0.0.1:<port>` then belongs to one Mac. */
export function preferredPort(daemonId: string): number {
  return FIRST_PORT + (createHash("sha256").update(daemonId).digest().readUInt32BE(0) % PORT_COUNT);
}

export function createScreenSharingForward(options: ScreenSharingForwardOptions) {
  const forwards = new Map<string, Promise<Forward>>();

  const message = (error: unknown) => (error instanceof Error ? error.message : String(error));

  function armIdle(forward: Forward) {
    clearTimeout(forward.idleTimer);
    if (!forward.server.listening || forward.sockets.size > 0) return;
    forward.idleTimer = setTimeout(() => close(forward), IDLE_CLOSE_MS);
    forward.idleTimer.unref?.();
  }

  function close(forward: Forward) {
    clearTimeout(forward.idleTimer);
    forwards.delete(forward.daemonId);
    forward.server.close();
    // The tunnel stream of each socket goes with it (`splice`).
    for (const socket of forward.sockets) socket.destroy();
  }

  async function tunnelFor(daemonId: string, socket: Socket): Promise<Duplex> {
    const until = Date.now() + AWAY_HOLD_MS;
    for (;;) {
      try {
        return await options.connect(daemonId, REMOTE_VNC_PORT);
      } catch (error) {
        const away = error instanceof TunnelError && error.reason === "offline";
        if (!away || socket.destroyed || Date.now() >= until) throw error;
      }
      await delay(AWAY_RETRY_MS, undefined, { ref: false });
    }
  }

  function accept(forward: Forward, socket: Socket) {
    if (!forward.server.listening) {
      socket.destroy();
      return;
    }
    forward.sockets.add(socket);
    clearTimeout(forward.idleTimer);
    socket.on("error", () => undefined);
    socket.on("close", () => {
      forward.sockets.delete(socket);
      armIdle(forward);
    });
    socket.pause();
    // Each accepted socket gets its own tunnel stream; they count against the lane's connection cap.
    tunnelFor(forward.daemonId, socket).then(
      (stream) => {
        if (socket.destroyed) stream.destroy();
        else splice(socket, stream, Buffer.alloc(0));
      },
      (error) => {
        options.log("screen sharing forward: tunnel connect failed", { daemonId: forward.daemonId, error: message(error) });
        socket.destroy();
      },
    );
  }

  function listen(daemonId: string, port: number): Promise<Forward> {
    return new Promise((resolve, reject) => {
      const server = createServer();
      const forward: Forward = { daemonId, server, port, sockets: new Set(), idleTimer: undefined };
      server.on("connection", (socket) => accept(forward, socket));
      server.once("error", reject);
      // Loopback only: without a host this would bind every interface and expose the remote's screen to the LAN.
      server.listen(port, "127.0.0.1", () => {
        server.off("error", reject);
        server.on("error", (error) => options.log("screen sharing forward: listener error", { daemonId, error: error.message }));
        forward.port = (server.address() as { port: number }).port;
        resolve(forward);
      });
    });
  }

  function forwardFor(daemonId: string): Promise<Forward> {
    const existing = forwards.get(daemonId);
    if (existing) return existing;
    const started = listen(daemonId, preferredPort(daemonId)).catch((error) => {
      // Taken, most likely by another Coflux on this Mac: any free port works, a saved password just will not match.
      options.log("screen sharing forward: preferred port unavailable", { daemonId, error: message(error) });
      return listen(daemonId, 0);
    });
    forwards.set(daemonId, started);
    started.catch(() => forwards.delete(daemonId));
    return started;
  }

  /** Probes the remote's Screen Sharing, then opens Apple's app on a loopback forward to it. */
  async function open(daemonId: string): Promise<ScreenSharingResult> {
    try {
      // The probe stream is classification only: a VNC server speaks first, so it is never reused.
      const probe = await options.connect(daemonId, REMOTE_VNC_PORT);
      probe.on("error", () => undefined);
      probe.destroy();
    } catch (error) {
      const reason: TunnelFailureReason = error instanceof TunnelError ? error.reason : "offline";
      options.log("screen sharing probe failed", { daemonId, reason, error: message(error) });
      return { ok: false, reason };
    }
    try {
      const forward = await forwardFor(daemonId);
      armIdle(forward);
      await options.openUrl(`vnc://127.0.0.1:${forward.port}`);
      return { ok: true };
    } catch (error) {
      options.log("screen sharing could not be opened", { daemonId, error: message(error) });
      return { ok: false, reason: "offline" };
    }
  }

  /** The app is quitting: every listener and everything live on it go. */
  function dispose() {
    for (const forward of [...forwards.values()]) void forward.then(close, () => undefined);
  }

  return { open, dispose };
}

export type ScreenSharingForward = ReturnType<typeof createScreenSharingForward>;
