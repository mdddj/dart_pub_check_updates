[English](README.md) | **简体中文**

# dart_pub_check_updates (`pcu`)

参考 [npm-check-updates](https://github.com/raineorshine/npm-check-updates) (`ncu`) 设计、使用纯 **Zig (0.17.1)** 编写的 Dart / Flutter `pub.dev` 依赖更新检查与升级工具（零外部依赖）。

## 功能特性

- **无损就地修改 `pubspec.yaml`**：精确替换版本约束区间，完整保留原注释、行尾注释、缩进、引号风格以及 `sdk` / `path` / `git` / `hosted` 等依赖写法。
- **Dart `pub_semver` 引擎**：支持 `^`（含 `0.x.y` 与 `0.0.z`）、精确版本、`>=x <y` 范围及 `any`，保留原有约束风格（或通过 `--removeRange` 去除范围符）。
- **多种升级目标 (`--target`)**：`latest`（默认）、`newest`、`greatest`、`minor`、`patch`、`semver`。
- **分组与彩色差异输出**：默认按 `Patch` / `Minor` / `Major` / `Major version zero` 分组，并以绿 / 青 / 红高亮变更版本号后缀。
- **供应链安全冷却期 (`--cooldown`)**：跳过发布时间未满指定时长的新版本（如 `7d`、`12h`、`30m`），并在 `--target latest` 时自动回退到满足冷却期的最高版本。
- **SDK 兼容性过滤 (`--sdk`)**：结合 `pubspec.yaml` 中的 `environment.sdk` 检查目标包版本是否兼容。
- **交互式选择器 (`-i` / `--interactive`)**：TTY 终端支持方向键 / `j`/`k` 移动、`Space` 勾选、`a` 全选/反选、回车确认升级，并支持 `--interactiveSelect`（`auto`、`none`、`patch`、`minor`、`all`）。
- **Doctor 断升级排查 (`-d -u` / `--doctor -u`)**：先全量升级并跑测试，若测试失败则自动逐包执行 `pub get` + `test` 定位破坏性升级，仅保留通过测试的更新。
- **Monorepo / Workspaces**：支持 `--deep` 递归扫描及 `-w` / `--workspaces` 解析 Dart 3.5+ `workspace:` 配置。
- **本地缓存与自定义源**：支持 `--cache`（默认 `~/.pcu-cache.json`）、`--registry` 与 `PUB_HOSTED_URL` 环境变量。
- **JSON 与 CI 集成**：支持 `--jsonUpgraded`、`--jsonDeps`、`--jsonAll`、`--stdin` 以及 `-e 2`（存在可升级依赖时返回退出码 `1`）。

## 构建与安装

需要 **Zig 0.17.1**：

```sh
# 编译 ReleaseFast 可执行文件（产物位于 ./zig-out/bin/pcu）
zig build -Doptimize=ReleaseFast

# 安装到用户本地 bin 目录（确保 ~/.local/bin 已加入 PATH）
install -m 755 ./zig-out/bin/pcu ~/.local/bin/pcu

# 运行单元测试
zig build test
```

## 快速使用

```sh
# 检查当前目录 pubspec.yaml
pcu

# 直接升级 pubspec.yaml
pcu -u

# 仅检查并升级 patch / minor 版本
pcu -t minor -u

# 交互式选择升级
pcu -i

# 忽略 7 天内新发布的版本，并显示被冷却期跳过的包
pcu -c 7d --format group,cooldown

# 显示依赖分组、发布时间、仓库地址与 pubspec.lock 已安装版本
pcu --format group,dep,time,repo,installedVersion

# 检查 Dart SDK 兼容性并排除已废弃 (discontinued) 包
pcu --sdk --no-deprecated

# 使用 doctor 模式自动安装并运行测试，仅保留通过测试的升级
pcu -du

# 从 stdin 读取并输出 JSON
cat pubspec.yaml | pcu --stdin --jsonUpgraded

# 检查工作区所有子包
pcu -w
```

## 常用命令行参数

| 参数 | 说明 |
| :--- | :--- |
| `-u, --upgrade` | 将升级结果写回 `pubspec.yaml` |
| `-i, --interactive` | 交互式勾选升级（默认隐含 `-u`，除非指定 JSON 输出） |
| `--interactiveSelect <mode>` | `-i` 默认预选策略：`auto`、`none`、`patch`、`minor`、`all` |
| `-t, --target <value>` | 升级目标：`latest`（默认）、`newest`、`greatest`、`minor`、`patch`、`semver` |
| `-f, --filter <pattern>` | 过滤要检查的包（支持通配符、`!` 取反、逗号/空格列表及 `/regex/`） |
| `-x, --reject <pattern>` | 排除匹配的包 |
| `--dep <sections>` | 检查的依赖段：`prod`、`dev`、`overrides`（默认：`prod,dev`） |
| `-m, --minimal` | 当前约束已满足目标版本时不升级 |
| `--pre [0\|1]` | 是否包含预发布版本 |
| `--removeRange` | 移除版本范围前缀（如 `^1.2.3` → `1.2.3`） |
| `-c, --cooldown <period>` | 最低发布冷却期（如 `7`、`7d`、`12h`、`30m`） |
| `--sdk` | 仅建议与 `environment.sdk` 兼容的版本 |
| `--no-deprecated` | 排除已标记 `isDiscontinued` 的包 |
| `-r, --registry <url>` | 指定 pub 源地址（默认读取 `PUB_HOSTED_URL` 或 `https://pub.dev`） |
| `--format <values>` | `group`、`no-group`、`dep`、`time`、`repo`、`homepage`、`installedVersion`、`lines`、`cooldown` |
| `-j, --jsonAll`, `--jsonDeps`, `--jsonUpgraded` | JSON 输出模式 |
| `-e, --errorLevel <1\|2>` | `1`：无错退出 `0`；`2`：存在可升级包时退出 `1` |
| `--deep`, `-w, --workspaces` | 递归扫描或工作区多包检查 |
| `--install <mode>` | `-u` 后的自动安装行为：`prompt`（默认）、`always`、`never` |
| `-d, --doctor` | 配合 `-u` 逐包跑测试隔离破坏性升级 |
| `--cache`, `--cacheFile`, `--cacheExpiration`, `--cacheClear` | 本地磁盘缓存控制 |

完整参数列表可运行 `pcu --help` 查看。

## 配置文件 (`.pcurc.json`)

配置按以下优先级合并（从高到低）：

1. 命令行参数
2. 当前工作目录下的 `.pcurc.json`
3. 项目目录（`pubspec.yaml` 同级目录）下的 `.pcurc.json`
4. 用户主目录 `~/.pcurc.json`

示例 `.pcurc.json`：

```json
{
  "target": "minor",
  "cooldown": "3d",
  "sdk": true,
  "deprecated": false,
  "format": ["group", "dep", "time"],
  "reject": ["internal_*"]
}
```
