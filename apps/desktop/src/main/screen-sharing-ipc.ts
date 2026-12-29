import { ipcMain } from "electron";
import type { DesktopScreenSharingResult } from "../shared/desktop-bridge";
import { IPC } from "../shared/ipc";
import type { TrustedSenders } from "./ipc";
import { isTrustedRendererUrl } from "./ipc-trust";
import type { ScreenSharingForward } from "./screen-sharing-forward";

/** The page names a device and nothing else: the port and the URL are main's. Without a native transport (`forward` absent) no device is reachable. */
export function registerScreenSharingIpc(forward: ScreenSharingForward | undefined, trusted: TrustedSenders): void {
  const id = (value: unknown): value is string => typeof value === "string" && value.length > 0 && value.length <= 255 && !/[\x00-\x1f\x7f]/.test(value);
  ipcMain.handle(IPC.screenSharingOpen, async (event, raw: unknown): Promise<DesktopScreenSharingResult> => {
    const daemonId = (raw as { daemonId?: unknown } | null)?.daemonId;
    if (!isTrustedRendererUrl(event.senderFrame?.url, trusted) || !id(daemonId) || !forward) return { ok: false, reason: "offline" };
    return forward.open(daemonId);
  });
}
