# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

UsageBar: a native SwiftUI macOS menu-bar app (macOS 14+, Swift 6 toolchain, SwiftPM, no Xcode project) that shows remaining AI quota (Claude, Codex, Grok, Antigravity, …) as liquid tubes in a Cindy-style panel, plus what the tokens would cost at API prices (cost card, 今日账单 receipt). UI text is Chinese. The user-facing overview is `README.md`; the prototype has its own `prototype/README.md`.

Where data comes from:
- Quota comes from Claude Code for Claude, `agy` for Antigravity and CodexBar for other services.
- Cost: local logs and databases. Claude and Codex through `codexbar cost`; Antigravity from its conversation databases.
- Prices for Antigravity: LiteLLM's public price table, from GitHub. This is the app's only network request of its own. It touches no account, so it is not a "fetcher" in the sense below.

## Commands

- `swift build`: debug build (fast compile check).
- `scripts/build-app.sh`: release build, assembled into `build/UsageBar.app`.
- `scripts/build-app.sh --install`: the same, then quits the running copy and replaces `/Applications/UsageBar.app`.
- `open /Applications/UsageBar.app --args --open`: launch with the panel open.
  - Add `--settings` or `--bill` to start on that page (for screenshots). `--bill` takes an optional bill: `yesterday`, `7`, `30` or a day like `2026-12-16`.
  - Add `--open-delay 16` to open only after the data has loaded.
- `.build/debug/UsageBar --print-bill [yesterday|7|30|2026-12-16]`: prints that bill (today's by default) and the cost card's 30-day figures, then exits. Use it to check the numbers without the UI.
- `cd prototype && PORT=4320 node server.mjs`: the HTML design prototype. Default port 4319. See `prototype/README.md`.
  - Query params: `?demo=warn|calm&theme=dark|light&scheme=theme|brand&palette=mint|mist|lavender|cindy&select=<id>`, plus `page=bill` (with `day=1` for yesterday, `range=7|30`, `calendar=1`), `sound=off`, `cost=before`, `period=month`.
  - `board.html` is the color-scheme comparison board.

Run `swift test` for the Claude quota, pace and bill regression tests. There is no linter.

### Build and signing

- `build-app.sh` signs with the first "Apple Development" / "Developer ID Application" identity it finds; override with `SIGN_ID=`.
- Ad-hoc signing makes every build a new app to macOS, which re-asks for the "想访问其他 App 的数据" permission. That permission is needed to read CodexBar's group container.
- The prompt can still reappear after a reinstall. Only the user may click it.

### Resources

- Resources are found via `AppResources` (Theme.swift), not `Bundle.module`, because `Bundle.module` does not search `Contents/Resources` of the assembled app.
- The app's bundle id is `local.usagebar`. Its UserDefaults keys:
  - `colorStyle`: the color scheme.
  - `panelMaterial`: `system` or `liquid`.
  - `selectedProvider`: the service picked in the panel, shown in the menu bar.
  - `providerOrder`: ordered service IDs saved when the user drops a tube. Independent of the selection and fetch order.
  - `planOverrides`: plans typed in 设置 › 订阅套餐, by service id. It is seeded with `antigravity = Ultra`.
  - `billSound`: 设置 › 账单音效. Missing means on.
  - `neonSAsNeon`: 设置 › 账单计价. Missing means on.
- Caches, all in `~/Library/Caches/UsageBar/`:
  - `serve-last.json`: the last serve-mode result.
  - `agy-last.json`: the last good `agy usage --json`.
  - `antigravity-ledger.json`: calls per Antigravity database. Delete it to force a full rescan.
  - `litellm-prices.json` and `litellm-prices.meta.json`: the price table and its ETag.
  - `claude-rate-limits.json`: Claude's quota, written by `~/.claude/statusline.sh` (not by the app). See "Claude: Claude Code's own numbers".

## Architecture

### Data: "never two fetchers"

Avoid redundant polling. `UsageStore.refresh` coordinates independent Claude Code and CodexBar work. Keep Claude and Antigravity disabled in CodexBar for direct queries through their own CLIs.

- **CodexBar.app running:** read its widget snapshot, `~/Library/Group Containers/*com.steipete.codexbar/widget-snapshot.json`. The Claude Code and Antigravity exceptions are described below.
  - File IO runs in `Task.detached`, because the permission prompt can block it.
  - A 10 s local timer watches the file's mtime and whether CodexBar launches or quits.
- **CodexBar.app not running:** run `codexbar serve` as a child process (`ServeRunner`, port 18431, 127.0.0.1) and ask it for one provider at a time.
  - The provider list comes from `codexbar config providers --json`. CodexBar 0.60 names the id field `provider`; older versions used `id`, so read both. When this list comes back empty, nothing is requested and every number freezes with no error shown.
  - Requests to serve are sequential. Skip Claude whenever Claude Code is the quota source.
  - Results are cached to `~/Library/Caches/UsageBar/serve-last.json`.
  - If CodexBar starts mid-run, serve is stopped and the snapshot takes over.

Both sources are parsed into the same model in `CodexBarParsing.swift`:
- `providers(fromCLI:)` for the CLI/serve JSON.
- `snapshot(from:)` for the snapshot.

The snapshot carries less than the CLI. It has no plan name, no Codex reset credits and no errors, and Antigravity's `usageRows` are matched to windows heuristically.

Claude can return `resetDescription` with an elapsed-time suffix and no `resetsAt`. Both paths fall back to the clock and time zone in that description. Resolve the date against the sample's `updatedAt` so reopening an expired cache cannot move a reset to a new day.

The CLI's `extraRateWindows` mean two different things:
- For Antigravity (when CodexBar still fetches it), they are the full set: they repeat `primary`/`secondary` and add titles. Only the extras are used.
- For Claude, they add windows on top of the slots (`Fable only`). The slots come first, then the extras.

The rule: if every slot reappears among the extras (same length, used % and reset), use only the extras. Otherwise use both.

The refresh interval is 5 minutes (`UsageStore.refreshInterval`).

### Antigravity: from `agy`, not CodexBar

CodexBar's Antigravity data flips between two shapes. Sometimes it returns the 4-window summary (Gemini and Claude/GPT, each with 5 hours and weekly). Other times it returns one identical row per model (14+ rows, no weekly windows), which overflowed the panel. `agy usage --json` always returns the summary. So:

- **Antigravity is switched off in CodexBar** (`codexbar config disable --provider antigravity`, the same switch as in its settings), and UsageBar asks `agy` itself. That keeps one fetcher in both modes.
  - `AgyCLI` looks for `agy` in `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`.
  - `CodexBarParsing.antigravity(fromAgy:)` turns `command.data.groups[].buckets[]` into windows.
- **Serve mode:** when `agy` is installed, Antigravity is never requested from serve, whatever its switch in CodexBar says. Serve only fetches what it is asked for.
- **Snapshot mode:** `agy` is asked only when the snapshot has no Antigravity entry. If someone switches Antigravity back on in CodexBar, CodexBar fetches it and `agy` is not called.
- `agy` is asked at most once per refresh interval unless the refresh is forced (⌘R). A failed query keeps the last good numbers.
- The last good response is cached to `~/Library/Caches/UsageBar/agy-last.json` and shown at launch.
- Antigravity is placed right after the last measured service.

### Claude: Claude Code's own numbers

Claude quota operates independently of both CodexBar modes. `UsageStore.publish` adds it next to Codex if missing, or replaces the Claude slot and retains local token costs. Keep the unmodified upstream list apart from the published providers so cost and plan updates cannot overwrite account data.

- `ClaudeCLI.swift` starts the local Claude CLI in safe mode, with tools, custom MCP and session persistence disabled. Two stream JSON control requests, `initialize` and experimental `get_usage` with `skip_behaviors`, share a 15 s deadline. Match request IDs and check login email. No prompts or raw response logs.
- `ClaudeLocalUsage.swift` reads the active account and its matching `cachedUsageUtilization` from `~/.claude.json`. It also checks `~/Library/Caches/UsageBar/claude-rate-limits.json`, written by the optional external `~/.claude/statusline.sh`. That file lacks an account ID, so only a newer sample with the same weekly reset can supplement the account's cache. The main windows use precise percentages when available. Deduplicate per-model weeks from `limits` and `model_scoped`.
- `ClaudeQuota.swift` tracks the last reading and attempt for this login. Recheck both file dates every 10 s. Once data is 5 minutes old, query unless the running CodexBar app already lists Claude. ⌘R forces a query, coalescing concurrent attempts. Keep the previous measurement time on failure and mark cached data in the UI. Clear the prior reading when the login changes and ignore late replies. With no CLI and no local account, retain CodexBar's existing behavior.
- `swift test` uses a local stub for control messages and never queries a live account. Verify a release by selecting Claude, pressing ⌘R and comparing the footer and windows against Claude Code, including after the next widget refresh.

### Plans

`Provider.plan` holds the reported plan and `planOverride` the typed one. Views show `displayPlan`, which is the typed plan if there is one, else the reported one.

Where each plan comes from:
- **Codex**: `openaiDashboard.accountPlan` in the CLI JSON, e.g. `Pro 5x`.
- **Grok**: `loginMethod`, e.g. `SuperGrok Plus`.
- **Claude**: CodexBar does not report it. `ProviderNames.claudePlan(account:)` reads the rate-limit tier from `~/.claude.json` (`default_claude_max_5x` → `Max 5x`). It is a local file read with no network, re-read on every refresh, and used in both data modes.
- **Antigravity**: no source has it. `agy usage --json` returns quotas only. The user types it in 设置 › 订阅套餐.

Under a tube, `ProviderNames.shortPlan` shortens the name (`SuperGrok Plus` → `SuperGrok+`).

### Token cost

- All figures are estimates at API list prices, not what subscriptions bill.
- Claude and Codex are CodexBar's: local session-log tokens priced by CodexBar.
  - `UsageStore.refreshCosts` runs `codexbar cost --provider both --format json --refresh` on every refresh (local logs only, about 5 s). Plain `codexbar cost` also hits Cursor's web API, which would be a second fetcher. Without `--refresh` it answers from a cached scan.
  - The rescanned figures replace the snapshot's `tokenUsage`, so the card and the bill agree.
- Antigravity is read from its own conversation databases (`AntigravityLedger.swift`, a port of T3 Code's reader). CodexBar has no Antigravity cost.
  - Files: `~/.gemini/antigravity*/conversations/*.db`, SQLite in WAL mode. They are opened `mode=ro`, else `immutable=1` (a closed conversation has no `-shm`). Nothing in Antigravity's folder is written.
  - Each file's calls are cached in `Caches/UsageBar/antigravity-ledger.json`, keyed by size and times of the db and its WAL. A full scan takes about 5 s; a rescan of changed files under 1 s.
  - Copies of one call (`gen_metadata`, `steps`, other files) are merged by request id. Unnamed models are named from other calls with the same model id, then T3's id table.
  - Priced with LiteLLM's table (`Prices.swift`): `PriceBook` downloads it from GitHub with an ETag at most every 5 minutes (every minute while the bill is open) and caches it in `Caches/UsageBar/litellm-prices.json`.
  - Variant suffixes (`-r`, `-xhigh`, `-tiered-high`, …) are priced as the base model. T3 Code does not strip `-r`, so it leaves `gemini-4-neon-r` unpriced.
  - `gemini-4-neon-s` has no public price. `PriceTable.standIn` prices it as Neon while `neonSAsNeon` is on, and the receipt says so. It stays its own line, and a listed price takes over by itself. Do not add `-s` to `baseModel`: that would merge the lines and hide the guess.
  - Orchestrator and worker models have no public price and are shown as 未计价.
- `UsageStore.costSummary` feeds `CostCard`.
- The card shows today's and the last 30 days' totals. Its share bar and legend are by 30-day cost.
- A service with tokens but no price (Grok) is shown as 未计价.
- The card's legend lists every service, two per row, with its 30-day cost.

### 今日账单 (BillView.swift, BillCalendar.swift, Bill.swift)

- A receipt of cost per model, opened from the footer button next to CodexBar. It shows today's bill first. Tabs switch to yesterday's, or to the last 7 or 30 days added up (both include today); the calendar picks any of the last 30 days.
- `BillBook` holds those 30 days from one scan, and `bill(for: BillScope)` makes any bill from it, so switching needs no new scan. It takes Claude's and Codex's lines from each day's `daily[].modelBreakdowns` in the `codexbar cost` report, and Antigravity's from the ledger.
  - 30 days is what `codexbar cost` reports by default and what the ledger keeps. `--days 90` took over 20 s, against 2 s.
  - The 30-day bill's total equals the cost card's. `--print-bill 30` prints both.
- A summary lists each service's three largest models and folds the rest into 其余 N 个模型 (`topModels`), without share bars. Listing every model made a month's receipt taller than the screen.
- While the page is on screen, `UsageStore.setBillVisible` rebuilds the bill every minute (`billInterval`) with fresh scans; closing the panel stops the timer. A past day is not recounted and says 已结账.
- ⌘Y (`toggleYesterday`, from StatusController's key monitor) opens yesterday's bill from any page, or goes back to today's.
- The calendar is drawn inside the panel, not as a popover, because a click in another window closes the panel. Esc closes it before the panel (`store.billCalendarOpen`).
- Design drafts: in the prototype, open `?demo=warn` and click 今日账单 (browsers only play sound after a click); U simulates a recount.
- Motion. The timings are the prototype's (`prototype/public/bill.js`); keep the two in step.
  - Printing, on opening (or when the first count lands), and again whenever another bill is chosen, even mid-print (a superseded `print()` must not clean up after the new one): the paper steps out 14 pt at a time (`Feed`), and each `Printed` line darkens when the paper reaches it. Lines time this themselves from the `PrintPlan` set once per print, so a step only moves the mask and the sheet's edge. Share bars fill and the total counts up as their lines print. At the end the paper jolts, as if torn.
  - Pull to reprint: drag the paper, or swipe down with two fingers (a local scroll-wheel monitor), past 58 pt. Letting go tears it off, recounts and prints again; short of that it springs back.
  - Recounts don't reprint. Changed amounts roll (`MoneyText`) and flash (`InkFlash`).
  - Reduce Motion skips the printing.
  - Keep printing cheap: the text (`Paper`) is `equatable`, so steps don't recompute it. The paper and its shadow are one `PaperSheet` shape under the text, not a shadow of the composited receipt. Share bars scale a mask over stripes drawn once. Don't add blurs to the lines.
  - The blank paper above the receipt (`PaperSheet` starts 160 pt higher) sits over the header, hidden by a mask. Masks don't stop clicks, so the sheet's hit area is limited with `contentShape(Rectangle())`. Without that, 返回 stops working.
- Sound (`ReceiptSound.swift`): synthesized with AVAudioEngine (motor buzz, a tick per step, a tear, a click at the pull mark), with no samples.
  - It plays only when `billSound` is on and the system's UI sound effects are on, and only when printing or pulling, never on recounts.
  - All audio work runs on the class's own serial queue, never on the main thread. Starting the audio hardware can take ~100 ms, and per-step calls on the main thread made the animation stutter.
  - A print's sound is rendered once, from the same step times as the animation (`printing(ticks:tearAt:)`), and played as one buffer. The animation's steps wait for those same instants (`Task.sleep(until:)`), so picture and sound stay together and no step touches audio.
  - `prepare()` warms the engine when the bill opens; the engine stops a few seconds after the last sound.

### Model (Model.swift)

- `QuotaWindow` holds used %, reset time and window length. From these it derives:
  - `remaining`.
  - `expected`: what an even spread would have used by now, which is the share of the window's time already gone. It is drawn as the dashed mark on the tube and the tick on the detail bar, and captioned 时间已过 N%.
  - `runsOutAt`.
  - `level`: ≤10 % error; ≤25 % or projected to run out, warn.
  - `pace`: the 稳 / 偏快 / … label.
- `Provider.binding` is what the tube and the menu-bar % show: the live window with the least remaining. Antigravity is the exception: it always shows Gemini's weekly window, and falls back to the general rule only when that window is missing.

### UI

- **StatusController (AppKit)**
  - Owns the status item: the selected service's template logo plus its remaining %, in amber or red when low.
  - Owns the borderless `NSPanel` over an `NSVisualEffectView`. The panel closes on an outside click or Esc; ⌘R refreshes; ⌘Y shows yesterday's bill.
  - A menu-bar app has no Edit menu, so the key monitor sends ⌘X/C/V/A/Z to the focused text field itself.
  - SwiftUI reports its content height (`store.contentHeight`), and the window resizes on the same curve and duration as `Motion.swap`, so the window edge and content move together.
  - `NSHostingView.sizingOptions = []` is deliberate. With the default, the hosting view resizes the window itself around its bottom edge, which made the top of the panel jump.
  - If a menu-bar manager (Ice, Bartender) hides the item off screen, the panel falls back to the main screen's top right.
- **PanelView**
  - Switches between the usage page, `SettingsView` and `BillView` (今日账单).
  - Footer: the update time on the left (the data source is in its tooltip), then 今日账单, CodexBar and 设置.
  - The outgoing page uses `removal: .identity`. Letting both fade at once stacks them and makes the panel jump; keep it that way.
  - The detail card's height is the tallest service's: every `DetailCard` is laid out hidden in a ZStack, and the selected one is overlaid on top. Switching services therefore never changes the panel height.
  - Under each tube are the logo, the name, the plan, and the reset countdown. The plan line is kept even when a service has no plan, so the countdowns stay level. `SkeletonCell` reserves the same height.
  - `SourceRow` tracks horizontal drags within the panel. It keeps the visible list stable during a gesture and commits once on drop. `ProviderOrder` retains slots of temporarily missing providers and appends new ones. Keep the pressed column under the pointer while its neighbors move to the preview slots.
  - In `WindowRow`, the pace tick is 12 pt tall on a 6 pt bar. The 10 pt gap below the bar leaves it room before the caption.
- **Tube.swift**: ported from Cindy (Apache-2.0): `TubeView`, `LiquidSurface`, `SloshProfile`, `GlassSheen`, `CountUpText`. The hover nudge is deliberately softened from Cindy's values (the user found it too strong).
- **ColorStyle.swift**: holds all liquid colors. The style is passed down via `@Environment(\.colorStyle)`. There are two schemes, chosen in settings:
  - 品牌色: per-service colors. A low tube keeps its color and gets an amber rim; ≤10 % turns red.
  - 主题色: four palettes. A low tube's liquid turns amber or red.
- **Theme.swift**:
  - `Palette`: Cindy's warm neutrals (never fixed grays) plus the warn and error colors.
  - `Motion`: animation curves.
  - `Typeface`: Barlow Condensed for numbers, registered at launch.
- **PanelMaterial.swift**: 设置 › 面板材质, saved under the `panelMaterial` UserDefaults key.
  - 系统毛玻璃: `NSVisualEffectView`.
  - Liquid Glass (macOS 26): `NSGlassEffectView`. StatusController swaps the window container via KVO on the key, and cards switch through `.panelCard`.
- **SettingsView**: uses Liquid Glass (`glassEffect`) on macOS 26 through the `glassCard` helper, with a material fallback before that.
  - 订阅套餐: one row per measured service. The reported plan is the placeholder. Text typed there overrides it, and clearing the field restores it.

### Third-party material

Attributions are listed in `NOTICE`:
- Cindy code: Apache-2.0.
- CodexBar provider SVG icons: MIT.
- Barlow font: OFL.
- T3 Code (pingdotgg/t3code, MIT): the Antigravity database reader and LiteLLM alias rules, ported in `AntigravityLedger.swift` and `Prices.swift`.
- LiteLLM's price table (MIT): downloaded at run time, not bundled.

Keep `NOTICE` current when porting more.

## Working with the owner

- Record every change in `CHANGELOG.md`, in Chinese, before finishing: under today's date (newest first), grouped as 新增 / 变更 / 修复, written as what the user will notice. Then commit it together with the change, locally on `main`, with a Chinese message. Push only when asked.
- Discuss the plan before writing code for new features.
- Show design changes in the web prototype or as screenshots first. Screenshots go in `design/`, which git ignores: the repo is public, and they show real usage. Never commit real spend, emails or home paths; the figures in `demo.js` are made up.
- Verify UI by launching the installed app and capturing only the panel window (`screencapture -l <windowid>`).
  - Any click outside the panel closes it, including the owner's own clicks while they keep working. If the panel keeps vanishing, stop relaunching their app and say what was not checked.
  - Use `--open-delay` so the panel opens with data loaded, and capture right away.
  - The receipt prints in about 1.2 s; burst-capture to catch frames mid-print.
- The app can't be clicked from scripts (no Accessibility permission). Interactions such as buttons and drags are tested in the prototype with ego-browser, or by the owner.
