# 同上，覆盖 bash/sh 的登录 shell（ssh root@... 默认走 bash -l 时也生效）
export LANG="${LANG:-zh_CN.UTF-8}"
export LC_ALL="${LC_ALL:-zh_CN.UTF-8}"
export LANGUAGE="${LANGUAGE:-zh_CN:zh}"
