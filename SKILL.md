---
name: "system-cleanup"
description: "Windows 系统深度清理与磁盘整理工具集：失效环境变量扫描清理、已卸载软件残留清除、全盘垃圾文件(临时/日志/缓存)清理、开发者缓存专项(npm/Maven/Gradle/Conda等)、大文件定位、磁盘功能规划与文件迁移。当用户提到 C盘满了/C盘瘦身/清理垃圾/环境变量太多/卸载残留/磁盘整理/分区规划/开发缓存/依赖占空间/大文件 时调用。"
---

# Windows 系统清理与磁盘整理

对 Windows 系统执行四大模块的体检与清理。**所有清理动作必须经过"扫描 → 报告 → 用户确认 → 执行"四步，严禁未确认直接删除。**

## 第 0 步：确定范围（必做）

用户可能只做部分模块。必须先用 AskUserQuestion 询问（或从用户消息明确得知），选项：

1. **全部四项**
2. **模块1 环境变量**：扫描并清理失效环境变量与 PATH 死条目
3. **模块2 卸载残留**：找出已卸载软件遗留的孤儿目录
4. **模块3 垃圾清理**：按白名单扫描临时文件/日志/缓存/开发者缓存等可删文件，可选用大文件定位
5. **模块4 磁盘规划**：磁盘功能划分、文件迁移、输出使用规范
6. **C盘告急急救包**：先 `disk-inventory -Drives C:` + `largefile-scan` 出「占用总账」，再决定清哪块（推荐给"只想让 C 盘多出空间"的用户）

**先体检再选模块**：用户只说"C 盘满了"时，先跑 `disk-inventory.ps1 -Drives C:` 和 `largefile-scan.ps1`，把可见/未归因占用与 Top 大文件摆出来，再让用户选模块，不要一上来让用户盲选。

## 通用安全规则（每个模块都适用）

- 扫描脚本只读不删；清理脚本必须接收 PlanFile（用户确认后的清单）才执行
- **先记基线**：清理前记录 C 盘剩余；`clean-executor` 会自动写 `clean-result-<时间>.json`（清理前后剩余、差值、每项实际释放），收尾必须引用它
- **扫描要识别权限不足**：junk-scan 的 `Status` 出现「受限·需管理员」或「部分无权限」时不能当作 0 GB，需说明缺项并用管理员 PowerShell 重扫（只读扫描，提权安全）
- **报告目录可不在 C 盘**：C 盘告急时用 `-OutDir D:\cleanup-report-<日期>`，避免报告和备份继续占用 C 盘
- 涉及注册表写入/删除前，先 `reg export` 备份到输出目录
- 输出目录默认 `$env:USERPROFILE\Desktop\cleanup-report-<日期>\`，所有报告、备份、日志集中存放
- 脚本用 `powershell -NoProfile -ExecutionPolicy Bypass -File <path>` 运行；需要管理员权限的（HKLM、系统目录）脚本会自动 UAC 提权重启自身
- 遇到文件被占用删不掉：跳过并在日志标注，建议重启后再跑，不要强杀进程
- 永不触碰：`hiberfil.sys`、`pagefile.sys`、`Windows.old`（仅报告）、系统运行中的关键目录
- 输出的 JSON 均为无 BOM UTF-8；PowerShell 5.1 读取必须 `Get-Content -Raw -Encoding UTF8`，否则中文按 ANSI 误读、GBK 双字节会吞掉引号导致 JSON 结构损坏

## 模块 1：失效环境变量

```
扫描: scripts/env-scan.ps1 -OutDir <输出目录>
清理: scripts/clean-executor.ps1 -PlanFile <输出目录>\env-plan.json
```

1. 运行扫描，得到三类结果：PATH 死条目（路径不存在）、失效变量（值引用不存在的路径，如 *_HOME、*_PATH 类）、空值变量
2. 向用户展示报告表格，标注每项的来源（用户/系统）与影响
3. 用户确认后：把要删的项写入 env-plan.json（格式见脚本头部注释），执行清理（自动先备份 .reg）
4. 提醒：已打开的终端/IDE 需重开才生效

## 模块 2：已卸载软件残留

```
扫描: scripts/orphan-scan.ps1 -OutDir <输出目录>
清理: scripts/clean-executor.ps1 -PlanFile <输出目录>\orphan-plan.json
```

1. 扫描脚本会导出：当前已安装软件清单 + 残留高发区（LocalAppData/Roaming/ProgramData/ProgramFiles×2/用户根目录/各盘根目录）的一级目录大小
2. **由 AI 交叉比对**：孤儿目录 = 高发区里存在、但无法对应任何已安装软件的目录。注意区分：
   - 仍在用软件的数据目录（如 JetBrains、Code、npm）→ 保留
   - 系统目录（Microsoft、Packages、Common Files）→ 保留
   - 判断依据参考目录最后修改时间、大小、名称与已装软件的关联
3. 报告分两档展示：**A 档（基本确定可删）** 与 **B 档（拿不准，逐项问用户）**
4. 用户确认后写 orphan-plan.json 执行删除；卸载注册表还指向旧位置的软件提醒用户在"设置→应用"里正式卸载

## 模块 3：垃圾文件清理

```
扫描: scripts/junk-scan.ps1 -OutDir <输出目录>
可选: scripts/dev-cache-scan.ps1 -OutDir <输出目录>     # 开发者缓存专项(npm/Maven/Gradle/Conda/Docker…)
可选: scripts/largefile-scan.ps1 -Drives C: -MinGB 1   # 大文件Top-N定位(模块4盘点时也可用)
清理: scripts/clean-executor.ps1 -PlanFile <输出目录>\junk-plan.json
```

1. 扫描白名单：Windows/用户/其他用户的 Temp、更新缓存、回收站、缩略图缓存、DirectX/NVIDIA 着色器、WER、崩溃转储、Prefetch、CBS 日志、浏览器 Cache + Service Worker + GPUCache + Media Cache、VS Code/Discord/Slack 等 Electron 应用缓存；`C:\Windows\Installer` 仅报告
2. 报告中标注安全等级：可安全删除 / 清空前确认（回收站）/ 谨慎（Prefetch、CBS）/ 仅报告（Installer）；同时看权限状态，`受限·需管理员` 的项不能当 0 GB
3. 用户逐项或批量确认后写 junk-plan.json 执行（path 支持通配符，执行器会自动展开）
4. **Windows 更新缓存**（`C:\Windows\SoftwareDistribution\Download`）常被服务占用，写计划时给该动作加 `"stopServices": ["wuauserv","bits","dosvc"]`，执行器会暂停并在清理后恢复；不加大概率清不掉
5. 清理结束后重跑 junk-scan 对比差值，并把 `clean-result-*.json` 的实际释放量与计划对比；差值偏小多半是文件仍被进程占用（浏览器、Temp 最常见），目录已清空但空间要等进程退出或重启才归还。清理浏览器缓存前提醒用户退出 Edge/Chrome
6. 建议用户后续开启 Windows"存储感知"

### 开发者缓存分级规则（dev-cache-scan）

- **safe**（删后自动重建）：Go构建/NuGet下载/electron/node-gyp——可并入 junk-plan 直接清
- **redownload**（可删，代价是重新联网下载）：npm/pnpm/yarn/pip/uv/Gradle/NuGet全局包/Go模块/Cargo/HuggingFace/PyTorch——展示时必须明示"删后首次使用会重新下载"，用户同意才清
- **confirm**（不建议脚本直接删）：Maven本地仓库、Conda包缓存——优先给官方命令（如 `conda clean --all`），用户明确坚持才处理
- **report**（永不删除）：Docker/WSL 的 ext4.vhdx 虚拟磁盘——只报大小并给指引（Docker Desktop 内清理或迁移、WSL `wsl --export/--import`），绝不写进清理计划

## 模块 4：磁盘规划与迁移

```
盘点: scripts/disk-inventory.ps1 -OutDir <输出目录> [-Drives C:]
可选: scripts/largefile-scan.ps1 -Drives C:,D: -MinGB 1  # 文件级定位大块头, 补充目录级盘点
迁移: scripts/migrate-runner.ps1 -PlanFile <输出目录>\migrate-plan.json
```

这是交互最重的模块，**方案必须由 AI 出、用户确认后才能动文件**：

1. 运行盘点（`-Drives C:` 可只盘点 C 盘）：各盘容量 + 一级目录大小 + 用户账户明细 + AppData 明细 + **占用总账**
   - 总账公式：已用 = 可见（目录+根文件）+ 未归因
   - 未归因通常来自系统还原点、Windows 保留存储、NTFS 元数据、权限受限目录；WinSxS 已含在 Windows 目录内
   - 先向用户解释差额，再谈迁移；差额很大时不要用"没找到大文件"下结论
   - `hiberfil.sys` / `pagefile.sys` 只报告不自动改；若用户目标就是释放 C 盘，给出选项：关闭休眠 `powercfg /h off`（通常释放约等于内存容量）、把虚拟内存迁到其他盘（系统属性→高级→性能→虚拟内存），由用户决定
2. AI 基于盘点结果拟《磁盘分工方案》：
   - C = 系统盘（只留系统和必须装 C 的软件）
   - 其余盘按用户现有习惯命名（如 开发盘/生活盘），不强制盘符
   - 给出"新软件装哪"决策表、目录树、待迁移清单（源→目标，含预估大小）
3. 用 AskUserQuestion 让用户确认：迁移范围（保守=只动数据 / 激进=含工具目录）、哪些保留
4. 执行迁移：**先要求用户关闭相关软件**（聊天、网盘、虚拟机等）；migrate-plan.json 为 {source, target} 数组；robocopy /MOVE 保持数据不丢
5. 迁移后必须同步修正引用，否则工具失联：
   - PATH 中旧路径替换为新路径
   - 环境变量（*_HOME、缓存目录类）指向新位置
   - Maven settings.xml、.npmrc 等配置文件中的路径
   - 修改注册表后广播 WM_SETTINGCHANGE（脚本已内置）
6. **迁移后验证（必须实跑，不能只看日志）**：`mvn -v`、`npm config get cache`、`where python`；`$env:Path -split ';'` 中旧路径数量应为 0；`Get-ChildItem Env:` 检查 `*_HOME` 指向新位置；打开对应软件确认可用
7. 输出《磁盘分工与使用规范.md》到桌面，包含：分工表、新软件决策表、目录登记、防膨胀守则（存储路径设置清单）

## PlanFile 格式（三个清理脚本通用）

```json
{
  "actions": [
    { "type": "removeEnv", "scope": "User", "name": "OLD_VAR" },
    { "type": "removePathEntry", "scope": "Machine", "entry": "D:\\gone\\bin" },
    { "type": "removeDir", "path": "C:\\Users\\x\\AppData\\Local\\DeadSoft" },
    { "type": "cleanDir", "path": "C:\\Windows\\Temp", "keepEmpty": true },
    { "type": "cleanDir", "path": "C:\\Windows\\SoftwareDistribution\\Download", "stopServices": ["wuauserv","bits","dosvc"] }
  ]
}
```

说明：`cleanDir` 的 `keepEmpty` 省略时默认 `true`（保留目录壳，Temp 类系统位置必须保留）；`false` 时清空后连目录本身一并移除。`path` 支持通配符（如 `...\User Data\*\Cache`），执行器会先展开再逐个清理。`stopServices` 可选，执行器清理前暂停、清理后恢复（需管理员）。

## 收尾

每个模块完成后固定输出五项：① 清理前 C 盘剩余（基线）→ ② 实际释放量（引用 `clean-result-*.json`）→ ③ 当前剩余与差值 → ④ 复扫差异（若有）→ ⑤ 仍未处理/受限项及建议。桌面只留最终规范文档（模块4）或简要结果，中间报告归档到输出目录，不堆积在桌面。
