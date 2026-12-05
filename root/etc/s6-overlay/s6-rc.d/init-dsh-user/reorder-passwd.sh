#!/bin/sh
# 让 uid 911 的「显示名」是 $DESKTOP_USER 而不是 abc。
#
# 原理：whoami / id -un / 桌面面板的用户名都走 getpwuid()，
# 而 NSS 的 files 后端按 /etc/passwd 顺序返回第一个匹配项。
# 所以只要把 $DESKTOP_USER 那条排在 abc 之前即可，两个条目的 uid 仍然都是 911，
# 文件属主、权限、基座的上游脚本（s6-setuidgid abc / chown abc:abc）全都不受影响。
#
# 注意：init-adduser 与 usermod 会重写 /etc/passwd，可能在启动时把顺序改回去，
# 所以这个脚本要在那些调用之后、每次启动都跑一遍。
set -eu

: "${DESKTOP_USER:=user}"

TMP="$(mktemp)"
awk -F: -v u="${DESKTOP_USER}" '
  $1 == "abc" { abc = $0; next }
  $1 == u     { sul = $0; next }
  { print }
  END {
    if (abc != "") {
      if (sul != "") print sul
      print abc
    } else if (sul != "") {
      print sul
    }
  }
' /etc/passwd > "$TMP"

# 校验：行数不能变，两个条目都还在，否则放弃写入
before=$(wc -l < /etc/passwd)
after=$(wc -l < "$TMP")
if [ "$before" != "$after" ] || ! grep -q "^${DESKTOP_USER}:" "$TMP" || ! grep -q '^abc:' "$TMP"; then
  echo "reorder-passwd: 校验失败（user=$DESKTOP_USER before=$before after=$after），保持原样" >&2
  rm -f "$TMP"
  exit 0
fi

cat "$TMP" > /etc/passwd
rm -f "$TMP"
chmod 0644 /etc/passwd
