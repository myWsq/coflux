import { NativeTailcatTransport } from "./tailcat-transport";
import { registerTailcatIpc } from "./tailcat-ipc";
import { startClientBroker } from "./client-broker";
import { createHash, randomUUID } from "node:crypto";
import { createDesktopAccount } from "./desktop-account";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { homedir, hostname } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { app, clipboard, dialog, Menu, net, protocol, safeStorage, session, shell, systemPreferences, type BrowserWindow, type WebContents } from "electron";
import WebSocket from "ws";

import type { DesktopCommand } from "../shared/desktop-bridge";
import { IPC } from "../shared/ipc";
import { APP_ORIGIN, APP_SCHEME, APP_URL, registerAppProtocol } from "./app-protocol";
import { locateClaudePluginDir, locateDaemonBundle, resolveDaemonBundleDir } from "./daemon-bundle";
import { createDaemonManager, execCommand, type DaemonManager } from "./daemon-manager";
import { daemonHomePaths } from "./daemon-paths";
import { registerIpc } from "./ipc";
import { log } from "./log";
import { buildAppMenu } from "./menu";
import { setDockBadge, setDockBadgeLabel, showWorkspaceNotification } from "./notifications";
import { DESKTOP_ORIGIN, rewriteHandshakeHeaders } from "./origin";
import { createExecutorConfigStore, createExecutorRuntime } from "@coflux/executor";
import { createExecutorHost, type ExecutorHost } from "./executor-host";
import { createExecutorSettingsWriter } from "./executor-settings-writer";
import { createBrowserLogin } from "./browser-login";
import { createRendererResetListener } from "./renderer-reset";
import { readSettingsFile, resolveServerUrl } from "./settings";
import { createTokenStore } from "./token-store";
import { devLogin, devLoginPlan } from "./dev-login";
import { createUpdater } from "./updater";
import { createMainWindow, openExternalIfHttp } from "./window";
import { createBrowserHost } from "./browser-host";
import { LoopbackTunnels } from "./loopback-tunnel";
import { createScreenHost } from "./screen-host";
import { createScreenSharingForward } from "./screen-sharing-forward";
import { registerScreenSharingIpc } from "./screen-sharing-ipc";
import { registerWorkspaceFileIpc } from "./workspace-files";
import { createDictationCredentials } from "./dictation-credentials";
import { createDictationHost } from "./dictation-session";
import type { SpeechSocket } from "./dictation-transcriber";
import { isTrustedRendererUrl } from "./ipc-trust";
import { DeviceScope } from "@coflux/protocol";

// scheme 特权只能在 ready 之前注册一次：standard（有 host、相对路径可解析）+ secure（安全上下文，
// IndexedDB/crypto.subtle 可用）+ fetch/流式/代码缓存。不 bypassCSP——CSP 由响应头自己带。
protocol.registerSchemesAsPrivileged([
  { scheme: APP_SCHEME, privileges: { standard: true, secure: true, supportFetchAPI: true, corsEnabled: true, stream: true, codeCache: true } },
]);

// electron-vite dev 注入；打包运行时为空 → 一律走 coflux-app://app/
const devRendererUrl = process.env.ELECTRON_RENDERER_URL;
const trusted = { appOrigin: APP_ORIGIN, devRendererUrl };

// 未打包（electron-vite dev / preview、本机 pack 之外的直接启动）与安装版不共用 userData：token、IndexedDB
// 身份与 loopback grant 互不可见，本机联调不污染日常使用的安装版。必须在 requestSingleInstanceLock 之前设置
// （单实例锁文件就在 userData 里），否则 dev 与安装版还会互相抢锁。
if (process.env.COFLUX_DESKTOP_USER_DATA) {
  app.setPath("userData", resolve(process.env.COFLUX_DESKTOP_USER_DATA));
} else if (!app.isPackaged) app.setPath("userData", `${app.getPath("userData")}-dev`);

// Dev-only instance label (plan 20260916-desktop-preview-parallel): scripts/dev.mjs derives it from
// the worktree and hands it over here, so parallel previews are identifiable by window title and
// Dock badge. A labelled input, nothing more — the main process never works out which instance it
// is. Absent in every packaged run, and then titles and Dock behave exactly as before.
const instanceLabel = process.env.COFLUX_DESKTOP_INSTANCE_LABEL?.trim() || undefined;

// electron-vite 惯例：preload / 渲染层产物按主进程模块的相对位置找（out/main → out/preload、out/renderer）。
// 不用 app 的 appPath：`electron out/main/index.js` 直接启动时它指向 out/main，会多拼一层；
// 相对主模块的路径在 asar 内、electron-vite dev/preview、直接启动三种方式下都成立。
const PRELOAD_PATH = fileURLToPath(new URL("../preload/index.cjs", import.meta.url));
const RENDERER_ROOT = fileURLToPath(new URL("../renderer/", import.meta.url));

let mainWindow: BrowserWindow | null = null;
let quitting = false;
let daemonManager: DaemonManager | null = null;
let localConnect: Promise<void> | null = null;
// Executor: the quit path has to reach the host, so it lives at module scope.
let executorHost: ExecutorHost | null = null;

function showMainWindow(): void {
  if (!mainWindow || mainWindow.isDestroyed()) return;
  if (mainWindow.isMinimized()) mainWindow.restore();
  mainWindow.show();
  mainWindow.focus();
}

function sendToRenderer(channel: string, payload: unknown): void {
  if (!mainWindow || mainWindow.isDestroyed()) return;
  mainWindow.webContents.send(channel, payload);
}

/**
 * App commands (native menu, shortcuts typed inside a built-in browser page) are acted on by the
 * workbench page, so the keyboard goes back to it first. Otherwise a focused browser page keeps it:
 * the ＋ menu that ⌘T opens gets DOM focus on its first item but no `:focus` highlight, because
 * Chromium matches `:focus` only in the focused page, and arrows / Enter go to the browser page.
 */
function sendCommand(command: DesktopCommand): void {
  if (!mainWindow || mainWindow.isDestroyed()) return;
  mainWindow.webContents.focus();
  mainWindow.webContents.send(IPC.command, command);
}

// userData 下的三份文件：settings.json 是用户手编的配置；session-token.bin 是 safeStorage 加密的会话 token；
// window-state.json 是窗口 bounds（plan 106）。后两份由 app 自己维护，不与 settings.json 混放。
const settingsPath = () => join(app.getPath("userData"), "settings.json");
const tokenPath = () => join(app.getPath("userData"), "session-token.bin");
/** The session of a dev build signed in to a local server by itself (dev-login.ts): never the profile's real one. */
const localTokenPath = () => join(app.getPath("userData"), "session-token.local.bin");
const windowStatePath = () => join(app.getPath("userData"), "window-state.json");
// executor（plan 20260918）：配置的真相源是账号，不再有本机的 executor.json / executor-key.bin。
// 读的是本机 daemon 写下的缓存文件（$COFLUX_HOME 下，见 @coflux/executor 的 settings-cache.ts）；pi 自己的
// 工作目录常驻在 userData 下，与用户的 ~/.pi 严格隔离。
const executorAgentDir = () => join(app.getPath("userData"), "executor-pi");

function currentServerUrl(): string {
  return resolveServerUrl({
    argv: process.argv,
    env: process.env,
    fileServerUrl: readSettingsFile(settingsPath()).serverUrl,
    packaged: app.isPackaged,
  });
}

/** 「服务器地址…」：显示当前地址与改法；按需生成 settings.json 让用户直接编辑。 */
async function showServerInfo(serverUrl: string): Promise<void> {
  const path = settingsPath();
  const { response } = await dialog.showMessageBox({
    type: "info",
    message: "服务器地址",
    detail: `${serverUrl}\n\n改为自托管中心：编辑 ${path} 的 serverUrl（重启生效），或用 --server=wss://…/client、环境变量 COFLUX_SERVER_URL 启动。`,
    buttons: ["好", "打开设置文件"],
    defaultId: 0,
    cancelId: 0,
  });
  if (response !== 1) return;
  if (!existsSync(path)) {
    mkdirSync(join(path, ".."), { recursive: true });
    writeFileSync(path, `${JSON.stringify({ serverUrl }, null, 2)}\n`);
  }
  shell.showItemInFolder(path);
}

/** 两条 WebSocket 握手（中心 /client、loopback /device）的 Origin 改写；判定见 origin.ts。 */
function installOriginRewrite(): void {
  session.defaultSession.webRequest.onBeforeSendHeaders({ urls: ["<all_urls>"] }, (details, callback) => {
    const headers = rewriteHandshakeHeaders(
      { url: details.url, resourceType: details.resourceType, requestHeaders: details.requestHeaders },
      devRendererUrl,
    );
    callback(headers ? { requestHeaders: headers } : {});
  });
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on("second-instance", showMainWindow);

  let exitInFlight = false;
  app.on("before-quit", (event) => {
    // Executor teardown belongs to the *second*, committed pass only. The first pass still has to
    // ask the user, and they may cancel it; killing running jobs there would be unrecoverable.
    // This pass is also the common exit for the updater (`beforeInstall` sets `quitting` itself),
    // so it is the only place that covers quit-and-install. Running jobs must reach a definite
    // terminal state here: "the app closed, so the job stopped" is accepted, silence is not —
    // the CLI on the other end would poll forever.
    if (quitting || !daemonManager) {
      daemonManager?.dispose();
      executorHost?.stopRuns({ kind: "app-exit" });
      return;
    }
    event.preventDefault();
    if (exitInFlight) return;
    exitInFlight = true;
    void daemonManager.stopForExit("quit").then((confirmed) => {
      if (confirmed) { quitting = true; app.quit(); }
    }).catch((error) => {
      void dialog.showMessageBox({ type: "error", message: "未能退出 Coflux", detail: String(error), buttons: ["好"] });
    }).finally(() => { exitInFlight = false; });
  });

  app.on("activate", () => {
    // Dock 点击：窗口只是隐藏时恢复（close 只隐藏，不销毁）
    showMainWindow();
  });

  app.on("window-all-closed", () => {
    if (process.platform !== "darwin") app.quit();
  });

  void app.whenReady().then(async () => {
    log.info("启动", { version: app.getVersion(), packaged: app.isPackaged, electron: process.versions.electron, userData: app.getPath("userData") });
    if (instanceLabel) setDockBadgeLabel(instanceLabel);
    registerAppProtocol(RENDERER_ROOT);
    installOriginRewrite();

    // The renderer needs almost no browser permission: notifications go through the main process's
    // Notification, never the Web Notification API. Only full screen and clipboard read/write are
    // allowed, plus one exception: the microphone for dictation in terminals (plan
    // 20261110-desktop-dictation) — `media` is granted only for an audio-only request (no video)
    // from the app's own renderer. Everything else (camera, geolocation, ...) is refused. Built-in
    // browser guests live in their own partitions under browser-host.ts's handlers, untouched here.
    // clipboard-read is required by the terminal's right-click 「粘贴」 (navigator.clipboard.readText());
    // without it nothing fails loudly, it silently does nothing. OSC 52 is not part of this: the
    // renderer's own handler consumes sequence 52, writes go through the main process's Electron
    // clipboard, and a query is never answered with a single byte.
    const allowedPermissions = new Set(["fullscreen", "clipboard-sanitized-write", "clipboard-read"]);
    const isOwnRenderer = (contents: WebContents | null, url: string | undefined) =>
      !!mainWindow && !mainWindow.isDestroyed() && (!contents || contents === mainWindow.webContents) && isTrustedRendererUrl(url, trusted);
    session.defaultSession.setPermissionRequestHandler((contents, permission, callback, details) => {
      if (permission === "media") {
        const types = (details as { mediaTypes?: string[] }).mediaTypes ?? [];
        const audioOnly = types.length > 0 && types.every((type) => type === "audio");
        callback(audioOnly && isOwnRenderer(contents, details.requestingUrl));
        return;
      }
      callback(allowedPermissions.has(permission));
    });
    session.defaultSession.setPermissionCheckHandler((contents, permission, requestingOrigin, details) => {
      if (permission === "media") return details.mediaType === "audio" && isOwnRenderer(contents, requestingOrigin);
      return allowedPermissions.has(permission);
    });

    const serverUrl = currentServerUrl();
    log.info("服务器地址", serverUrl);

    // 会话 token（plan 106）：safeStorage 加密落 userData/session-token.bin；失败态归一为未登录（见 token-store.ts）。
    // A dev build pointed at a local server signs in by itself and keeps that session in a token
    // file of its own (see dev-login.ts); everything else uses the profile's one session token.
    const devLoginTarget = devLoginPlan({ packaged: app.isPackaged, serverUrl, env: process.env });
    const tokenStore = createTokenStore({
      filePath: devLoginTarget ? localTokenPath() : tokenPath(),
      codec: safeStorage,
      onError: (stage, error) => log.warn(`会话 token ${stage} 失败，按未登录处理`, error),
    });
    if (!safeStorage.isEncryptionAvailable()) log.warn("safeStorage 加密不可用：会话 token 不落盘，每次启动需重新登录");
    if (devLoginTarget) {
      const token = await devLogin(devLoginTarget, (url, init) => fetch(url, init), (reason) => log.warn(`dev sign-in to the local server failed: ${reason}`));
      if (token) {
        tokenStore.write(token);
        log.info(`dev sign-in to the local server as ${devLoginTarget.username}`);
      }
    }

    // Dictation (plan 20261110-desktop-dictation): the speech keys are fetched over a short control
    // connection of this process and never leave it; the renderer gets text and outcomes only.
    // The correction request goes through Chromium's network stack (system proxy included).
    const dictationCredentials = createDictationCredentials({ serverUrl, token: tokenStore.read, log: (message) => log.warn(message) });
    const dictation = createDictationHost({
      credentials: dictationCredentials,
      socket: (url, headers) => new WebSocket(url, { headers }) as unknown as SpeechSocket,
      fetch: (url, init) => net.fetch(url, init),
      send: (event) => sendToRenderer(IPC.dictationEvent, event),
      log: (message) => log.warn(message),
    });
    app.once("will-quit", () => dictation.cancelAll());

    // Auto-update: the generic provider reads latest-mac.yml from the R2 download mirror (dl.coflux.dev/desktop)；状态变化广播给渲染层，
    // 版本准入被拒的状态页据此显示「需要更新」。quitAndInstall 前把 quitting 置位，close 钩子才放行关窗。
    const updater = createUpdater({
      enabled: app.isPackaged,
      beforeInstall: async () => {
        if (exitInFlight) return false;
        exitInFlight = true;
        // 等正在接入的操作收敛，避免应用退出后才启动新的本机实例。
        if (localConnect) await localConnect;
        await daemonManager?.refresh();
        // Only a runtime action's failure gates the install. A failed account check says nothing
        // about whether the local runtime is safe to stop and replace, and it now sticks around
        // until the user leaves the settings section — gating on it would silently disable updates
        // for anyone who was offline once.
        const failure = daemonManager?.getState().error;
        if (failure && failure.action !== "connect") { exitInFlight = false; return false; }
        quitting = true;
        return true;
      },
      onInstallError: () => { quitting = false; exitInFlight = false; },
    });
    updater.onChange((state) => sendToRenderer(IPC.updateState, state));

    // 本机 daemon（plan 113）：内置三件在 Resources/daemon（dev 实例是仓库内 build/daemon，同 stage 脚本落位），
    // 找不到时通过状态提示。开发实例使用独立目录；打包实例尊重 COFLUX_HOME，便于隔离验收。
    // 应用直接启动托管内核，只有迁移旧安装时才处理 LaunchAgent。
    const daemonBundleDir = resolveDaemonBundleDir({ packaged: app.isPackaged, resourcesPath: process.resourcesPath, appPath: app.getAppPath() });
    const daemonBundle = locateDaemonBundle(daemonBundleDir);
    log.info("内置 daemon", daemonBundle ? { dir: daemonBundle.dir, version: daemonBundle.version } : { dir: daemonBundleDir, bundled: false });
    // 内置 coflux 插件（plan 115）：与三件同在资源目录下，经子进程环境 COFLUX_CLAUDE_PLUGIN_DIR 注入给
    // launcher（透传给 runtime），coflux 终端里的 claude 由 runtime 的 shell 集成翻成 --plugin-dir 自动带上；不带就什么都不注入。
    const claudePluginDir = locateClaudePluginDir(daemonBundleDir);
    log.info("内置 coflux 插件", claudePluginDir ? { dir: claudePluginDir } : { bundled: false });
    const localPaths = daemonHomePaths(app.isPackaged && !process.env.COFLUX_HOME ? homedir() : app.getPath("userData"), app.isPackaged ? process.env : { ...process.env, COFLUX_HOME: join(app.getPath("userData"), "runtime") });
    mkdirSync(localPaths.home, { recursive: true, mode: 0o700 });

    // executor（plan 116；配置改由账号持有见 plan 20260918）：作业表、runner、模型运行时与凭据
    // 全在主进程；渲染层只当 device 通道的信使，外加一个设置面。配置**读**自本机 daemon 写下的
    // 缓存文件（所以断网照常能发任务）、**写**经 HTTPS 直发中心，两条路都不经渲染层。
    // 构造点在这里而不是更早：缓存文件的位置要等 localPaths 把 $COFLUX_HOME 算出来。
    const executorConfig = createExecutorConfigStore({
      cachePath: join(localPaths.home, "executor-settings.json"),
      // 配置也会从别的设备改过来：daemon 把新版本落到本机，这里要走完整的「配置变了」一遍
      // （刷新作业表的准入、推给渲染层、重新向 daemon 报到），而不只是刷新 UI。
      onChange: () => executorHost?.configChanged(),
    });
    const executor = createExecutorHost({
      config: executorConfig,
      runtime: createExecutorRuntime({ agentDir: executorAgentDir(), log: (message) => log.info(message) }),
      writer: createExecutorSettingsWriter({ serverUrl, token: tokenStore.read }),
      sendToRenderer,
      log: (message) => log.info(message),
    });
    executorHost = executor;
    app.once("will-quit", () => executor.dispose());
    const accountKey = createHash("sha256").update(serverUrl).digest("hex").slice(0, 16);
    const localAccount = createDesktopAccount(localPaths.home, serverUrl, createTokenStore({
      filePath: join(app.getPath("userData"), `desktop-account-${accountKey}.bin`), codec: safeStorage,
      onError: (stage) => log.warn("本机账号安全存储失败", { stage }),
    }));
    const daemon = createDaemonManager({
      paths: localPaths,
      bundle: daemonBundle,
      claudePluginDir,
      clientServerUrl: serverUrl,
      hostname: hostname(),
      uid: process.getuid?.() ?? 0,
      platform: process.platform,
      appPath: resolve(process.execPath, "../../.."),
      confirmStop: async (reason, count) => {
        // `restart` 只在在跑的 supervisor 早于 ptyd（没有 leave）时才走到这里——普通更新不结束终端、不确认。
        const label = reason === "logout" ? "退出登录" : reason === "quit" ? "退出 Coflux" : reason === "restart" ? "重新启动本机终端" : reason === "migrate" ? "切换到 Coflux 应用管理" : reason === "update-ptyd" ? "更新本机终端组件" : "停止本机终端";
        const result = await dialog.showMessageBox({ type: "warning", message: `${label}？`,
          detail: count === null ? "切换会结束旧版本在这台 Mac 上的全部终端。项目文件不受影响。" : `这将结束本机 ${count} 个正在运行的终端及其中的程序。其他设备上的任务不受影响。`,
          buttons: ["取消", label], defaultId: 0, cancelId: 0,
        });
        return result.response === 1;
      },
      // Executor runs end exactly when the user confirms a local-runtime stop — quit, logout, and
      // the panel's stop / remove. A dismissed dialog, a restart, and a dropped device channel all
      // leave them running; `executorCancelReason` owns that whole decision.
      onStopOutcome: (reason, confirmed) => executorHost?.stopRuns({ kind: "runtime-stop", reason, confirmed }),
      commands: {
        exec: execCommand,
        openExternal: (url) => void shell.openExternal(url),
        showItemInFolder: (path) => shell.showItemInFolder(path),
      },
      log,
    });
    daemonManager = daemon;
    daemon.onChange((state) => sendToRenderer(IPC.daemonState, state));
    // Enrollment runs automatically on every `authOk`, reconnects included, so a failure here is
    // usually something the user never asked for — an app launch or a wake-up on a stalled network.
    // It therefore reports itself the way every other machine-level failure does, through the daemon
    // state (settings 「这台 Mac」 and the onboarding step with its retry), and never interrupts with
    // a modal. Recovery needs no retry loop of its own: the next reconnect calls this again, and a
    // successful attempt clears the recorded error.
    async function connectLocal(): Promise<void> {
      if (exitInFlight || quitting) return;
      if (localConnect) return localConnect;
      localConnect = (async () => {
        try {
          const verified = await daemon.verifyAccount(async () => {
            const token = tokenStore.read();
            if (!token) throw new Error("请先登录 Coflux");
            await localAccount.connect(token);
          });
          // A failed check must not reach the daemon start: the local runtime would come up for an
          // account this Mac has not been confirmed to belong to.
          if (!verified || exitInFlight || quitting) return;
          await daemon.enroll();
        } catch (error) {
          log.warn("本机接入失败", String(error));
        } finally { localConnect = null; }
      })();
      return localConnect;
    }
    // Logout clears account state only. The executor configuration is not app state any more — it
    // belongs to the account and lives at the centre — so there is nothing local to clear: signing
    // back in gets the same configuration back, on this machine or any other.
    // Running executor jobs do end here, through the confirmed `logout` stop (see `onStopOutcome`).
    async function logoutLocal(): Promise<boolean> {
      if (exitInFlight || quitting) return false;
      exitInFlight = true;
      try {
        if (localConnect) await localConnect;
        if (!await daemon.stopForExit("logout")) return false;
        nativeTransport?.setControl(false, true);
        dictation.cancelAll();
        dictationCredentials.clear();
        localAccount.logout(tokenStore.read());
        if (!tokenStore.clear()) throw new Error("无法清除本机登录凭据，请重试退出登录");
        // 本机已停止且 outbox 已持久化；断网不会阻止退出登录。
        void localAccount.drain().catch(() => log.info("退出登录的云端清理将在联网后重试"));
        return true;
      } catch (error) {
        await dialog.showMessageBox({ type: "error", message: "未能完成退出登录", detail: String(error), buttons: ["好"] });
        return false;
      } finally { exitInFlight = false; }
    }
    const closeClientBroker = startClientBroker(localPaths.home, serverUrl, () =>
      !exitInFlight && !quitting && localAccount.accountId() ? tokenStore.read() : "",
    );
    app.once("will-quit", closeClientBroker);
    const cleanupTimer = setInterval(() => {
      if (!localConnect && !exitInFlight && localAccount.hasPending()) void localAccount.drain().catch(() => undefined);
    }, 30000);
    cleanupTimer.unref();


    const tailcatEnabled = !!daemonBundle;
    const nativeTransport = tailcatEnabled ? new NativeTailcatTransport(join(daemonBundle!.dir, "coflux-transport"), serverUrl, tokenStore.read, (event) => sendToRenderer(IPC.tailcatEvent, event), app.getVersion()) : undefined;
    if(nativeTransport) registerTailcatIpc(nativeTransport, trusted);
    app.once("will-quit", () => nativeTransport?.setControl(false, true));

    // Browser sign-in (plan 20260923): loopback + PKCE + code exchange all stay in this process. The
    // token lands through the same store-and-reset path as the renderer's setSessionToken.
    const storeSessionToken = (token: string) => {
      if (token !== tokenStore.read()) {
        nativeTransport?.setControl(false, true);
        dictation.cancelAll();
        dictationCredentials.clear();
      }
      tokenStore.write(token);
    };
    const browserLogin = createBrowserLogin({
      serverUrl,
      hostname: hostname(),
      openExternal: (url) => void shell.openExternal(url),
      storeToken: storeSessionToken,
      focusApp: () => {
        showMainWindow();
        app.focus({ steal: true });
      },
      log: (message, detail) => log.warn(message, detail),
    });
    app.once("will-quit", () => browserLogin.dispose());

    registerIpc(
      {
        connectLocal,
        logoutLocal,
        bootstrap: () => ({ tailcat: tailcatEnabled, platform: process.platform, version: app.getVersion(), serverUrl, origin: DESKTOP_ORIGIN }),
        // Activate the window on click and hand the keyboard to the workbench page (a focused
        // built-in browser page would otherwise keep it, as in `sendCommand`), then route an inbox
        // notification to its exact notification and terminal IDs, or attention to its waiting
        // terminal in its workspace. The two kinds are told apart by `notificationId`, never `taskId`.
        notify: (notification) => {
          if (notification.notificationId && mainWindow?.isFocused() && mainWindow.isVisible() && !mainWindow.isMinimized()) return;
          showWorkspaceNotification(notification, (target) => {
            showMainWindow();
            if (!mainWindow || mainWindow.isDestroyed()) return;
            mainWindow.webContents.focus();
            if (target.notificationId) sendToRenderer(IPC.focusNotification, target);
            else sendToRenderer(IPC.focusWorkspace, { workspaceId: target.workspaceId, ...(target.taskId ? { taskId: target.taskId } : {}) });
          });
        },
        setBadge: setDockBadge,
        // 终端 OSC 52：文本已在渲染层解码并过门控，这里只负责落进系统剪贴板。
        writeClipboard: (text) => clipboard.writeText(text),
        // 侧栏账号菜单的「服务器地址…」（plan 110）：与原生菜单项走同一个对话框
        showServerInfo: () => void showServerInfo(serverUrl),
        checkForUpdates: updater.checkForUpdates,
        installUpdate: updater.installUpdate,
        getUpdateState: updater.getState,
        getSessionToken: tokenStore.read,
        setSessionToken: storeSessionToken,
        getLoginOptions: browserLogin.getOptions,
        startBrowserLogin: browserLogin.start,
        reopenBrowserLogin: browserLogin.reopen,
        cancelBrowserLogin: browserLogin.cancel,
        clearSessionToken: () => {
          nativeTransport?.setControl(false, true);
          dictation.cancelAll();
          dictationCredentials.clear();
          tokenStore.clear();
        },
        // 渲染层主动拉取（账号菜单挂载时）顺带触发一次含 launchctl 的全量刷新：用户驱动、低频
        getDaemonState: () => {
          void daemon.refresh();
          return daemon.getState();
        },
        daemonEnroll: () => void connectLocal(),
        daemonRestart: () => void daemon.restart(),
        daemonUpdatePtyd: () => void daemon.updatePtyd(),
        daemonStop: () => void daemon.stop(),
        daemonRemove: () => void daemon.remove(),
        daemonOpenFdaGuide: daemon.openFdaGuide,
        daemonDismissError: daemon.dismissError,
        getExecutorSettings: executor.getSettings,
        getExecutorCatalog: executor.getCatalog,
        saveExecutorSettings: executor.save,
        testExecutorConnection: executor.testConnection,
        executorInbound: executor.inbound,
        executorChannel: executor.setChannel,
        dictationStart: dictation.start,
        dictationAudio: dictation.audio,
        dictationFinish: dictation.finish,
        dictationCancel: dictation.cancel,
        // Asks TCC only while undecided; a denial is final until the user changes it in System Settings.
        microphoneAccess: async () => {
          if (process.platform !== "darwin") return "granted";
          const status = systemPreferences.getMediaAccessStatus("microphone");
          if (status === "granted") return "granted";
          if (status !== "not-determined") return "denied";
          return (await systemPreferences.askForMediaAccess("microphone")) ? "granted" : "denied";
        },
        openMicrophoneSettings: () => void shell.openExternal("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"),
        openSettings: () => sendCommand("open-settings"),
      },
      trusted,
    );

    // The browser tab's device tunnel (plan 20260924-remote-localhost-tunnel): one RPC lane per remote
    // device, owned by main on the same native transport, under an identity of this app run's own.
    // The renderer keeps sole say over the transport's online state; ⌘R's transport reset and every
    // central disconnect close these lanes like any other, and they reopen on demand with backoff.
    const tunnelClientInstanceId = `desktop-browser-${randomUUID()}`;
    let tunnelGeneration = 0;
    const loopbackTunnels = nativeTransport
      ? new LoopbackTunnels(
          {
            online: () => nativeTransport.isOnline(),
            open: async (daemonId, handlers) => {
              const opened = await nativeTransport.openOwned(
                { requestId: `browser-${randomUUID()}`, daemonId, clientInstanceId: tunnelClientInstanceId, generation: String(++tunnelGeneration), scope: DeviceScope.RPC },
                handlers,
              );
              return {
                channelId: opened.channelId,
                send: (frame) => nativeTransport.sendOwned(opened.handle, frame),
                close: () => nativeTransport.closeLane(opened.handle),
              };
            },
          },
          (message, detail) => log.warn(message, detail),
        )
      : null;
    app.once("will-quit", () => loopbackTunnels?.dispose());

    // Built-in browser tabs (plan 20260924-desktop-browser-tab): partitions, the webview gate, guest
    // plumbing, certificates, downloads, screenshots. Whether a workspace's `localhost` is this Mac is
    // decided here from the local daemon id — never from renderer state that is null on the first frame.
    const browserHost = createBrowserHost({
      userDataPath: app.getPath("userData"),
      downloadsPath: () => app.getPath("downloads"),
      localDaemonId: () => daemon.getState().daemonId ?? null,
      onLocalDaemonChange: (listener) => daemon.onChange(() => listener()),
      sendToRenderer,
      sendCommand,
      openExternal: openExternalIfHttp,
      log: (message, detail) => log.warn(message, detail),
      connectLoopback: loopbackTunnels ? (daemonId, port) => loopbackTunnels.connect(daemonId, port) : undefined,
      resolveSystemProxy: (url) => session.defaultSession.resolveProxy(url),
    });
    browserHost.registerIpc(trusted);
    app.once("will-quit", () => browserHost.dispose());

    // Changes view file menu (plan 20261001-changes-review-polish): reveal / open a local workspace file.
    registerWorkspaceFileIpc(trusted);

    // Remote screen tabs (plan 20260929-remote-desktop): main owns each session's two RPC lanes and
    // hands the page a MessagePort; the clipboard and the menu-accelerator switch live here too.
    const screenHost = createScreenHost({
      transport: nativeTransport
        ? {
            online: () => nativeTransport.isOnline(),
            open: async (request, handlers) => nativeTransport.openOwned(request, handlers),
            send: (channelId, frame) => nativeTransport.sendOwned(channelId, frame),
            close: (channelId) => nativeTransport.closeLane(channelId),
          }
        : null,
      window: () => {
        if (!mainWindow || mainWindow.isDestroyed()) return null;
        const window = mainWindow;
        return {
          postPort: (sessionId, port) => window.webContents.postMessage(IPC.screenPort, sessionId, [port]),
          setIgnoreMenuShortcuts: (ignore) => window.webContents.setIgnoreMenuShortcuts(ignore),
          setFullScreen: (on) => window.setFullScreen(on),
          isFullScreen: () => window.isFullScreen(),
        };
      },
      log: (message, detail) => log.warn(message, detail),
    });
    screenHost.registerIpc(trusted);
    app.once("will-quit", () => screenHost.dispose());

    // Another Mac's screen in macOS Screen Sharing (plan 20261229-locked-screen-sharing-unlock). It
    // belongs to the app, not to the page: ⌘R leaves its listeners alone, so Apple's app can reconnect.
    const screenSharing = loopbackTunnels
      ? createScreenSharingForward({
          connect: (daemonId, port) => loopbackTunnels.connect(daemonId, port),
          openUrl: (url) => shell.openExternal(url),
          log: (message, detail) => log.warn(message, detail),
        })
      : undefined;
    registerScreenSharingIpc(screenSharing, trusted);
    app.once("will-quit", () => screenSharing?.dispose());

    Menu.setApplicationMenu(
      buildAppMenu({
        sendCommand: (command) => {
          showMainWindow();
          sendCommand(command);
        },
        checkForUpdates: () => {
          showMainWindow();
          updater.checkForUpdates();
        },
        reload: () => {
          if (browserHost.reloadFocusedGuest()) return;
          if (mainWindow && !mainWindow.isDestroyed()) mainWindow.webContents.reload();
        },
      }),
    );

    // 渲染层被重建（⌘R / devtools 重载 / 渲染进程崩溃恢复）时，把跟着它一起消失的主进程状态归零。
    // 三件都必须幂等：首次 loadURL 也会触发同一个事件。理由与取舍见 renderer-reset.ts。
    const resetForRebuiltRenderer = createRendererResetListener(
      {
        closeTransport: () => nativeTransport?.close(),
        resetExecutorChannel: () => executor.setChannel("", 0),
        setBadge: setDockBadge,
        resetBrowserHost: browserHost.reset,
        resetScreenHost: screenHost.reset,
        resetDictation: dictation.cancelAll,
      },
      trusted,
    );

    mainWindow = createMainWindow({
      preloadPath: PRELOAD_PATH,
      url: devRendererUrl ?? APP_URL,
      trusted,
      isQuitting: () => quitting,
      windowStatePath: windowStatePath(),
      instanceLabel,
      onNavigated: resetForRebuiltRenderer,
      onStateError: (error) => log.warn("窗口位置写盘失败", error),
      webviewGate: browserHost.gateWebview,
      onWebviewAttached: browserHost.adoptGuest,
    });
    // Immersive mode follows the window: leaving full screen by any means (the OS's own gesture
    // included) ends it in the page.
    mainWindow.on("leave-full-screen", () => sendToRenderer(IPC.screenEvent, { kind: "fullscreen", on: false }));
    mainWindow.on("enter-full-screen", () => sendToRenderer(IPC.screenEvent, { kind: "fullscreen", on: true }));
    // Closing the window only hides it; a dictation must not keep running behind a hidden window.
    mainWindow.on("hide", () => dictation.cancelAll());
  });
}
