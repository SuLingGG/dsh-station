# dsh-station

[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 的一体化桌面镜像：
**Debian + XFCE + Selkies + Chrome/Chromium + dsh**。

一个容器同时提供两个浏览器入口——dsh 的 Web UI，和可被人直接操作（也让 agent 操作）
的 Linux 桌面，适合「人盯着 agent 干活、必要时接手」的场景。

## 特性

- **dsh Web UI**：`3080`；`3081` 供插件 `dsh-pocket` 使用（可选）
- **Selkies 远程桌面**：`3180`（HTTPS），X11 + XFCE，自带 Chrome（或 Chromium，见构建章节）
- **SSH**：`2222`，root 与桌面用户均可登录
- **中文开箱可用**：`zh_CN.UTF-8` + Noto CJK，XFCE 界面即中文
- **shell**：zsh + [zim](https://github.com/zimfw/zimfw)，主题 [zimfw-theme-ys](https://github.com/SuLingGG/zimfw-theme-ys)
- **AI 调试工具**：`ripgrep` `fd` `lsof` `dig` `tmux` `sshpass` `sqlite3` `poppler-utils` `imagemagick` `neovim`
- **CDP 默认开启**：包装脚本 `dsh-browser` 自动注入 `--remote-debugging-port=9222`，
  浏览器一启动即可被 agent 驱动（`CHROME_REMOTE_DEBUG_PORT=0` 关闭）
- **用户名可定制**：构建期 `--build-arg DESKTOP_USER=<name>`

## 快速开始

### 1. 准备配置

```bash
cp .env.example .env     # 按需填写访问地址、密码、API Key
```

`.env` 里至少要填 `DSH_TRUSTED_HOSTS`（你的 IP 或域名），否则从别的机器访问时
dsh 的 `/api` 会全部 403。

### 2. 启动

```bash
docker compose up -d
```

首次启动会**在本地构建镜像**（成品约 6.5 GB，视网络 5–15 分钟）；之后直接启动。
改了仓库里的 `Dockerfile` / `root/` 之后需要 `docker compose up -d --build` 才会生效。

不想本地构建的话，在 `.env` 里设 `DSH_IMAGE=ghcr.io/sulinggg/dsh-station:user`，然后：

```bash
docker compose pull     # 先拉；compose 同时有 build:，镜像不存在时会本地构建
docker compose up -d
```

> **默认密码是 `123456`。** 只要容器会暴露到局域网或公网，先在 `.env` 里改掉
> `ROOT_PASSWORD` 和 `DESKTOP_USER_PASSWORD` 再启动。

### 3. 取登录 token（**必做**）

dsh 每次启动会生成登录 token，只打印在容器日志里。**不取就直接打开会看到 401**。

```bash
docker logs dsh-station 2>&1 | grep -o 'http[^ ]*token=[^ ]*'
```

输出形如：

```
http://192.168.1.10:3080/?token=AbCdEf123456...
```

直接浏览器打开这个链接即可（会写入 30 天有效的 cookie）。token 在容器生命周期内可重复使用，
**重启容器会重新生成**，需要重新取一次。

### 4. 访问

| 入口 | 地址 |
|---|---|
| dsh Web UI | `http://<host>:3080/?token=<token>` |
| 桌面 | `https://<host>:3180`（自签证书，首次需接受例外） |
| SSH | `ssh -p 2222 <user>@<host>` |

不用 compose 的话：

```bash
docker run -d --name dsh-station \
  --shm-size=1gb --ulimit core=0 \
  --security-opt seccomp=unconfined \
  -p 3080:3080 -p 3180:3180 -p 2222:22 \
  -e DSH_TRUSTED_HOSTS=<你的IP或域名> \
  -e DSH_PUBLIC_URL=http://<你的IP>:3080 \
  -e ROOT_PASSWORD=123456 \
  -e DESKTOP_USER_PASSWORD=123456 \
  -v dsh-config:/config \
  ghcr.io/<owner>/dsh-station:<用户名>
```

需要 dsh-pocket 插件时再加 `-p 3081:3081`（不装插件时该端口空闲，加了也无副作用）。

取 token 的方式相同：`docker logs dsh-station 2>&1 | grep -o 'http[^ ]*token=[^ ]*'`。

## 端口

| 端口 | 说明 |
|---|---|
| `3080` | dsh Web UI，容器内 socat 绑网卡地址转发到 dsh 的 `127.0.0.1:3080` |
| `3081` | 供插件 `dsh-pocket` 调用（可选；未安装该插件时端口空闲） |
| `3180` | Selkies 桌面，HTTPS |
| `22` | sshd，宿主通常发布为 `2222` |
| `9222` | Chrome 远程调试（CDP）。**只绑容器内 loopback，不对外发布** |

> **关于 3081**：该端口预留给 dsh-pocket 插件。dsh-pocket 不是默认安装的组件，本镜像也**不**占用该端口——没装插件时 3081
> 就是空闲的（连接会被拒绝）。需要远程入口时自行安装该插件，它会监听 3081。
> 插件装在 `/config/.dsh/dsh-pocket`，随 `/config` 一起持久化，升级镜像不会丢。
>
> 映射保留 `3081:3081` 只是为了让插件装好后立即可用，无需重建镜像。

## 数据目录

容器内所有持久化数据都在 `/config`（对应宿主机 compose 里的 `./config`）：

| 路径 | 内容 | 说明 |
|---|---|---|
| `/config/.dsh` | dsh 配置、会话、`.credentials.yaml` | 登录凭据是 600 权限 |
| `/config/.chrome-cdp` | **浏览器 CDP profile** | 默认 CDP 调试专用，见下 |
| `/config/.config` | XFCE / 各应用配置 | |
| `/config/.zshrc` | shell 配置 | 首次启动写入，之后保留你的修改 |
| `/config/.dsh/dsh-pocket` | dsh-pocket 插件（若安装） | 随 `/config` 持久化，升级镜像不丢 |

### 关于浏览器 profile 目录

本镜像默认就开 CDP，因此浏览器**必须**使用一个独立的 user-data-dir：

- 用默认 profile 时 DevTools 只会绑 `[::1]`（IPv6 loopback），`127.0.0.1` 连不上；
- 缺少 `--no-first-run` 时 headed 模式根本不启动 DevTools。

所以镜像里固定的参数是：

```
--remote-debugging-port=${CHROME_REMOTE_DEBUG_PORT:-9222}
--user-data-dir=${CHROME_USER_DATA_DIR:-/config/.chrome-cdp}
--no-first-run
```

profile 目录默认落在 `/config/.chrome-cdp`，因此**随 `/config` 一起持久化**——
浏览器登录状态、扩展、书签重启后都还在。改路径用 `CHROME_USER_DATA_DIR`；
若要单独挂载它，注意宿主目录必须与容器内桌面用户属主一致（`911:1000`）。

```bash
# 只看 CDP 相关信息
curl -s http://127.0.0.1:9222/json/version     # 容器内
```

## 环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `DSH_TRUSTED_HOSTS` | `127.0.0.1` | dsh `/api` 的 Host 白名单。**从别的机器访问必须填实际 IP 或域名**，否则接口全 403 |
| `DSH_PUBLIC_URL` | `http://127.0.0.1:3080` | 仅影响 dsh 打印的登录链接，不授予信任 |
| `ROOT_PASSWORD` | `123456` | root 密码，容器启动时写入 |
| `DESKTOP_USER_PASSWORD` | `123456` | 桌面用户密码 |
| `DESKTOP_USER` | `user` | 桌面用户名（仅构建期生效） |
| `DEEPSEEK_API_KEY` | 空 | 模型 Key，也可进 UI 后再填 |
| `PUID` / `PGID` | `911` / `1000` | 与基座 `abc` 一致，一般不要改 |
| `TZ` | `Asia/Shanghai` | 时区 |
| `DSH_PORT` | `3080` | dsh 监听端口（loopback） |
| `CHROME_REMOTE_DEBUG_PORT` | `9222` | Chrome CDP 端口；设为 `0` 可关闭远程调试 |
| `CHROME_USER_DATA_DIR` | `/config/.chrome-cdp` | Chrome profile 目录，启用 CDP 时必填（见下） |
| `CHROME_FLAVOR` | `chrome` | 构建期参数：`chrome` 或 `chromium` |
| `START_DOCKER` | `false` | 关闭基座的 dind，避免把宿主内核权限交给 agent |
| `PIXELFLUX_WAYLAND` | `false` | 强制 X11（见设计要点） |

## 构建

本地构建，自定义用户名：

```bash
DESKTOP_USER=alice docker compose build
# 或
docker build -t dsh-station:alice --build-arg DESKTOP_USER=alice .
```

**浏览器口味**：默认 `CHROME_FLAVOR=chrome`（官方 Google Chrome，仅 amd64）。
如果需要一个**不含专有二进制、可自由再分发**的镜像，改成 Chromium：

```bash
docker build -t dsh-station:chromium --build-arg CHROME_FLAVOR=chromium .
```

Chromium 来自 Debian 源，是 glibc 原生构建。理论上可编 arm64（Chrome 不发布 arm64），
但本仓库的 CI 只构建 amd64，**arm64 未实测**。

GitHub Actions：仓库自带 [`.github/workflows/build.yml`](.github/workflows/build.yml)。

- **仅手动触发**（`workflow_dispatch`），推代码不会自动构建
- 输入项：
  - `username`：桌面用户名，同时决定镜像标签
  - `chrome_flavor`：**下拉选择** `chrome` / `chromium`
  - `push_latest`：是否额外打 `latest`
- 标签规则：`chrome` 口味用 `:<username>` 与 `:<username>-<sha>`；
  `chromium` 口味加后缀，用 `:<username>-chromium`，**不会覆盖** chrome 的镜像
- 需要 `packages: write` 权限（workflow 内已声明）

> GHCR 的镜像路径必须全小写。若 GitHub 用户名含大写（如 `SuLingGG`），workflow 里
> 已对 owner 做 `tr '[:upper:]' '[:lower:]'` 转换，否则 buildx 会报
> `repository name must be lowercase`。

**GHCR 包可见性**：新建包的可见性默认继承仓库。本仓库是公开的，所以推上去的
镜像默认也是公开的。如果不想公开镜像，到仓库 **Packages** 页面单独把该包设为
`Private`——注意公开仓库的 Actions 不消耗额度，私有包拉取则需要 `docker login`。

```bash
gh workflow run build.yml -f username=alice -f chrome_flavor=chrome -f push_latest=false
gh run watch
```

## 设计要点

**基座选 `linuxserver/webtop:debian-xfce`。** 它已经等于 Debian + XFCE + Selkies；
`baseimage-selkies` 本身**不含 XFCE 桌面**（只有 `xfce4-terminal` 和 openbox/labwc），
自己拼是重复劳动。

**用户模型：`abc` 与桌面用户共用 uid 911。** 基座的桌面会话固定以 `abc` 运行，
所以新建用户复用同一 uid，文件属主天然一致，无需改动任何上游脚本。
为了让 `whoami` 显示自定义用户名，启动时调整 `/etc/passwd` 中两条目的顺序
（`getpwuid` 返回第一个匹配项）。

**dsh 只在 loopback 监听，外部经 socat 转发。** 好处是桌面里打开
`http://127.0.0.1:3080` 天然是安全上下文，且 Host 栅栏默认放行 loopback。
Docker 的端口发布够不到 loopback，所以 3080 有一个 socat 转发进程；
`0.0.0.0:3080` 与 `127.0.0.1:3080` 在 Linux 上无法共存，故 3080 的转发绑具体网卡地址。

**X11 而非 Wayland。** 无 GPU 时两条路径都没有零拷贝，而 Wayland 合成器本身要吃 CPU，
与软件编码抢核；且 `xdotool`/`xclip` 等自动化工具是 X11 原生。

**本镜像默认开 CDP；上游 Chrome 不会。** 官方 Chrome/Chromium 不传
`--remote-debugging-port` 时完全不开 DevTools，本镜像靠 /usr/local/bin/dsh-browser
包装脚本注入该参数，所以桌面图标和终端启动都会自动带 CDP。

另外，开 CDP 时必须配 `--user-data-dir`。实测同一个 Chrome 158：

| 配置 | DevTools 绑定 | `curl 127.0.0.1:9222` |
|---|---|---|
| 不传 `--user-data-dir` | `ws://[::1]:9222`（仅 IPv6 loopback） | 失败 |
| 显式指定 | `ws://127.0.0.1:9222` | 200 |

所以包装脚本在启用 CDP 时会强制带上 `--user-data-dir`，否则多数默认走
`127.0.0.1` 的 CDP 客户端连不上。

还实测到一条：**headed 模式必须同时加 `--no-first-run`**。不加时 Chrome 会走首次
运行流程，DevTools 服务根本不启动（9222 完全不监听），即使 profile 目录是全新的：

| 参数组合（headed，全新 profile） | 9222 |
|---|---|
| 只给 `--remote-debugging-port` | 不监听 |
| `+ --user-data-dir` | 不监听 |
| `+ --no-first-run` | **监听，HTTP 200** |

三条缺一不可，所以 wrapper 里全部预置好了。

**Chrome 需要 `seccomp=unconfined`。** 容器无 `CAP_SYS_ADMIN`，Docker 默认 seccomp
禁止创建 user/pid namespace，Chrome 沙箱会直接 FATAL。放开后 Chrome 能保留自己的沙箱，
比 `--no-sandbox` 更安全。镜像内的 `dsh-browser` 包装脚本会自动探测：沙箱可用则不加
`--no-sandbox`，不可用才退化。

## 已知限制

- **默认口味仅 amd64**：官方 Google Chrome 不发布 arm64 版本；需要 arm64 用
  `CHROME_FLAVOR=chromium`（未实测）
- Selkies 用自签证书，浏览器会提示不受信任
- `3081` 默认空闲：它预留给可选的 `dsh-pocket` 插件，装了之后才会监听
- 单会话、单用户场景验证；未做并发压测
- `0.0.0.0:3080` 无法实现（见上），对外 3080 的监听绑的是容器网卡地址

## 目录结构

```
.
├── Dockerfile
├── docker-compose.yml
├── .env.example
└── root/                                  # 按镜像内绝对路径组织，整体 COPY 到 /
    ├── etc/apt/sources.list               # bfsu 镜像源
    ├── etc/ssh/sshd_config.d/00-dsh.conf
    ├── etc/zsh/zshenv                     # SSH 会话的 locale
    ├── etc/profile.d/00-locale.sh
    ├── defaults/zim/zimrc                 # zim 模块（含 ys 主题）
    ├── defaults/zsh/zshrc
    └── etc/s6-overlay/s6-rc.d/
        ├── svc-dsh/                       # dsh web
        ├── svc-dsh-proxy-nic/             # <网卡>:3080 -> loopback
        ├── svc-sshd/
        └── init-dsh-user/                 # 密码、zshrc、证书、用户名顺序
```

## 许可

本仓库（Dockerfile 与脚本）以 [MIT](LICENSE) 发布。

构建出的**镜像**是多个组件的集合，各自适用其原许可：

| 组件 | 许可 | 说明 |
|---|---|---|
| linuxserver/docker-webtop、docker-baseimage-selkies | GPL-3.0 | 基础镜像 |
| Selkies | MPL-2.0 | 桌面串流服务 |
| DeepSeek Harness (dsh) | MIT | 应用本体 |
| zimfw、zimfw-theme-ys | MIT | shell 框架与主题 |
| Debian 软件包（XFCE 等） | 各自许可 | 见容器内 `/usr/share/doc/*/copyright` |
| **Google Chrome**（默认构建） | **专有** | 受 Google 服务条款约束，非开源软件 |

**关于 Chrome**：默认构建从 Google 官方 apt 源安装 `google-chrome-stable`，
镜像面向个人/自托管用途。若你要公开分发镜像、或需要不含专有二进制的构建，
使用 `--build-arg CHROME_FLAVOR=chromium`。
