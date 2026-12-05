#!/bin/bash
# 只测桌面栈：debootstrap 一个 armhf 最小系统 + 装 xterm/openbox/xfonts，
# 用 Xvfb + qemu 真跑一遍，定位 xterm 为什么在平板上一闪就没了。
set -e
RFS=/tmp/rfs
rm -rf "$RFS"
mkdir -p "$RFS"

echo "==> debootstrap (armhf minbase)"
debootstrap --arch=armhf --variant=minbase --foreign bookworm "$RFS" http://deb.debian.org/debian
cp /usr/bin/qemu-arm-static "$RFS/usr/bin/"
chroot "$RFS" /debootstrap/debootstrap --second-stage

mount --bind /dev "$RFS/dev"
mount --bind /proc "$RFS/proc"
mount --bind /sys "$RFS/sys"
mount --bind /tmp "$RFS/tmp"
mkdir -p "$RFS/dev/pts"
mount -t devpts devpts "$RFS/dev/pts"

chroot "$RFS" bash -c '
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y --no-install-recommends \
    xterm xfonts-base xfonts-75dpi openbox xinit fontconfig \
    x11-xserver-utils >/dev/null 2>&1
  fc-cache -f >/dev/null 2>&1 || true
'

Xvfb :99 -screen 0 800x480x16 >/tmp/xvfb.log 2>&1 &
sleep 2

chroot "$RFS" bash -c '
  export DISPLAY=:99 HOME=/root PATH=/usr/bin:/bin:/usr/sbin:/sbin
  echo "=== misc 位图字体 ==="
  ls /usr/share/fonts/X11/misc/ 2>&1 | head -5
  echo "=== fc-list 数量 ==="
  fc-list 2>/tmp/fcerr | wc -l
  echo "--- fc-list 报错(若有) ---"; head -5 /tmp/fcerr 2>/dev/null

  echo "=== xterm -fn fixed (位图字体，无 fontconfig 依赖) ==="
  xterm -fn fixed -geometry 40x10 2>/tmp/xt_fixed.log &
  P=$!; sleep 4
  if kill -0 $P 2>/dev/null; then echo "FIXED_RUNNING"; else echo "FIXED_DEAD"; cat /tmp/xt_fixed.log; fi

  echo "=== xterm -fa DejaVu Sans Mono (Xft/fontconfig) ==="
  xterm -fa "DejaVu Sans Mono" -geometry 40x10 2>/tmp/xt_fa.log &
  Q=$!; sleep 4
  if kill -0 $Q 2>/dev/null; then echo "FA_RUNNING"; else echo "FA_DEAD"; cat /tmp/xt_fa.log; fi

  echo "=== openbox ==="
  openbox --sm-disable >/tmp/ob.log 2>&1 &
  O=$!; sleep 3
  if kill -0 $O 2>/dev/null; then echo "OPENBOX_RUNNING"; else echo "OPENBOX_DEAD"; cat /tmp/ob.log; fi
'
echo "==> DONE"
