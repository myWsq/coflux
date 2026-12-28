# Desktop UI design guidelines

UI conventions for `apps/desktop/src/renderer`, the Electron desktop client's React renderer. Review these before changing UI. Keep new entries concise: one rule and its rationale.

## Hover hints: use `Tooltip`, not native `title`

Use `@astryxdesign/core/Tooltip` for icon buttons and elements requiring hover explanations. Its `display:contents` wrapper is layout-neutral. Native `title` attributes are **prohibited** for these uses.

Rationale: native titles have uncontrollable system styling, roughly one second of delay, no dark-theme support, and no visibility on touch devices. They conflict with the global Cursor-style tooltips standardized in July 2026.

Exception: `title` is temporarily allowed for truncated text to reveal its full contents, pending gradual migration.

## Tooltips on a `DropdownMenu` trigger: never `button.tooltip`

Render a sibling `Tooltip` **after** the menu, anchored to the trigger, and suppress it while the menu is open:

```tsx
const [open, setOpen] = useState(false);
const anchorRef = useRef<HTMLButtonElement | null>(null);
<>
  <DropdownMenu isMenuOpen={open} onOpenChange={setOpen} button={{ ref: anchorRef, /* no tooltip */ }}>…</DropdownMenu>
  <Tooltip anchorRef={anchorRef} isOpen={open ? false : undefined} content={…} />
</>
```

Symptom when `button.tooltip` is used instead: the tooltip stops appearing once the menu has been opened and closed, and only comes back after the pointer leaves and re-enters more than once.

Mechanism: an open `DropdownMenu` drops `button.tooltip`, so `Button` unmounts the tooltip's popover node while it is showing; removing a popover runs the hide algorithm without firing `toggle`, and the layer's open flag — which is only written back from `toggle` — stays stuck at true, swallowing later `show()` calls.

Two consequences worth knowing at the call site: `onOpenChange` fires **only** when `isMenuOpen` is also passed (otherwise the menu is uncontrolled and the callback is dead code), and the sibling `Tooltip` must come after the menu in document order, because its effect binds to `anchorRef.current` and the trigger's ref is only attached by then.

Delete this rule once astryx's `DropdownMenu` no longer contains `tooltip: isOpen ? undefined : button.tooltip` and `Button` no longer conditionally renders its tooltip node. Both conditions were re-checked at **0.6.0** and still hold (`src/DropdownMenu/DropdownMenu.tsx:488` and `:926`; `src/Button/Button.tsx:795`), so the workaround stays. Re-run that same two-part check against upstream source on the next astryx upgrade before touching any call site.

## Interactive elements over a window drag region

Anything clickable that sits inside or overlaps a `-webkit-app-region: drag` area must declare `no-drag` **and come later in document order than that drag element**. Order decides the outcome: Electron composes the regions in document order, taking a union for `drag` and a difference for `no-drag`, so a hole punched earlier is filled back in by a `drag` rectangle declared later. A control that loses this race receives no click and no `mouseenter` at all — it reads as dead, not as misstyled. See the header comment in `apps/desktop/src/renderer/components/workbench/drag-region.ts`.

`app-region` is also **inherited by DOM descendants**, even ones that paint outside the drag element's box. Astryx renders its layers (`DropdownMenu`, `Tooltip`, anything built on `useLayer`) inline at the trigger's position as native `[popover]` elements, so a menu opened from the tab strip `<header>` inherits `drag`: its items cannot be clicked and pressing on it drags the window. The trigger's own `no-drag` does not help, because the popover is the button's sibling, not its descendant. An unlayered rule in `apps/desktop/src/renderer/index.css`, `[style*="app-region: drag"] [popover] { -webkit-app-region: no-drag; }`, keeps every layer opened inside a drag region out of the drag area; do not remove it or move it into a cascade layer. Keep it scoped to drag regions: as a global `[popover]` rule (2.6.1–2.8.0) it also turned Astryx's always-open toast viewport, a popover along the window's bottom edge, into `no-drag`, and the tab strip stopped dragging the window. It covers only `[popover]` elements: a hand-rolled overlay that is not a popover (for example an absolutely positioned panel) rendered inside a drag element still inherits `drag` and needs its own `NO_DRAG_REGION_STYLE`.

## Browser tabs: never `display: none` a `<webview>` or any ancestor of one

Built-in browser tabs (`browser-view.tsx`) keep hidden pages alive with `visibility: hidden` at their last rectangle, and `<main>` is taken out of the flow and made invisible rather than `hidden` when no workspace is selected. Do not add `hidden`, `display: none` or a Suspense boundary above the browser layer, and never move or re-key a view: a `<webview>` under `display: none` risks a blank or detached guest, and one moved to another parent reloads its page (the user loses HMR state and logins in progress).

## Type scale: 13 / 12 / 11 px, nothing smaller

Give every piece of UI text one of three roles. **Body** — labels, names, messages, input text — is 13 px (`text-base`). **Secondary** — meta lines, captions, group headings, hints, timestamps, banners, shortcut hints inside rows — is 12 px (`text-sm`). **Badge** — counts, numbers inside pills, keycap glyphs, status chips — is 11 px (`text-xs`), and 11 px is for badges only. Nothing renders below 11 px: `text-2xs` is unregistered in `index.css` and astryx's `2xs`/`3xs`/`4xs` sizes are pinned to 11 px in `main.tsx`. Use the token utilities, never an arbitrary `text-[Npx]`. When a dense row does not fit, adjust line-height, truncation or spacing; do not step the text back down. Terminal content (xterm's font size) is not UI text and is excluded.

Rationale: 10–11 px had spread into ordinary reading text and was hard to read. One floor and three named roles keep the choice from being made site by site.

## Workspace activity: SVG dot matrices

Use `ActivityDots` for the five workspace activity states, matching assistant-ui DotMatrix's N×N SVG circles. Running: random flashes in a 4×4 matrix. Awaiting approval: slowly blinking 5×5 exclamation mark. Awaiting an answer: cycling 5×5 ellipsis. Turn complete: static 5×5 check mark. Stopped on an error: static 5×5 cross. The neutral state remains GitBranch. Do not use `LoaderCircle`, sweeping highlights, Unicode braille, or lucide status icons in this slot.

## Icons: lucide-react, with consistent semantics across clients

Use corresponding icon families for the same meaning on desktop and iOS. Map desktop lucide icons to the nearest iOS SF Symbols, such as `Folder` ↔ `folder`; `GitBranch` and `SquareTerminal` use the lucide shapes in the iOS asset catalog (`git-branch`, `square-terminal`). Before adding an icon, check existing imports in `sidebar.tsx` for a reusable choice.

## File and folder icons: the vendored Catppuccin set, nothing else

A file-type or folder icon — a row naming a file or folder of a repository, such as the changes tree and the diff header — comes from the vendored Catppuccin VS Code Icons set (`FileTypeIcon` / `FolderIcon` in `components/workbench/changes-file-icon.tsx`); every other icon, including actions about files (copy, reveal, open), stays lucide. The set lives in `assets/file-icons/`, produced by `scripts/vendor-file-icons.mjs` from a pinned release and committed; never fetch it at runtime or edit the generated files. Its colours are the `--vscode-ctp-*` variables in `index.css`, kept at low saturation so a file name's status colour stays the dominant signal; add a missing file or folder name to the local override table in `changes-file-icons.ts`, not to the generated mapping.

Rationale: lucide has no file-type vocabulary, and one set of icons per meaning keeps a glance at ts / rs / json consistent wherever files are listed.
