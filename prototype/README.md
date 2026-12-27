# UsageBar 设计原型

UsageBar 的网页版原型。新界面、配色和动效先在这里做出来、看过、定下来，再写进 Swift App。

它也能显示真数据：本地服务调用 `codexbar usage --format json`，把结果画成面板。

## 运行

```sh
node server.mjs              # http://localhost:4319
PORT=4320 node server.mjs    # 换端口
```

不需要安装依赖。看真数据需要装好 `codexbar`，也可以用 `CODEXBAR_BIN=` 指定它的路径。

## 演示模式

加上 `?demo=` 就用 `public/demo.js` 里的固定数据，不调用 `codexbar`，适合截设计图。

| 参数 | 取值 | 作用 |
|---|---|---|
| `demo` | `warn` / `calm` | 用演示数据。`warn` 是 Claude 快用完的状态 |
| `theme` | `dark` / `light` | 深色、浅色 |
| `scheme` | `theme` / `brand` | 主题色、品牌色 |
| `palette` | `mint` / `mist` / `lavender` / `cindy` | 主题色里的四套配色 |
| `select` | 服务 id，如 `codex` | 默认选中哪个服务 |
| `page` | `bill` | 直接打开今日账单 |
| `day` | 天数，如 `1` | 配合 `page=bill`，打开几天前的账单，`1` 是昨天 |
| `range` | `7` / `30` | 配合 `page=bill`，打开近 7 天或近 30 天的汇总账单 |
| `calendar` | `1` | 配合 `page=bill`，打开时展开月历 |
| `sound` | `off` | 关掉今日账单的音效 |
| `cost` | `before` | 花费卡片里去掉 Antigravity，对比修复前的样子 |
| `period` | `month` | 花费卡片默认显示近 30 天 |

`board.html` 是配色方案对比板。

## 今日账单

- **带声音看**：打开 `?demo=warn`，再点底部的「今日账单」。浏览器只在点击之后才允许出声，直接打开 `?page=bill` 只有画面。
- **下拉重新打印**：把小票往下拖，或在触控板上两指往下滑。
- **切换范围**：顶部切换今日、昨日、7 天、30 天；旁边的日历按钮可以选近 30 天里的一天。
- **⌘Y**：直接看昨日账单，再按一次回到今天。
- **汇总账单**：近 7 天和近 30 天都含今天。每个服务列出最贵的 3 个模型，其余合并成一行。点柱状图里的某一天，打开那天的账单。
- **模拟更新**：按 U 键模拟一次"每分钟重新统计"；演示模式下也会每分钟自动来一次。

## 文件

- `server.mjs`：本地服务，提供页面和 `/api/usage`。
- `public/index.html`：面板结构。
- `public/app.js`：数据、管子、详情、花费卡片、今日账单的渲染。
- `public/bill.js`：今日账单的打印、撕纸、下拉重打和合成音效（Web Audio）。
- `public/style.css`：全部样式，包括小票和它的动画。
- `public/demo.js`：演示数据。

## 和 App 保持一致

App 里的今日账单（`Sources/UsageBar/BillView.swift`、`ReceiptSound.swift`）照搬了 `bill.js` 的参数：

- 出纸每格 14 pt，各格之间的间隔。
- 下拉的阻尼曲线和 58 pt 的提示点。
- 每种声音的频率、时长和音量。

改了其中一边，另一边也要同步改。
