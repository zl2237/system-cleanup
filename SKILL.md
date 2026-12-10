---
name: "system-cleanup"
description: "Windows 系统深度清理与磁盘整理工具集：失效环境变量扫描清理、已卸载软件残留清除、全盘垃圾文件(临时/日志/缓存)清理、开发者缓存专项(npm/Maven/Gradle/Conda等)、系统维护项(WinSxS/还原点/保留存储/休眠)与应用缓存报告、大文件定位、磁盘功能规划与文件迁移。当用户提到 C盘满了/C盘瘦身/清理垃圾/环境变量太多/卸载残留/磁盘整理/分区规划/开发缓存/依赖占空间/大文件 时调用。"
---

# Windows 系统清理与磁盘整理

## 核心交互流程（唯一主线）

```
体检 → 扫描 → 报告 → 用户确认 → 执行 → 验收
```

1. **体检**：用户只说"C 盘满了"时，先跑 `disk-inventory.ps1 -Drives C:`，把可见占用、未归因占用和大文件摆出来，再让用户选做什么
2. **选范围**：按下方菜单确认做哪几项（可多选）
3. **扫描**：只跑只读脚本，不删任何东西
4. **报告**：每项给出大小、文件数、安全等级、权限状态、能否再生；拿不准的单列为 B 档
5. **确认**：用户逐项或批量确认后，才把动作写进 PlanFile(JSON)
6. **执行**：`clean-executor.ps1` / `migrate-runner.ps1` 读取 PlanFile 执行，自动 UAC、备份、写日志
7. **验收**：引用 `clean-result-*.json` 汇报基线、实际释放、复扫差异与遗留项

**硬规则**：扫描脚本只读；没有 PlanFile 不执行任何删除；不确定的项目默认保留；`hiberfil.sys`/`pagefile.sys`/`Windows.old` 默认只报告（用户明确选择 `disableHibernate` 时才由执行器处理休眠文件）。

## 第 0 步：确定范围

用 AskUserQuestion 询问（或从用户消息明确得知），选项：

1. **全部**
2. **模块1 环境变量**：PATH 死条目、失效变量
3. **模块2 卸载残留**：已卸载软件的孤儿目录
4. **模块3 垃圾清理**：临时文件/日志/缓存/开发者缓存，可选大文件定位
5. **模块4 磁盘规划**：盘点、分工方案、迁移
6. **C盘告急急救包**：`disk-inventory -Drives C:` + `largefile-scan`，先出占用总账再决定清哪块
7. **系统维护项**：WinSxS、系统还原点、Windows 保留存储、休眠文件（只读扫描，按需清理）
8. **应用缓存报告**：微信/QQ/钉钉/飞书/Teams/OneDrive/Steam 等占用（仅报告，不自动删）

## 通用安全规则

- **扫描只读**：`*-scan.ps1` 与 `disk-inventory` 不删除、不改设置；清理只走 PlanFile
- **先记基线**：`clean-executor` 自动记录 C 盘清理前后剩余，并写 `clean-result-<时间>.json`，收尾必须引用
- **权限要识别**：报告中出现「受限·需管理员」或「部分无权限」时不能当成 0 GB，说明缺项并建议用管理员 PowerShell 重扫
- **报告可放其他盘**：C 盘告急时用 `-OutDir D:\cleanup-report-<日期>`
- **注册表先备份**：环境变量类动作前自动 `reg export` 到输出目录，双击 `.reg` 可还原
- **系统文件只报告**：`hiberfil.sys` / `pagefile.sys` / `Windows.old` 只报大小并给指引；`disableHibernate` 必须用户明确确认
- **占用即跳过**：文件被占用时跳过并记日志，建议重启后再试，不强杀进程
- **脚本运行方式**：`powershell -NoProfile -ExecutionPolicy Bypass -File <path>`；需要管理员时会自动 UAC
- **编码约定**：JSON 为无 BOM UTF-8，PowerShell 5.1 读取用 `Get-Content -Raw -Encoding UTF8`；`.ps1` 必须 UTF-8 带 BOM

输出目录默认 `$env:USERPROFILE\Desktop\cleanup-report-<日期>\`，所有报告、备份、日志集中存放。

## 模块 1：失效环境变量

```
扫描: scripts/env-scan.ps1 -OutDir <输出目录>
清理: scripts/clean-executor.ps1 -PlanFile <输出目录>\env-plan.json
```

1. 扫描出三类结果：PATH 死条目（路径不存在）、失效变量（值指向不存在的路径，如 `*_HOME`）、空值变量
2. 报告标注来源（用户/系统）与影响，**逐项让用户确认**
3. 写入 `env-plan.json`（`removeEnv` / `removePathEntry`）后执行，自动先导出 `.reg` 备份
4. 提醒：已打开的终端/IDE 需重开才生效

## 模块 2：已卸载软件残留

```
扫描: scripts/orphan-scan.ps1 -OutDir <输出目录>
清理: scripts/clean-executor.ps1 -PlanFile <输出目录>\orphan-plan.json
```

1. 扫描导出已安装软件清单 + 残留高发区（LocalAppData/Roaming/ProgramData/ProgramFiles×2/用户根目录/各盘根目录）一级目录大小
2. **AI 交叉比对**：孤儿目录 = 高发区存在、但对应不上任何已安装软件的目录。必须区分：
   - 仍在使用的数据目录（JetBrains、Code、npm 等）→ 保留
   - 系统目录（Microsoft、Packages、Common Files）→ 保留
   - 结合名称、大小、最后修改时间判断
3. 报告分两档：**A 档（基本确定可删）** 与 **B 档（拿不准，逐项问用户）**
4. 确认后写 `orphan-plan.json` 执行；注册表仍指向旧位置的软件，提醒用户在"设置→应用"正式卸载

## 模块 3：垃圾文件清理

```
扫描: scripts/junk-scan.ps1 -OutDir <输出目录>
可选: scripts/dev-cache-scan.ps1 -OutDir <输出目录>            # npm/Maven/Gradle/Conda/Docker 等
可选: scripts/system-maintenance-scan.ps1 -OutDir <输出目录>    # WinSxS/还原点/保留存储/休眠/Windows.old
可选: scripts/app-cache-scan.ps1 -OutDir <输出目录>             # 社交/网盘/游戏缓存(仅报告)
可选: scripts/largefile-scan.ps1 -Drives C: -MinGB 1           # 大文件 Top-N
清理: scripts/clean-executor.ps1 -PlanFile <输出目录>\junk-plan.json
```

1. **白名单扫描**：Windows/用户/其他用户 Temp、更新缓存、回收站、缩略图缓存、DirectX/NVIDIA 着色器、WER、崩溃转储、Prefetch、CBS 日志、浏览器 Cache/Service Worker/GPUCache/Media Cache、VS Code/Discord/Slack 缓存；`C:\Windows\Installer` 仅报告
2. **安全等级**：可安全删除 / 清空前确认（回收站）/ 谨慎（Prefetch、CBS）/ 仅报告（Installer）；同时看权限状态
3. **更新缓存常被占用**：写计划时给该动作加 `"stopServices": ["wuauserv","bits","dosvc"]`，执行器会暂停并在清理后恢复
4. 清理后重跑 `junk-scan` 对比差值，并核对 `clean-result-*.json`；差值偏小多半是文件仍被进程占用（浏览器、Temp 最常见），目录已清空但空间要等进程退出/重启才归还
5. 建议用户后续开启 Windows「存储感知」

### 开发者缓存分级（dev-cache-scan）

- **safe**：Go 构建/NuGet 下载/electron/node-gyp——删后自动重建，可并入 junk-plan
- **redownload**：npm/pnpm/yarn/pip/uv/Gradle/NuGet 全局包/Go 模块/Cargo/HuggingFace/PyTorch——可删，但首次使用会重新联网下载，展示时必须说明
- **confirm**：Maven 本地仓库、Conda 包缓存——优先给官方命令（如 `conda clean --all`），用户坚持才处理
- **report**：Docker/WSL 的 `ext4.vhdx`——只报大小，给 Docker Desktop / `wsl --export/--import` 指引，绝不写进清理计划

### 系统维护项（system-maintenance-scan，只读）

扫描内容：WinSxS 实际/可回收大小、系统还原点占用与卷影副本列表、Windows 保留存储状态、`hiberfil.sys`/`pagefile.sys`/`swapfile.sys`/`Windows.old` 大小、虚拟内存设置。DISM 相关项需管理员；DISM 分析默认 5 分钟超时，超时用 `-SkipWinSxS` 跳过或手动运行 `dism /Online /Cleanup-Image /AnalyzeComponentStore`。

用户确认后可写入 PlanFile 的动作：

| 动作 | 效果 | 必须说明 |
|---|---|---|
| `{"type":"dismCleanup"}` | DISM StartComponentCleanup 清理 WinSxS | 耗时长；`"resetBase": true` 后无法卸载已安装更新 |
| `{"type":"deleteShadowCopies","all":true}` | 删除全部还原点/卷影副本 | 之后无法用系统还原回退；`"deleteOldest": N` 只删最旧 N 个 |
| `{"type":"disableReservedStorage"}` | 关闭 Windows 保留存储 | 可能影响更新空间预留，按需选择 |
| `{"type":"disableHibernate"}` | `powercfg /h off`，删除 hiberfil.sys | 释放约等于内存容量，但会关闭休眠/快速启动 |

`pagefile.sys` 迁移、`Windows.old` 删除只给指引（系统属性→虚拟内存；存储感知/磁盘清理→以前的 Windows 安装），脚本不自动做。

### 应用缓存（app-cache-scan，仅报告）

扫描微信（旧版/4.x）、企业微信、QQ、钉钉、飞书、Teams、OneDrive、iPhone 备份、Steam 着色器/下载/清单缓存。**只报大小，绝不进清理计划**：这些目录多含聊天记录、接收文件、账号数据，删错不可恢复。需要清理时提示用户先退出对应软件，再用应用内清理功能或手动处理缓存子目录。多用户机器可加 `-IncludeOtherUsers` 统计其他账户的聊天/办公应用数据（需管理员，权限不足会标注）。

## 模块 4：磁盘规划与迁移

```
盘点: scripts/disk-inventory.ps1 -OutDir <输出目录> [-Drives C:]
可选: scripts/largefile-scan.ps1 -Drives C:,D: -MinGB 1
迁移: scripts/migrate-runner.ps1 -PlanFile <输出目录>\migrate-plan.json
```

1. **盘点**：各盘容量、一级目录大小、用户账户明细、AppData 明细、占用总账
   - 总账：已用 = 可见（目录+根文件）+ 未归因
   - 未归因来自还原点、保留存储、NTFS 元数据、权限受限目录；WinSxS 已含在 Windows 目录内
   - 先解释差额再谈迁移；差额很大时不要用"没找到大文件"下结论
2. **AI 出方案**：C = 系统盘；其他盘按用户习惯命名；给出新软件安装决策表、目录树、待迁移清单（源→目标+预估大小）
3. **确认范围**：保守（只动数据）或激进（含工具目录），用 AskUserQuestion 确认；哪些保留
4. **执行前关闭相关软件**（聊天、网盘、虚拟机等）；`migrate-plan.json` 为 `{source, target}` 数组；跨盘 `robocopy /MOVE`，同卷直接移动
5. **迁移后修正引用**：PATH 旧路径替换、`*_HOME`/缓存类环境变量、Maven `settings.xml`、`.npmrc` 等；改注册表后广播 `WM_SETTINGCHANGE`（脚本已内置）
6. **实跑验证**：`mvn -v`、`npm config get cache`、`where python`；`$env:Path -split ';'` 中旧路径应为 0；`Get-ChildItem Env:` 检查 `*_HOME`；打开软件确认可用
7. 输出《磁盘分工与使用规范.md》到桌面：分工表、新软件决策表、目录登记、防膨胀守则

## PlanFile 格式

```json
{
  "actions": [
    { "type": "removeEnv", "scope": "User", "name": "OLD_VAR" },
    { "type": "removePathEntry", "scope": "Machine", "entry": "D:\\gone\\bin" },
    { "type": "removeDir", "path": "C:\\Users\\x\\AppData\\Local\\DeadSoft" },
    { "type": "cleanDir", "path": "C:\\Windows\\Temp", "keepEmpty": true },
    { "type": "cleanDir", "path": "C:\\Windows\\SoftwareDistribution\\Download", "stopServices": ["wuauserv","bits","dosvc"] },
    { "type": "dismCleanup", "resetBase": false },
    { "type": "deleteShadowCopies", "all": true },
    { "type": "disableReservedStorage" },
    { "type": "disableHibernate" }
  ]
}
```

- `cleanDir` 的 `keepEmpty` 默认 `true`（保留目录壳，Temp 类系统位置必须保留）；`false` 时连目录一并移除
- `path` 支持通配符（如 `...\User Data\*\Cache`），执行器先展开再逐个清理
- `stopServices` 可选，清理前暂停、清理后恢复（需管理员）
- 后四类系统维护动作均需管理员且耗时长，执行前确认用户已关闭相关软件

## 收尾

每个模块完成后固定输出五项：

1. 清理前 C 盘剩余（基线）
2. 实际释放量（引用 `clean-result-*.json`）
3. 当前剩余与差值
4. 复扫差异（若有）
5. 仍未处理/受限项及建议

桌面只留最终规范文档（模块4）或简要结果；中间报告归档到输出目录，不堆积在桌面。
