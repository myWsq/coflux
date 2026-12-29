import type { DaemonInfo } from "@coflux/protocol";

import { desktop } from "@/config";
import { deviceOsOf } from "@/components/workbench/device-os";
import type { DesktopScreenSharingResult } from "../../../shared/desktop-bridge";

type Failure = Extract<DesktopScreenSharingResult, { ok: false }>["reason"];

const FAILURES: Record<Failure, (name: string) => string> = {
  refused: (name) => `「${name}」没有开启「屏幕共享」。请在那台 Mac 的「系统设置 → 通用 → 共享」里打开后重试。`,
  unsupported: (name) => `「${name}」上的 Coflux 版本太旧，请更新后重试。`,
  offline: (name) => `暂时连不上「${name}」，请确认它在线、没有睡眠后重试。`,
};

/** A device whose screen macOS Screen Sharing can show: another Mac. Whether Screen Sharing is on there is only known by trying. */
export function hasSharedScreen(daemon: DaemonInfo, localDaemonId: string | null | undefined): boolean {
  return deviceOsOf(daemon.platform) === "mac" && daemon.daemonId !== localDaemonId;
}

/** Opens the device's screen in macOS Screen Sharing; answers with what to tell the user, or null once Apple's app was opened. */
export async function openScreenSharing(daemonId: string, name: string): Promise<string | null> {
  const result = await desktop.screenSharingOpen(daemonId).catch((): DesktopScreenSharingResult => ({ ok: false, reason: "offline" }));
  return result.ok ? null : FAILURES[result.reason](name);
}
