# 中央技能库 + 原生接入(v1)— 设计 spec

日期:2026-11-23
状态:已评审,决策已定(2026-11-23)
取代:此前的 `skm` 执行层方案(未入库,已删除;见 §12)

## 1. 背景

### 1.1 用户要的是什么

> 所有的 skill 在 skills-manager 里下载的话,就会直接到 skills-manager 的目录统一进行管理,不再需要一个 agent 一个 skill 目录。

问题在**存储归属**,不在执行入口:技能只存一份,归 Skills Manager 管;各 coding harness 用自己的原生机制**引用**这份存储,而不是各自持有一个技能目录。

### 1.2 现状

2.x 的 `Library → Collection → Mount`:

- 技能本体在 canonical `~/.config/agents/skills/`(`AgentRegistry.canonicalGlobalSkillsDir`)。
- Mount 把 Collection 成员 symlink 进每个 agent 自己的 skills 目录(`ActivationService.mount`)。
- Project Binding 把 Collection 绑到项目,在项目的 agent 目录里建受管 link(`ProjectCollectionBindingRecord.destinationIDs`、`ManagedProjectLinkSnapshot`),执行前重新验证、可恢复。

来源是统一的,但**每个 agent 仍有一个被 Skills Manager 写入的技能目录**。canonical 本身还是若干 agent 的原生扫描目录:Amp 实测默认扫描 `~/.config/agents/skills`,看到整个 Library(§4.4)。

### 1.3 可行性(2026-11-23 测得)

对 10 个 harness 测过"能否持久地从外部目录加载技能、不复制"。能直接做到的有 5 个;agy 因账号资格无法实测而搁置,v1 实际只做其中 4 个:

| Harness | 版本 | 接入机制 | 证据 |
|---|---|---|---|
| Claude Code | 2.1.331 | 本地目录 marketplace,每个 Collection 一个插件,就地加载 | 实测 |
| Pi | 1.5.2 | 本地路径 package(`pi install <dir>`)或 settings `skills` 键 | 实测 |
| Amp | 0.0.1795420841-gc84765 | settings `amp.skills.path` | 实测 |
| OpenCode | 2.4.0 | `opencode.json(c)` 的 `skills` 数组 | 实测(Phase 0 第 5 项,2026-11-23) |
| agy(Antigravity CLI) | 1.4.3 | `skills.json` / `plugins.json` manifest | 仅文档 + 二进制内文档;账号资格检查未通过,模型从未跑起来 |

不在 v1:Codex(插件安装时复制并丢 symlink)、Droid 0.46(无外部目录机制,symlink 技能目录被跳过)、Cursor(hook 路线加载不可靠,本机 CLI 过旧)、Gemini CLI、Copilot CLI(按项目没有干净路线)。这些 harness 继续用现有 Mount。

## 2. 目标与非目标

**目标(v1)**

- 新下载的技能落在 Skills Manager 自有目录 `~/.skills-manager/library/skills/`,不再写进任何 agent 的技能目录。
- 每个 Collection 物化为 `~/.skills-manager/collections/<slug>/`,成员用 symlink 指向 library。
- 对 v1 的 4 个 harness(Claude Code、Pi、Amp、OpenCode),"把 Collection 启用到某 agent / 某项目"改为写该 harness 的原生配置,不再建 Mount link。
- 状态从 harness 配置文件读回,与意图比较,沿用现有绿 / 灰 / 黄三态。

**非目标**

- v1 以外的 harness:保持 Mount,不改。
- 导入别的工具装进 agent 目录的技能(如 `npx hyperframes skills update` 写入 `~/.claude/skills`)。
- 让 harness **只**看到已启用的 Collection。v1 是"追加",见 §4.4。
- 旁路观测、调用统计、`skm` CLI、`interface.json` 契约。
- TUI 改造(§9)。

## 3. 目录布局

```text
~/.skills-manager/
├── .claude-plugin/marketplace.json     # Claude Code:本目录即本地 marketplace
├── library/
│   └── skills/<name>/SKILL.md          # 技能本体
└── collections/
    └── <slug>/
        ├── skills/<name> -> ../../../library/skills/<name>
        ├── .claude-plugin/plugin.json  # Claude Code 插件
        └── package.json                # Pi package:{"pi":{"skills":["./skills"]}}
```

- **library 不登记为插件**(Phase 0 1e)。Claude Code 对就地加载的插件只要求 symlink 最终解析到 marketplace 根目录 `~/.skills-manager/` 之内。
- **library 条目最终必须落在 `~/.skills-manager/` 之内**(Phase 0 1h)。链式 symlink 可以,只要终点在根目录内;终点在外的成员被 Claude Code **静默丢弃,不报错**。现 canonical 中带脚本的 8 个技能有 7 个是指向别处的链接,迁入时必须把内容真正移进来(§5)。
- **健康检查自己做。** `claude plugin validate` 不跟随 symlink,查不出成员缺失。app 用 `claude plugin details <slug>@skills-manager` 列出的技能与预期成员比对,不一致即黄灯。
- **`<slug>` 创建后不可变。** 它同时是 Claude Code 的技能前缀(`<slug>:<skill>`)、`enabledPlugins` 的键(`<slug>@skills-manager`)、Pi 与 Amp 配置里的绝对路径。改名会让所有项目里的启用失效。显示名另存在 `CollectionRecord.name`,可随意改。
- **slug 生成规则:** 只允许 `[a-z0-9-]`,因为它要当插件名、技能前缀,还要放进 Amp 的冒号分隔路径。Collection 名常是中文,不能从 name 直接生成。默认 `sm-<CollectionRecord.id 前 8 位>`,创建时允许用户改成可读的形式(如 `sm-video`),校验唯一且合规后固定。统一的 `sm-` 前缀避免与别的 marketplace 的插件撞名。
- Claude Code 的 manifest 由 app 生成,带 `metadata.managed-by: skills-manager`;Pi 的 `package.json` 用 `"skillsManager": {"managed": true}`。
- 成员增减只改 `collections/<slug>/skills/` 下的 link,不改 manifest,不重装、不升版本;Claude Code、Pi、Amp 新会话均生效(Phase 0 1b、2b、2d)。
- 新增 Collection 只需在 `marketplace.json` 追加条目,不需要 `marketplace update`(Phase 0 1a)。
- 同一个 Collection 目录同时带 `.claude-plugin/plugin.json` 与 `package.json`,两边都正常加载(Phase 0 3)。

## 4. 各 harness 适配器

### 4.1 统一接口

每个适配器回答四件事:

| 操作 | 说明 |
|---|---|
| `prepare()` | 一次性准备:注册 marketplace(`claude plugin marketplace add ~/.skills-manager`)、确认 CLI 存在、生成 manifest |
| `enable(collection, scope)` | scope = 全局 或 某项目路径 |
| `disable(collection, scope)` | |
| `observe(scope) -> Set<slug>` | 从 harness 配置读回实际启用了哪些 Collection |

"磁盘是真相"在 v1 的 4 个 harness 上变为"**harness 配置文件是真相**"。`mountedAgentIDs` 与 Project Binding 的 `destinationIDs` 仍只记意图。

### 4.2 写入规则

| Harness | 全局写哪里 | 项目写哪里 | 读回 | 关键约束 |
|---|---|---|---|---|
| Claude Code | `~/.claude/settings.json` `enabledPlugins` `"<slug>@skills-manager": true`。**不调用 `claude plugin install`** | 项目 `.claude/settings.local.json` `enabledPlugins` 设 `true` 或 `false`(项目内关闭全局 Collection) | 只读各级 `enabledPlugins`,项目覆盖用户;不读 `installed_plugins.json`,`claude plugin list` 也看不到这种启用 | 技能名带前缀。用户级启用后,会话启动时 Claude Code 会自己往 `installed_plugins.json` 写一条 `user` 记录(cache 路径并不存在)。disable 必须**先**删 `enabledPlugins` 键,**再**跑 `claude plugin uninstall <slug>@skills-manager --scope user` 清记录:键还在时 uninstall 会自己改写 `~/.claude/settings.json`。uninstall 每次都往 `~/.claude.json` 的 `declinedPlugins` 追加 `<slug>@skills-manager`,该文件不归 app 管,但不影响再次启用(Task 0 G2)。项目级启用没有观察到 `local` 记录,`--scope local` 只在记录存在时才跑。`marketplace add` 会把 marketplace 写进用户 `settings.json` 的 `extraKnownMarketplaces`,首次启用预览要写明。Claude Code 按纯 JSON 读 settings:有注释或尾逗号时 `enabledPlugins` 不生效(`plugin details` 报 not found,2.1.331 实测),这种文件拒绝写入,给出手动条目 |
| Pi | `~/.pi/agent/settings.json` `packages` 追加字符串 `"<绝对路径>/collections/<slug>"`;不调用 `pi install` | 项目 `.pi/settings.json` `packages`:启用写同样的字符串;关闭全局 Collection 写 `{"source":"<同一绝对路径>","skills":[]}` | 读 `packages`,按解析后的真实路径匹配(Pi 自己容忍 symlink、`~`、末尾 `/` 的差异) | 用 `packages` 不用 `skills` 键:读回时 `source` 就是 Collection 路径。项目未被信任时项目配置被**静默忽略**(实测),状态显示"已配置但未生效"。Pi 用 `JSON.parse` 读配置:含注释或尾逗号的文件整份被忽略(Task 5 实测),这种文件拒绝写入,给出手动条目 |
| Amp | `~/.config/amp/settings.json` `amp.skills.path` 追加 `"<绝对路径>/collections/<slug>/skills"` | 项目 `.amp/settings.json` `amp.skills.path` | 读两处,项目有值则以项目为准 | 写到 `/skills` 一级(写 Collection 根也能扫到,但会带上无关目录);冒号分隔路径;**项目值整体替换全局值**,空字符串也会替换(用户路径全部失效),所以项目要写全量列表,全局变化时要重写每个已绑定项目;项目值等于全局值时才删键;用户与项目文件都按 JSONC 读(Task 6 实测) |
| OpenCode | `~/.config/opencode/opencode.json` 的 `skills` 数组追加 `"<绝对路径>/collections/<slug>/skills"`;只有 `opencode.jsonc` 时写它,不在旁边另建文件 | 项目 `opencode.json(c)` 的 `skills` 数组 | 取并集:全局两个文件、项目目录到根目录每一级的 `opencode.json(c)` 与 `.opencode/opencode.json(c)`、`OPENCODE_CONFIG` 指向的文件;兼容已弃用的 `{paths,urls}` 写法;按真实路径匹配 | 只写绝对路径(相对路径按 cwd 解析)。项目**只能加不能减**,v1 不提供"项目内关闭全局 Collection"(`permissions` deny 只按技能 ID 生效,技能仍被列出、仍可显式调用)。配置条目与原生目录同 ID 时配置条目**静默胜出**,与 Amp 相反。扫描递归。技能 ID 取目录名,不取 frontmatter `name`。整个文件格式错误时被丢弃,只在日志里警告。改动无需重启即生效。`opencode.json` 与 `opencode.jsonc` 同时存在时两个都读并合并;旧的 `config.json` 不读;`~/` 会展开;已弃用的 `{paths}` 写法与另一文件的数组写法可以并存,目标文件用 `{paths}` 时追加到 `skills.paths`(Task 7 实测)。**适配器只读写配置文件,不调用 `opencode` 命令**:不带 `--standalone` 的命令会启动后台服务并迁移用户数据库,连 `--version` 也会写用户的 `opencode.log` |
| agy | `~/.gemini/config/skills.json` `entries[].path` | 项目 `.agents/skills.json` | 读两处 | 用 `skills.json`(无前缀),不走 `plugins.json`;**绝不碰** `~/.gemini/config/config.json`(文档明令不可手改) |

所有配置写入:

- 只改自己的键,保留文件其余内容与格式;JSONC 用保留注释的解析器,不支持时拒写并提示,不降级为整文件重写。
- 写前备份到 `~/.skills-manager/backups/<时间戳>/`。
- 项目级文件可能已被 git 跟踪,而写进去的是本机绝对路径。走现有 Project Binding 预览:列出要写的文件、是否被跟踪,沿用 `GitExcludeService` 的排除策略。

### 4.3 与 Project Binding 的衔接

- `ProjectCollectionBindingRecord.destinationIDs` 中,v1 harness 的目标由"建 link"改为"写项目配置"。
- 复用现有流程:预览视为过期,执行前重新验证,每个退出路径显式且可恢复。
- 预览比对对象从"项目目录里的 link"换成"项目配置里的条目"。

### 4.4 硬限制:v1 是追加,不是隔离

每个 harness 照旧扫描自己的原生目录。Skills Manager 管不到的技能仍然可见,同名时:

- Amp:原生目录先于 `amp.skills.path`,同名 library 技能被**静默盖掉**(实测)。
- Pi:先发现者胜,发 `collision` 诊断。
- Claude Code:插件技能带前缀,与原生同名技能**并存两份**(Phase 0 1d)。
- 同一技能在两个已启用的 Collection 里:Pi 按真实路径去重;Claude Code 只出现一份,前缀随启用了哪些 Collection 变化(Phase 0 1c)。app 在一个技能属于多个 Collection 时给提示。

**切换动作。** Collection 对某 harness 改为原生启用时,该 harness 上同一批技能的旧 Mount link 怎么办,有取舍:

- 旧 link 所在目录常被多个 harness 共读。`~/.claude/skills` 同时被 Amp、OpenCode、Cursor 读(本机 `~/.cursor/skills` 的 link 也全指向它);`~/.agents/skills` 也是多家共用。
- 删 link:别的 harness 会少技能。不删:Claude Code 按真实路径去重,link 和 Collection 指向同一 library 目录时只加载裸名那份,带前缀的不出现(Task 9 gate,2.1.332 实测);只有同名但不同目录的技能才会出现两份。
- 因此切换不直接删。走现有的 Reader 影响预览(`GlobalMountReaderImpactPreview`),列出删掉后哪些 harness 会失去哪些技能,由用户确认。

**Claude Code 的 cache 副本:v1 不产生。**

- `claude plugin install` 会在 `~/.claude/plugins/cache/` 留一份冻结在安装时的副本。Amp 会扫这个目录,读到旧内容,而且同名时盖过 `amp.skills.path` 里的 library 版本;即使插件在 Claude Code 里已被关闭也照样读(Phase 0 4)。
- 只写 `enabledPlugins`、不安装,不产生 cache 副本,Amp 也看不到(Phase 0 1i)。所以 v1 **从不调用 `claude plugin install`**。
- 未验证:之后的 `claude plugin update` 或那条指向不存在路径的安装记录,是否会让 Claude Code 补建 cache。实现时观察,出现就清掉并在状态里报。
- `ClaudeCodeAdapter` 扫描 `~/.claude/plugins/cache` 时排除 `skills-manager` marketplace 的条目,防止万一出现的副本进入 Library。

**Amp 的全局开关。** `amp.skills.disableGlobalAgentsSkills` / `disableClaudeCodeSkills` 能关掉原生目录,但会改变用户现在看到的技能。前者会藏起 `~/.config/agents/skills`,也就是 canonical 和 Amp 的 Mount 目标,只能在 Amp 切到原生后才允许打开(Task 6 实测)。在 Amp 设置里给出开关并说明后果,不默认打开。

## 5. 下载与 library

- `InstallService` 的安装目标从 canonical 改为 `~/.skills-manager/library/skills/`。manifest(`ManagedSkillManifest`、内容指纹)随技能目录走,不变。
- canonical 中现有条目怎么处理,见 D1。library 在代码里的位置见 D4。
- library **不能**放在这些 harness 的任何原生扫描目录里,否则会被全量加载。据本次测试,`~/.skills-manager/` 不在其中:Amp 扫 `~/.config/agents/skills`、`~/.agents/skills`、`~/.claude/skills`;OpenCode、agy 扫 `.agents/skills` 等。

**原生启用的前提:成员全部在 library。**

- 现有 Collection 的成员都在 canonical,D1 又不自动迁移。按 §3,链出 marketplace 的成员会被 Claude Code 拒绝。
- 所以对 v1 harness 原生启用时,预览列出未迁入 library 的成员,提供"一并迁入"。不迁入则不能原生启用,该 harness 继续用 Mount。
- 迁入会改变 `path:` 形态的 `Skill.persistenceID`(它是解析后的实体路径)。迁入时同步改写所有 `CollectionRecord.memberSkillIDs`、`SkillRecord` 和星标(`SharedStarredState`)里的旧 ID。`github:` 形态的 ID 不受影响。

## 6. 数据模型变更

- SwiftData:`CollectionRecord` 新增 `slug: String`(唯一、创建时生成、不可变)。已有 Collection 迁移时按 §3 规则生成 `sm-<id 前 8 位>`。
- 新增设置:每个 v1 harness 的接入方式(原生 / Mount),默认原生;Amp 的两个全局开关的用户选择。
- 磁盘:`~/.skills-manager/library/`、`collections/`、`.claude-plugin/marketplace.json`、`backups/`。

## 7. 阶段

**Phase 0:补测(动代码前)**

第 1–4 项已于 2026-11-23 完成(Claude Code 2.1.331、Pi 1.5.2、Amp 0.0.1795420841-gc84765),结论已并入 §3、§4.2、§4.4,结果见 §7.1。第 5 项(OpenCode v2.4.0)也已完成。第 6 项(agy)因账号资格搁置到 Phase 2。

用 scratchpad fixture 实跑,每项记录 harness 版本:

1. Claude Code:
   - 往已注册的 marketplace 新增一个 Collection 插件。
   - 成员增减后新会话是否生效。
   - 同一技能在两个已启用 Collection 中的表现。
   - 与原生 `~/.claude/skills` 同名技能并存的表现。
   - `library` 不登记为插件时 symlink 是否仍被接受。
   - `.claude/settings.local.json` 是否认 `enabledPlugins`。
   - 只写项目级 `enabledPlugins`、不安装时是否生效。
   - 链式 symlink(library 条目本身是链接)是否放行。
2. Pi、Amp:成员增减后新会话是否生效。Pi 直接改 settings 写绝对路径(实测走的是 `pi install`)。
3. 同一个 Collection 目录同时当 Claude Code 插件和 Pi package(之前是分开的 fixture)。
4. Amp 会不会从 `~/.claude/plugins/cache/` 读到只对 Claude Code 启用的 Collection 的旧副本。
5. OpenCode:安装后跑完五项(外部目录、symlink、按项目、改内容即生效、命名)。
6. agy:**搁置**。用户账号没有 Antigravity 使用资格(2026-11-23 确认),无法实测;v1 不做 agy 适配器,§4.2 的 agy 行仅保留为文档调研记录。

OpenCode 已实跑通过(第 5 项),适配器并入 Phase 1。agy 不在 v1 范围内。

**7.1 Phase 0 结果(第 1–4 项)**

| 项 | 结论 |
|---|---|
| 1a 新增 Collection | 改 `marketplace.json` 即可安装或启用,不需 `marketplace update` |
| 1b 成员增减 | 只改 link,新会话生效 |
| 1c 同技能两个 Collection | 只出现一份,前缀随启用组合变化 |
| 1d 与原生同名 | 裸名与带前缀并存 |
| 1e library 不登记 | 可以;规则是 symlink 终点在 marketplace 根内 |
| 1f `settings.local.json` | 认 `enabledPlugins`。Phase 0 一次测试里出现过 `local` 安装记录,Task 0 复测(含交互式会话)均未出现,按"可能出现"处理 |
| 1g 只写项目级、不安装 | 就地加载,无 cache |
| 1h 终点在外的链式 symlink | **静默丢弃**;终点在内的链式 symlink 可以 |
| 1i 只写用户级、不安装 | 全局就地加载,无 cache,Amp 看不到;会话会写一条 `user` 安装记录 |
| 2a Pi 直接写绝对路径 / `~` | 可以,`packages` 与 `skills` 键都行 |
| 2b Pi 成员增减 | 只改 link 即生效 |
| 2c Pi 项目内关闭全局 Collection | 信任时生效,未信任静默忽略;路径按规范化匹配 |
| 2d Amp 成员增减 | 只改 link 即生效 |
| 3 同目录兼作插件与 package | 两边都正常 |
| 5 OpenCode | 外部目录、symlink、按项目(只加不减)、改内容与成员即生效(运行中也约 4 秒生效)均通过;同 ID 配置条目胜过原生目录;ID 取目录名;支持 JSONC |
| 4 Amp 读 Claude Code cache | 会,内容是安装时的旧版,插件关闭也照读;不安装则不发生 |

**Phase 1:Claude Code + Pi + Amp + OpenCode**

library 目录与下载落点、Collection 物化、四个适配器、状态读回、Project Binding 接入、从 Mount 切换。

**Phase 2:agy**

用户获得 Antigravity 使用资格后,先跑完 Phase 0 第 6 项再评估。

## 8. 测试

- 物化:成员增减只动 link;slug 不变;manifest 内容正确。
- 每个适配器:全局 / 项目 enable、disable、observe 往返;只改自己的键;JSONC 注释保留;备份生成。
- Amp:全局变化后已绑定项目的全量列表被重写。
- Pi:未信任项目显示"已配置但未生效"。
- 切换:改为原生启用后旧 Mount link 被撤,技能只出现一次。
- Project Binding:预览、执行前重验、各退出路径,沿用现有用例形态,目标换成配置条目。

## 9. 风险

- **harness 升级改机制。** 结论都绑定版本;适配器在 `prepare()` 记录版本,版本变化时提示复验。
- **配置文件被用户同时编辑。** 写前重读并比对,变化则重新预览。
- **项目配置入库带出本机路径。** 预览提示 + git exclude。
- **TUI 仍写 canonical。** `tui/src/services/InstallService.ts` 以 canonical 为库。v1 不改 TUI,TUI 安装的技能落在旧位置,在 app 中显示为"未迁入 library"。
- **Claude Code 技能名带前缀**,用户输入 `/技能名` 的习惯要变。

## 10. 决策(2026-11-23 已定)

| # | 问题 | 决定 | 理由 |
|---|---|---|---|
| D1 | canonical 现有 32 个条目与各 agent 目录里的 Mount link 怎么办 | **v1 不自动迁移。** 提供 Import 面板,由用户勾选要迁入的技能(2026-11-23 用户定)。别的工具拥有的技能只警告不拦,插件 cache 里的、散文件、重名的拦下:实体条目移动,链接条目先解析;迁入后对 v1 harness 改为原生启用,对其它 harness 的 Mount link 改指向 library | 用户原话只覆盖"在 skills-manager 里下载的";批量移动会同时影响 Amp 等现在直接读 canonical 的 agent |
| D2 | Collection 启用到 Claude Code 时,项目级写 `settings.json` 还是 `settings.local.json` | **Phase 0 验证后,local 认则用 local** | 避免把本机配置带入仓库 |
| D3 | Amp 是否默认打开 `disableGlobalAgentsSkills` | **不默认,给开关** | 会让用户现有可见技能消失 |
| D4 | library 在代码里的位置 | **作为第二个根与 canonical 并存。** `Skill` 记录所在根;`InstallService` 新装写 library;`ActivationService` 对非 v1 harness 的 Mount 从技能实际所在根建 link;Project Binding 同理 | 把 `canonicalGlobalSkillsDir`(38 处引用)直接改到 library,等于自动迁移,与 D1 冲突,还会让 Amp 等直接读 canonical 的 agent 立刻少技能 |

## 11. 注册表问题(后续单列)

- Amp 的 `globalSkillsDir` 与 canonical 都是 `~/.config/agents/skills`(实测)。
- Antigravity 的路径 `~/.gemini/antigravity/skills` 不存在;文档写的全局目录是 `~/.gemini/config/skills/`(仅文档依据)。

## 12. 与上一份 spec 的关系

此前未入库的 `skm` 方案(2026-11-21,已删除)的方向是统一**执行入口**(`skm` 转发、`interface.json` 契约、调用留痕)。用户澄清后,需求是统一**存储与加载**。该 spec 的决策 D1–D5(自研格式兼容、Claude Code 试点、Go、`skm` 命名、本机分发)随之搁置,不在 v1 实施。旁路观测(hook 记录技能加载与脚本调用)也不在 v1。
