# UsageBar

macOS 菜单栏小工具：把各家 AI 订阅还剩多少额度画成一根根液体管子，并按 API 公开价估算这些 token 值多少钱。

- 支持 Claude、Codex、Grok、Antigravity，以及 CodexBar 支持的其他服务。
- 原生 SwiftUI，界面是中文。
- Claude 额度由 Claude Code 提供，Antigravity 由 `agy` 提供。其他额度和部分账单统计需要 [CodexBar](https://github.com/steipete/CodexBar)。

## 功能

### 额度管子

- 每个服务一根管子，液面高度是剩余额度。管子上的虚线表示：按时间均匀用的话，此刻应该还剩多少。
- **左右拖动整列即可排序**。按住百分比、柱子或服务名都可以，移过半列后旁边的柱子会让位。松手自动保存，刷新或重启后保留顺序。单击仍然切换选中的服务。
- 点一根管子，下面会显示它的每个额度窗口（5 小时、7 天……）：
  - 剩余百分比和什么时候重置。
  - 用得稳还是偏快，照这个速度什么时候会用完。
- 菜单栏显示选中服务的剩余百分比。额度偏低时变琥珀色，快用完时变红。

### 花费卡片

- 今天和近 30 天的估算花费，下面按服务分开列出。
- 这是 token 数量按 API 公开价算出来的估计，不是订阅的实际扣款。
- 没有公开价的服务（比如 Grok）标为「未计价」。

### 今日账单

在面板底部点「今日账单」，会打印出一张热敏小票，列出今天每个模型的 token 数、花费和占比。

- **看别的日子**：顶部切换「今日 / 昨日 / 7 天 / 30 天」；旁边的日历按钮可以选近 30 天里的任意一天，带圆点的是有用量的日子。
- **⌘Y**：面板开着时，在任何页面按都直接跳到昨日账单，再按一次回到今天。
- **汇总账单**：近 7 天和近 30 天都含今天，多一张每天花费的柱状图和日均花费。点柱子打开那天的账单。每个服务只列最贵的 3 个模型，其余合并成一行，鼠标停上去看明细。
- **打印**：纸从出纸口一格一格地出来，每行刚打出来时颜色淡，随后变深。占比条跟着填满，合计金额从 0 往上滚，打完后纸像被撕下一样抖一下。
- **实时**：页面开着时每分钟重新统计一次。有变化的金额会滚到新数字并闪一下，整张小票不重打。过去的日子显示「已结账」，不再每分钟重算；金额按当前的价格表估算，价格表更新后可能有小幅变化。
- **重新打印**：换一天会打印一张新的小票。也可以把小票往下拉（鼠标拖，或触控板两指往下滑），过了提示点松手，就会撕掉这张，重新统计后打印一张新的。
- **音效**：出纸、撕纸时有打印机的声音，全部由代码实时合成，没用录音素材。
  - 只在打印和下拉时响，每分钟的更新不出声。
  - 在 设置 › 通用 › 账单音效 可以关掉；系统设置里关了"播放用户界面音效"时也不响。
- 系统开了"减弱动态效果"时，不播放打印动画，直接显示整张小票。

### 设置

- **配色**：品牌色，或四套主题色。
- **面板材质**：系统毛玻璃；macOS 26 上还可以选 Liquid Glass。
- **订阅套餐**：可以手动填写各服务的套餐名，用来覆盖读到的套餐。
- **账单计价**：Gemini 4 Neon S 还没有公开价，默认暂按 Neon 的价格估算，账单底部会注明；价格表收录它之后自动改用它自己的价格。关掉则显示「未计价」。
- **通用**：开机自动启动、账单音效。

## 需要什么

- macOS 14 或更新。
- 查看 Claude 额度需要已登录订阅账号的 Claude Code，已在 2.1.357 上验证。建议在 CodexBar 中关闭 Claude，让 UsageBar 自动查询。
- 查看其他服务或统计 Claude、Codex 账单时，需要安装 [CodexBar](https://github.com/steipete/CodexBar) 并登录对应服务。CodexBar 开着时读它的数据快照；没开时，UsageBar 在后台启动 `codexbar serve` 来取数据。
- 可选：Antigravity 命令行工具 `agy`，Antigravity 的额度从这里取。
- 第一次启动时，macOS 会问"UsageBar 想访问其他 App 的数据"，点「允许」，UsageBar 才能读 CodexBar 的快照。

## 数据从哪来、会不会联网

- **额度**：
  - Claude 默认使用 Claude Code 当前登录的账号。每 10 秒检查本地用量文件，最近 5 分钟内有新数据就直接使用。超过 5 分钟时，通过 Claude Code 的实验性 `get_usage` 接口查询。选中 Claude 后，底部显示该账号的额度更新时间。
  - 点刷新或按 ⌘R 可立即查询。若正在运行的 CodexBar 也启用了 Claude，UsageBar 会暂停自动查询，仍然读取 Claude Code 本地数据并允许手动查询。
  - 查询失败时保留上次可用的额度，标明缓存时间。没有缓存时显示原因和重试按钮。Claude Code 没有安装且没有本地账号时，沿用 CodexBar 的 Claude 数据。
  - 查询由本机 Claude Code 在安全模式下完成，只发送初始化和额度查询指令，不发送对话，不保存会话。UsageBar 不提取登录令牌，不读取浏览器 Cookie。
  - Antigravity 由 `agy` 查询，其他服务使用 CodexBar。
- **花费**：全部读本机文件，不联网。
  - Claude、Codex：`codexbar cost`，读本地的会话日志。
  - Antigravity：只读方式打开 `~/.gemini/antigravity*/conversations/*.db`，不会改动 Antigravity 的任何文件。
- **价格表**：Antigravity 的价格来自 [LiteLLM](https://github.com/BerriAI/litellm) 的公开价格表，从 GitHub 下载。
  - 每 5 分钟最多检查一次是否有更新，今日账单开着时每分钟一次；没有更新时不重新下载。
  - 这是 UsageBar 自己发出的唯一一个网络请求，不带任何个人信息。
- **缓存**：在 `~/Library/Caches/UsageBar/`，删掉也没关系，会重新生成。

## 构建

需要 Swift 6 工具链（Xcode 16 或更新），用 SwiftPM 构建，没有 Xcode 工程。

```sh
swift build                          # 调试构建，用来快速检查能不能编译
swift test                           # 运行额度解析、进度提示和账单统计的回归测试
scripts/build-app.sh                 # 发布构建，产物是 build/UsageBar.app
scripts/build-app.sh --install       # 同上，并替换 /Applications/UsageBar.app
```

签名用钥匙串里找到的第一个 "Apple Development" 或 "Developer ID Application" 证书，可以用 `SIGN_ID=` 指定。找不到证书时用临时签名（ad-hoc），这样每次构建都会被 macOS 当成一个新 App，要重新允许一遍数据访问。

开发用的启动参数：

```sh
open /Applications/UsageBar.app --args --open                    # 启动后直接打开面板
open /Applications/UsageBar.app --args --open --bill             # 直接打开今日账单（--settings 打开设置）；--bill 后面可以跟 yesterday、7、30 或 2026-12-16
open /Applications/UsageBar.app --args --open --open-delay 16    # 等数据加载完再打开面板
.build/debug/UsageBar --print-bill                               # 在终端打印今日账单，不开界面；后面同样可以跟 yesterday、7、30 或日期
```

## 设计原型

`prototype/` 里是网页版设计原型，新的界面和动效都先在这里做，定了再写进 App。用法见 [prototype/README.md](prototype/README.md)。

## 第三方

见 [NOTICE](NOTICE)：

- 液体管子的动效移植自 [Cindy](https://github.com/makecindy/cindy)（Apache-2.0）。
- 服务图标来自 CodexBar（MIT）。
- 数字字体是 Barlow Condensed（OFL）。
- Antigravity 数据库的读取方式移植自 [T3 Code](https://github.com/pingdotgg/t3code)（MIT）。
- 价格数据来自 LiteLLM（MIT）。

## 许可证

[Apache-2.0](LICENSE)。用到的第三方代码、图标和字体各自的许可见 [NOTICE](NOTICE)。
