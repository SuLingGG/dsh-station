# syntax=docker/dockerfile:1
#
# Debian 13 (trixie) + XFCE + Selkies + Chrome/Chromium + dsh
# 基座: lscr.io/linuxserver/webtop:debian-xfce
#
# 端口:  22   sshd            (宿主建议发布成 2222)
#        3080 dsh web         (socat 绑网卡地址 -> loopback)
#        3081 留给 dsh-pocket 插件（可选，镜像不占用）
#        3180 Selkies HTTPS（自签）
#        9222 Chrome CDP      (只绑 loopback，不发布)
#
# 用户模型: 基座的 abc(uid 911 / gid 1000) 保留不动，另建 ${DESKTOP_USER} 复用同一 uid 911，
#          因此两用户看到的文件属主完全一致，不需要 patch 任何上游脚本。
ARG WEBTOP_TAG=debian-xfce
FROM lscr.io/linuxserver/webtop:${WEBTOP_TAG}

# 桌面用户名，构建期可覆盖：--build-arg DESKTOP_USER=yourname
# 会同时决定 /etc/passwd 里的用户名、dsh 的运行身份、SSH 登录名。
ARG DESKTOP_USER=user

# apt 源单独先 COPY：它是重活之前唯一需要的本地文件，
# 这样后续只改 s6 脚本/配置时，下面几层重量级 RUN 都能命中缓存。
COPY root/etc/apt/sources.list /etc/apt/sources.list

# ---------------------------------------------------------------------------
# 1) apt 源切到 bfsu —— 必须早于任何 apt 操作
#    baseimage-debian 用的是经典 /etc/apt/sources.list 格式，
#    但同时还带着 deb822 的 debian.sources，必须删掉，否则它会继续指向官方源。
# ---------------------------------------------------------------------------
RUN set -eux; \
    rm -f /etc/apt/sources.list.d/debian.sources; \
    apt-get update

# ---------------------------------------------------------------------------
# 2) 裁剪 chromium + 装工具/shell/中文/sshd
#    注意：不做 apt-get autoremove —— purged 掉的 chromium 依赖成为孤儿，
#    autoremove 可能连带删掉 Selkies/XFCE 需要的库，收益不值这个风险。
# ---------------------------------------------------------------------------
RUN set -eux; \
    apt-get purge -y chromium chromium-l10n || true; \
    apt-get install -y --no-install-recommends \
      ripgrep \
      fd-find \
      lsof \
      dnsutils \
      tmux \
      sshpass \
      sqlite3 \
      socat \
      poppler-utils \
      imagemagick \
      zsh \
      neovim \
      git \
      ca-certificates \
      openssl \
      gnupg \
      locales \
      xz-utils \
      fonts-noto-cjk \
      fonts-noto-color-emoji \
      openssh-server; \
    ln -sf /usr/bin/fdfind /usr/local/bin/fd; \
    sed -i 's/^# *zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen; \
    locale-gen; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# 3) Node 24
#    基座装的是 Node 22，而 dsh 的 engines 是 >=24.9.0，必须升级。
#    走 bfsu 的 nodejs-release（会 302 到 tuna，curl -L 跟随）。
# ---------------------------------------------------------------------------
ARG NODE_VERSION=24.11.0
ENV PATH=/opt/node/bin:${PATH}
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "${arch}" in \
        amd64) node_arch=x64 ;; \
        arm64) node_arch=arm64 ;; \
        *) echo "unsupported arch ${arch}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://mirrors.bfsu.edu.cn/nodejs-release/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${node_arch}.tar.xz" \
        | tar -xJ -C /opt; \
    ln -sfn "/opt/node-v${NODE_VERSION}-linux-${node_arch}" /opt/node; \
    node --version

# ---------------------------------------------------------------------------
# 4) 浏览器
#    CHROME_FLAVOR=chrome   → 官方 Google Chrome（默认，仅 amd64）
#    CHROME_FLAVOR=chromium → Debian 源里的 Chromium（glibc，无需专有二进制，
#                             适合想要完全可再分发的镜像；arm64 理论可行但未实测）
# ---------------------------------------------------------------------------
ARG CHROME_FLAVOR=chrome
RUN set -eux; \
    if [ "${CHROME_FLAVOR}" = "chromium" ]; then \
      apt-get update; \
      apt-get install -y --no-install-recommends chromium chromium-l10n; \
    else \
      curl -fsSL https://dl.google.com/linux/linux_signing_key.pub \
          | gpg --dearmor > /usr/share/keyrings/google-chrome.gpg; \
      echo "deb [arch=amd64 signed-by=/usr/share/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" \
          > /etc/apt/sources.list.d/google-chrome.list; \
      apt-get update; \
      apt-get install -y --no-install-recommends google-chrome-stable; \
    fi; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# 4b) 浏览器入口与沙箱
#     启动逻辑集中到包装脚本 /usr/local/bin/dsh-browser，
#     google-chrome / google-chrome-stable / chromium / chromium-browser 都是它的软链：
#       - 运行期按实际存在的二进制选择（兼容 CHROME_FLAVOR 两种口味）
#       - 默认注入 CDP 参数（--remote-debugging-port / --user-data-dir / --no-first-run）
#       - 沙箱按能力探测：容器里没有 CAP_SYS_ADMIN（实测 CapEff=00000000a80425fb），
#         Docker 默认 seccomp 会禁掉 user/pid namespace，Chrome 直接 FATAL：
#           Failed to move to new namespace ... errno = Operation not permitted
#           Zygote process exited prematurely with exit code 82
#         所以 compose 里放开 seccomp（seccomp=unconfined）。放开后 unshare --user 可用，
#         包装脚本就【保留 Chrome 自己的沙箱】，只有拿不到命名空间时才退化 --no-sandbox。
#     两处都要改，否则点图标仍然无反应：
#       - /usr/local/bin/dsh-browser     → 终端里的 google-chrome / chromium 走这里（PATH 优先）
#       - *.desktop 的 Exec=             → XFCE 菜单/图标按绝对路径调用，不吃 PATH
# ---------------------------------------------------------------------------
RUN set -eux; \
    printf '%s\n' \
      '#!/bin/sh' \
      'set -eu' \
      '# 统一的浏览器入口，兼容 Chrome 与 Chromium 两种构建口味。' \
      'BROWSER=""' \
      'for b in /opt/google/chrome/google-chrome /usr/bin/chromium /usr/bin/chromium-browser; do' \
      '  if [ -x "$b" ]; then BROWSER="$b"; break; fi' \
      'done' \
      'if [ -z "$BROWSER" ]; then echo "dsh-browser: 未找到 chrome/chromium" >&2; exit 1; fi' \
      '' \
      '# --- 远程调试（CDP）---' \
      'PORT="${CHROME_REMOTE_DEBUG_PORT:-9222}"' \
      'EXTRA=""' \
      'if [ -n "$PORT" ] && [ "$PORT" != "0" ]; then' \
      '  EXTRA="--remote-debugging-port=$PORT --user-data-dir=${CHROME_USER_DATA_DIR:-/config/.chrome-cdp} --no-first-run"' \
      'fi' \
      '' \
      '# --- 沙箱 ---' \
      'if unshare --user true 2>/dev/null; then' \
      '  exec "$BROWSER" $EXTRA "$@"' \
      'fi' \
      'exec "$BROWSER" --no-sandbox $EXTRA "$@"' \
      > /usr/local/bin/dsh-browser; \
    chmod 0755 /usr/local/bin/dsh-browser; \
    for n in google-chrome google-chrome-stable chromium chromium-browser; do \
      ln -sf /usr/local/bin/dsh-browser "/usr/local/bin/$n"; \
    done; \
    for f in /usr/share/applications/google-chrome.desktop \
             /usr/share/applications/com.google.Chrome.desktop \
             /usr/share/applications/chromium.desktop; do \
      if [ -f "$f" ]; then \
        sed -i -E 's#^Exec=/usr/bin/(google-chrome-stable|google-chrome|chromium|chromium-browser)#Exec=/usr/local/bin/dsh-browser#' "$f"; \
      fi; \
    done; \
    echo '--- 校验 ---'; \
    ls -l /usr/local/bin/dsh-browser; \
    grep -h '^Exec=' /usr/share/applications/*.desktop 2>/dev/null | grep -i 'dsh-browser' || true

# ---------------------------------------------------------------------------
# 5) dsh + pnpm
# ---------------------------------------------------------------------------
ARG DSH_VERSION=latest
RUN set -eux; \
    npm install -g --no-audit --no-fund \
        "@deepseek-ai/dsh@${DSH_VERSION}" \
        pnpm; \
    npm cache clean --force; \
    dsh --version

# ---------------------------------------------------------------------------
# 6) zim 框架（构建期预生成，运行期只读共享，无需联网）
#    主题 ys 要求模块目录名必须是 ys，所以 zmodule 要带 -n ys。
#    .zshrc 直接 source 预生成的 init.zsh，不保留运行期再生成的分支，
#    这样空 /config 卷也能立刻用。
# ---------------------------------------------------------------------------
# 其余本地文件（zsh/zim 模板、s6 服务、sshd 配置）放这里，
# 改动它们不会让上面的 apt/node/chrome/dsh 层失效。
COPY root/ /

ENV ZIM_HOME=/opt/zim
# zim 要从 GitHub 克隆模块，网络抖动会让 init 失败（实测遇到过
# zsh-syntax-highlighting clone 不到），所以这里重试最多 4 次。
RUN set -eux; \
    git clone --depth=1 https://github.com/zimfw/zimfw.git "${ZIM_HOME}"; \
    rm -rf "${ZIM_HOME}/.git"; \
    cp /defaults/zim/zimrc "${ZIM_HOME}/zimrc"; \
    ok=0; \
    for i in 1 2 3 4; do \
      if ZIM_CONFIG_FILE="${ZIM_HOME}/zimrc" zsh -c '. "${ZIM_HOME}/zimfw.zsh" init'; then ok=1; break; fi; \
      echo "===== zimfw init 第 ${i} 次失败，5s 后重试 ====="; \
      sleep 5; \
    done; \
    [ "${ok}" = "1" ] || { echo "zimfw init 连续失败，放弃" >&2; exit 1; }; \
    chmod -R a+rX "${ZIM_HOME}"; \
    test -s "${ZIM_HOME}/init.zsh"

# ---------------------------------------------------------------------------
# 7) 用户与脚本权限
#    abc 由基座创建为 uid 911 / gid 1000 / 组名 abc；${DESKTOP_USER} 用同一 uid 且主组也指向 abc。
#    注意 gid 是 1000 不是 911——基座用 useradd -U，组 abc 的 gid 由系统分配。
#    -o 表示允许非唯一 uid。
# ---------------------------------------------------------------------------
RUN set -eux; \
    useradd -o -u 911 -g abc -d /config -s /bin/zsh -G sudo "${DESKTOP_USER}"; \
    usermod -s /bin/zsh root; \
    chown "${DESKTOP_USER}":abc /config; \
    chmod +x \
      /etc/s6-overlay/s6-rc.d/svc-dsh/run \
      /etc/s6-overlay/s6-rc.d/svc-dsh-proxy-nic/run \
      /etc/s6-overlay/s6-rc.d/svc-sshd/run \
      /etc/s6-overlay/s6-rc.d/init-dsh-user/run \
      /etc/s6-overlay/s6-rc.d/init-dsh-user/reorder-passwd.sh

# ---------------------------------------------------------------------------
# 8) 运行期默认值
#    LC_ALL 必须显式设成 zh_CN.UTF-8：基座 ENV 里是 en_US.UTF-8，
#    不覆盖的话 LANG 会被它压住。
#    PIXELFLUX_WAYLAND=false 锁 X11（无 GPU 机器上 Wayland 合成器只会抢 CPU）。
#    START_DOCKER=false 关掉基座默认开启的 dind。
# ---------------------------------------------------------------------------
ENV LANG=zh_CN.UTF-8 \
    DESKTOP_USER=${DESKTOP_USER} \
    LANGUAGE=zh_CN:zh \
    LC_ALL=zh_CN.UTF-8 \
    DSH_HOME=/config/.dsh \
    DSH_PORT=3080 \
    CUSTOM_HTTPS_PORT=3180 \
    PIXELFLUX_WAYLAND=false \
    START_DOCKER=false

EXPOSE 22 3080 3081 3180
