# Codex Token Meter

macOS 本地菜单栏应用。单击柱状图和今日美元金额，查看桌面端当前本地会话的最近一轮、对应会话累计、今日、本月和全部记录。下方可按会话、项目路径、模型搜索全部历史。关闭「结束提示」后保留菜单栏统计。浮窗仅显示本轮与会话累计的用量和费用。费用统一显示美元。输入列按「普通输入+缓存」显示，如 7K+25K，缓存含命中与写入。悬停可查看精确用量。

## 快速安装

需要 macOS、Codex 本地会话记录以及提供 Swift 编译器的 Xcode 或 Command Line Tools。首次使用前请阅读下方的账号、存档和联网说明。这是独立开发的本地工具，费用仅供估算。

```sh
git clone https://github.com/daiyan888/codex-token-meter.git
cd codex-token-meter
./install.sh
```

安装后点击菜单栏的柱状图即可查看用量。更新时在项目目录运行 `git pull --ff-only`，再执行 `./install.sh`。

## 运行与配置

- 在项目目录运行 `./install.sh`，使用本机 Swift 编译并跑测试，安装到 `~/Applications/Codex Token Meter.app`，通过用户级 LaunchAgent 启动并随登录运行。无需管理员权限。已在 macOS 27.2、Swift 6.4.2 验证。
- `prices.json` 是首次运行的内置价格，重装保留已经保存的历史。rates 每项依次为普通输入、缓存命中、输出、缓存写入的美元单价，单位为百万 tokens。
- 退出后可用 `launchctl kickstart gui/$(id -u)/local.codex.tokenmeter` 重启。
- 卸载时执行下列命令，再把用户「应用程序」中的 Codex Token Meter 移到废纸篓。

```sh
launchctl bootout gui/$(id -u)/local.codex.tokenmeter
rm "$HOME/Library/LaunchAgents/local.codex.tokenmeter.plist"
```

## 多账号与历史

「统计账号」默认跟随 Codex 的本机登录账号。也可以临时查看某个账号或全部账号。重启应用、切换登录账号后恢复跟随。每个账号显示匿名短编号与最近一次用量日志中的套餐，实际计价仍依据每条记录当时的套餐、模型和速度。菜单栏显示所选范围的今日金额，悬停可确认范围。手动选中其他账号时，卡片显示该账号最近有用量的会话。多账号汇总仍跟随当前登录账号打开的页面。

只从 ~/.codex/auth.json 解码 tokens.account_id，和会话元数据的 creator_account_id 做相同的本机哈希后匹配。这个标识对应 Codex 账号或工作区，不区分同一工作区里的不同登录人。登录标识不可用时显示「未识别账号」，不会自动混入其他账号的用量。主会话、子代理和审查各自按创建账号统计，跨账号会话在各自视图只显示归属该账号的部分。全部账号按会话合并。若在已有线程内换账号且 Codex 不更新创建者记录，无法从创建标识判断逐条请求的实际付款账号。

应用首次运行会将现有用量保存在 ~/Library/Application Support/Codex Token Meter/usage-v1/，此后按线程更新。目录仅供当前 macOS 用户访问。每份快照记录账号哈希、线程与轮次标识、项目路径、日期、模型、套餐、用量和费用等，不保存登录凭据、会话标题和消息正文。仅保留最新完整累计，日志清理或归档后可查看已保存统计，恢复同一个日志不会重复累计。标题从 Codex 本机索引读取，索引丢失时显示项目名和会话编号后缀。已删除且从未采集过的用量无法补回。重装保留存档。若需彻底清除统计，先退出应用后移除上述目录，仍在本机的日志会在下次启动时重新导入。账号筛选仅用于分类，同一 macOS 用户可查看所有账号统计。

## 统计口径

只读 ~/.codex/sessions 下的 JSONL、~/.codex/session_index.jsonl 中的标题和 ~/.codex/.codex-global-state.sqlite 中的桌面路径与账号活动时间。每 0.5 秒检查一次 Codex 保存的本地会话路径，切换后立即刷新。优先匹配当前账号的工作区路径。多个窗口共用最后保存的路径。尚未识别路径时按最新用量或完成记录显示，离开本地会话页后保留上次选择。每次启动重建内存统计，每 3 秒扫描文件变化，追加只读新增完整行。仅公开价格与政策检查访问网络，不上传会话、日志或账户数据。其他电脑和未写入日志的用量不在统计范围内。项目按会话启动目录区分，worktree 分开统计。

每份日志对 total_token_usage 做差，以事件的本地日期归集。输入包含缓存，输出包含推理，不额外累加。子代理和审查按 session_id、root_turn_id 归集。主会话写入 task_complete 后显示常驻浮窗，浮窗和菜单栏的会话卡片跟随当前本地会话，暂无本地用量时显示零值。后台会话仍计入所属账号与全部账号总数，完成时不弹窗。新一轮首次写入用量后即原位切换，每 3 秒检查一次，不排队。鼠标移入浮窗时，左上角会浮现圆形 ×，移出时隐藏。点击 × 可收起浮窗，下次当前会话完成一轮时再显示，启动时不补发历史通知。迟到的子代理用量会更新面板，不重复提示。中断轮的已记录用量进入累计。浮窗不进入系统通知中心。

## 费用口径

在菜单栏面板顶部切换「API 原价」与「套餐等价 ≈」，选择保存在用户偏好中。默认按 API 美元单价显示。切换立即作用于菜单栏、浮窗、本轮、会话累计、日期汇总与分类明细，不改变原始 Token 和价格表。价格页始终展示 API 单价。

套餐等价是按同一预算能获得的用量作比较。根据 [发布公告](https://openai.com/index/introducing-gpt-6-3-astra/) 和 [官方帮助](https://help.openai.com/en/articles/20001275-chatgpt-work-and-codex)，符合条件的 GPT-6.3 Astra 标准速度套餐用量约为 6.2 Astra 的三倍。对入选的增量按 API 原价的三分之一折算，其余保留 API 原价。这只是等价估算，不能推断实际扣款、购买额度消耗或套餐剩余百分比。

从官方 RSS 发布时间 2026-12-11 19:00 UTC 起，逐次检查用量事件。要求明确记录 Standard 或 default、Codex 的 Plus/Pro（含 promax）或 Business（含 team）套餐标记、存在未耗尽的用量窗口且无已触顶信号。为避免误算购买额度，要求日志明确显示没有额外 Credits 且非无限额度。持有 Credits 但未使用时也可能保守地保留原价。旧日志缺少速度或套餐记录、其他模型和非标准速度均不参与折算。子代理各自判断。

## 价格与速度

所有会话共享上次成功检查时间。全天收到新的主对话轮次（composer）时，距上次检查满 30 分钟就立即请求，未满则使用缓存。不会因连续聊天重置间隔，也不会在无人聊天时每半小时发请求。以本机时区为准，09:00 至次日 00:00 前另有两小时定时检查，夜间暂停定时检查和自动重试，早上 09:00 补查到期任务。手动检查全天可用。检查来源包括  [OpenAI API 定价](https://developers.openai.com/api/docs/pricing) 与 [Codex 价格说明](https://learn.chatgpt.com/docs/pricing)。同步检查 [OpenAI 官方新闻 RSS](https://openai.com/news/rss.xml) 的最近 GPT 发布链接、GPT-6.3 Astra 公告及帮助中心额度段落。首次读取建立基线，后续发现新增链接或相关段落变化时在价格页和独立通知中提醒，原文变化不自动改写折算公式。未成功读取的来源保留旧值。启动和唤醒遵循同一时间窗口，失败时沿用本地价格，一小时后在白天重试。「价格」页支持立即检查。发现新价格或优惠变化时弹出独立通知，点击「查看价格」打开详情或点击「关闭」收起。没有新变化时不重复弹窗。用量浮窗和调价通知都能按住文字或空白区域拖动。菜单栏金额和价格标签上的圆点表示有未读变动，打开可查看新增费率、涨跌或优惠说明，点击「标为已读」清除圆点。首次同步也提示内置表外的价格。优惠匹配基于官方页面英文段落，只做提醒，不自动套用账号折扣。

只读取官方短上下文表中有四项明确美元价格的 GPT 模型，按 30 分钟缓存写入计算。未出现的价格保留上次记录。页面解析失败不覆盖本地版本。每个版本按生效时间计价，通常采用首次检测时间，不推测历史调价日期。已识别的 GPT-6.2 Astra 和 Sol Ultrafast 优惠按官方公告在太平洋时间 2027 年 3 月 1 日零点切换，前提是最近的公告仍匹配、费率仍是三倍。其他未来日期的公告需要按实际价格表更新。首次检查之前的记录仅按内置表估算。金额不包含长上下文、区域加价、工具费及订阅差异。星号表示部分用量无价，全部无价时显示「未计价」。

速度优先取用量事件和轮次上下文，再按线程与轮次 ID 匹配本机 ~/.codex/logs_2.sqlite 的 feedback_tags 记录。default 对应 Standard，priority 对应 Fast，另支持 Ultrafast 和 Batch。缺少速度记录时按 Standard 估算，菜单面板显示这部分用量。已知非标准档位单列在「模型」中。无法匹配价格的显式模式不计价。

价格历史与速度索引位于 ~/Library/Application Support/Codex Token Meter/，分别为 prices-history.json 与 turn-speeds.json。索引仅保留线程和轮次 ID 对应的速度，避免日志轮转后丢失。重装保留这些文件。删除历史会导致以前记录失去价格时间依据。

## 检查

```sh
swiftc -O Meter.swift Accounts.swift Pricing.swift Allowance.swift Tiers.swift PricingTests.swift Tests.swift -o /tmp/codex-meter-tests
/tmp/codex-meter-tests --local
"$HOME/Applications/Codex Token Meter.app/Contents/MacOS/TokenMeter" --smoke-test
```

前者使用临时样本验证增量统计并只读核对本机日志，后者显示测试窗口并在 8.5 秒后模拟点击关闭，检查常驻、跨轮切换和用量同步。
