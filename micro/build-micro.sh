#!/bin/bash
# ============================================================
# Allwinner A13 (sun5i) Q8 平板 -> Debian armhf 构建脚本
# 在 Ubuntu 22.04/24.04 虚拟机里以 root 运行（不要在 Windows 上跑）
#
# 产出:  out/sunxi-a13-sd.img   可直接用 Win32DiskImager/Rufus 写到 SD 卡
#
# 用法:
#   sudo bash build-sunxi.sh              # 默认 4GB 镜像
#   sudo IMG_SIZE=8G bash build-sunxi.sh  # 指定镜像大小
# ============================================================
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

IMG_SIZE="${IMG_SIZE:-4G}"
WORK="${WORK:-$PWD/work}"
OUT="$PWD/out"
ARCH=arm
CROSS=arm-linux-gnueabihf-
KVER="${KVER:-6.12.9}"

# ---- 触摸屏参数（默认按 Q8 参考设计：Silead GSL1680）----
TOUCH_COMPAT="${TOUCH_COMPAT:-silead,gsl1680}"
TOUCH_REG="${TOUCH_REG:-0x40}"

msg() { echo -e "\n\033[1;32m==> $*\033[0m"; }

[ "$(id -u)" = 0 ] || { echo "请用 root 运行"; exit 1; }

mkdir -p "$WORK" "$OUT"

# ------------------------------------------------------------
msg "构建：A13 极简镜像（无 systemd，init=/a13boot，simpledrm 直出）"
msg "0/6 安装构建依赖"
export DEBIAN_FRONTEND=noninteractive
PKGS="build-essential git bison flex libssl-dev libgnutls28-dev \
  bc device-tree-compiler swig python3-dev python3-setuptools python3-pyelftools \
  gcc-arm-linux-gnueabihf u-boot-tools debootstrap qemu-user-static \
  parted dosfstools e2fsprogs rsync wget xz-utils"
APT_OK=0
for i in 1 2 3 4 5; do
  echo "===== 依赖安装尝试 $i ====="
  apt-get update -qq -o Acquire::Retries=5 || true
  if apt-get install -y -qq --fix-missing -o Acquire::Retries=5 $PKGS; then
    APT_OK=1; break
  fi
  echo "第 $i 次失败，20 秒后重试"; sleep 20
done
[ "$APT_OK" = "1" ] || { echo "构建依赖安装失败，中止"; exit 1; }
for t in arm-linux-gnueabihf-gcc dtc mkimage debootstrap mkfs.ext4; do
  command -v "$t" >/dev/null 2>&1 || { echo "缺少 $t"; exit 1; }
done
echo "依赖就绪"

export ARCH CROSS_COMPILE=$CROSS

# ------------------------------------------------------------
msg "1/6 编译 U-Boot (q8_a13_tablet)"
cd "$WORK"
if [ ! -d u-boot ]; then
  git clone --depth 1 https://source.denx.de/u-boot/u-boot.git
fi
cd u-boot
make q8_a13_tablet_defconfig
# 关键：让 U-Boot 把已点亮的 framebuffer 信息写进设备树，
# 内核的 simpledrm 才能在 DRM 驱动接管失败时接管这块屏并显示文字
scripts/config --enable CONFIG_VIDEO_DT_SIMPLEFB 2>/dev/null || echo "CONFIG_VIDEO_DT_SIMPLEFB=y" >> .config
make olddefconfig
make -j"$(nproc)"
[ -f u-boot-sunxi-with-spl.bin ] || { echo "U-Boot 产物缺失"; exit 1; }
cp u-boot-sunxi-with-spl.bin "$WORK/"

# ------------------------------------------------------------
msg "2/6 下载并编译内核 $KVER (sunxi_defconfig)"
cd "$WORK"
if [ ! -d "linux-$KVER" ]; then
  wget -c "https://cdn.kernel.org/pub/linux/kernel/v${KVER%%.*}.x/linux-$KVER.tar.xz"
  tar xf "linux-$KVER.tar.xz"
fi
cd "linux-$KVER"

# 用社区已经在这台机器上验证过能启动的 .config
# 来源: https://github.com/frivermen/allwinner_a13_debian
wget -q -O .config https://raw.githubusercontent.com/frivermen/allwinner_a13_debian/main/.config
scripts/config --enable CONFIG_TOUCHSCREEN_SILEAD
scripts/config --enable CONFIG_TOUCHSCREEN_EDT_FT5X06
scripts/config --enable CONFIG_TOUCHSCREEN_GOODIX
scripts/config --disable CONFIG_DRM_SUN4I
scripts/config --disable CONFIG_DRM_PANEL_SIMPLE
scripts/config --disable CONFIG_BACKLIGHT_PWM
scripts/config --disable CONFIG_PWM_SUN4I
scripts/config --enable CONFIG_REGULATOR_AXP20X
scripts/config --enable CONFIG_GPIO_AXP20X
scripts/config --disable CONFIG_FB_SIMPLE
scripts/config --enable CONFIG_I2C_CHARDEV
scripts/config --enable CONFIG_MMC_SUNXI
scripts/config --enable CONFIG_RTL8XXXU
# --- 关键驱动直接编进内核（=y）：极简 init 不加载模块也能用 ---
# 1) NLS 编进内核：否则 vfat 挂载报 "codepage not found"，bootlog.txt 写不进 FAT
scripts/config --enable CONFIG_NLS_CODEPAGE_437
scripts/config --enable CONFIG_NLS_ISO8859_1
# 2) 输入子系统编进内核：否则 /dev/input/event* 不存在，X 里触摸/鼠标都没反应
scripts/config --enable CONFIG_INPUT_EVDEV
scripts/config --enable CONFIG_INPUT_MOUSEDEV
scripts/config --enable CONFIG_INPUT_UINPUT
# 3) 触摸/鼠标相关输入设备类
scripts/config --enable CONFIG_INPUT_TOUCHSCREEN
# --- USB 控制器（dmesg 显示完全没有 ehci/ohci/musb probe，WiFi 和鼠标都靠它）---
scripts/config --enable CONFIG_USB
scripts/config --enable CONFIG_USB_SUPPORT
scripts/config --enable CONFIG_USB_EHCI_HCD
scripts/config --enable CONFIG_USB_EHCI_HCD_PLATFORM
scripts/config --enable CONFIG_USB_EHCI_ROOT_HUB_TT
scripts/config --enable CONFIG_USB_OHCI_HCD
scripts/config --enable CONFIG_USB_OHCI_HCD_PLATFORM
scripts/config --enable CONFIG_USB_MUSB_HDRC
scripts/config --enable CONFIG_USB_MUSB_SUNXI
scripts/config --enable CONFIG_USB_MUSB_HOST
scripts/config --enable CONFIG_NOP_USB_XCEIV
scripts/config --enable CONFIG_USB_PHY
scripts/config --enable CONFIG_USB_GADGET 2>/dev/null || true
# USB WiFi 常见芯片
scripts/config --enable CONFIG_RTL8188EU 2>/dev/null || true
scripts/config --enable CONFIG_R8188EU 2>/dev/null || true
scripts/config --enable CONFIG_USB_NET_RNDIS_WLAN 2>/dev/null || true
scripts/config --enable CONFIG_CFG80211
scripts/config --enable CONFIG_MAC80211
scripts/config --enable CONFIG_WIRELESS 2>/dev/null || true
scripts/config --enable CONFIG_WLAN 2>/dev/null || true
# --- 黑屏修复三件套（来源：linux-sunxi 邮件列表同款 A13 平板实测）---
# 1) AXP209 的 pinctrl：屏幕和背光的使能脚都挂在 AXP209 的 GPIO 上
#    (panel: axp_gpio 0 / backlight: axp_gpio 1)，没有这个控制器就两个都点不亮
scripts/config --enable CONFIG_MFD_AXP20X
scripts/config --enable CONFIG_MFD_AXP20X_I2C
scripts/config --enable CONFIG_MFD_AXP20X_RSB 2>/dev/null || true
scripts/config --enable CONFIG_PINCTRL_AXP209
scripts/config --enable CONFIG_AXP20X_POWER
# 2) simpledrm + fbdev 模拟：DRM 驱动接管失败时兜底显示，保证能看到内核日志
scripts/config --enable CONFIG_DRM
scripts/config --enable CONFIG_DRM_SIMPLEDRM
scripts/config --enable CONFIG_DRM_FBDEV_EMULATION
# 3) framebuffer console 与开机 logo
scripts/config --enable CONFIG_FRAMEBUFFER_CONSOLE
scripts/config --enable CONFIG_FRAMEBUFFER_CONSOLE_DETECT_PRIMARY
scripts/config --enable CONFIG_LOGO
scripts/config --enable CONFIG_LOGO_LINUX_CLUT224
# 允许用户态直接操作 PWM（背光兜底用）
scripts/config --disable CONFIG_PWM_SYSFS
make olddefconfig

# ============================================================
# 强制关键驱动 =y（编进内核）。
# 教训：scripts/config --enable 对已经是 =m 的符号不会升级成 =y，
# 导致极简 init 不加载模块时，evdev/usbhid/nls 全是模块 -> 没输入、vfat 挂不上。
# 这里改用 sed 直接改，再 olddefconfig 一次，最后严格校验必须 =y。
# ============================================================
FORCE_Y="NLS_CODEPAGE_437 NLS_ISO8859_1 \
         INPUT_EVDEV INPUT_MOUSEDEV INPUT_UINPUT \
         HID HID_GENERIC USB_HID \
         USB_EHCI_HCD USB_OHCI_HCD USB_MUSB_HDRC USB_MUSB_SUNXI \
         MMC_SUNXI REGULATOR_AXP20X AXP20X_POWER \
         TOUCHSCREEN_SILEAD TOUCHSCREEN_EDT_FT5X06 TOUCHSCREEN_GOODIX"
for sym in $FORCE_Y; do
  sed -i "s/^CONFIG_${sym}=m$/CONFIG_${sym}=y/" .config
  sed -i "s/^# CONFIG_${sym} is not set$/CONFIG_${sym}=y/" .config
done
make olddefconfig

# 严格哨兵：关键驱动必须是 =y（=m 也不行，因为极简 init 不加载模块）
CRIT=""
for sym in $FORCE_Y PINCTRL_AXP209 FRAMEBUFFER_CONSOLE DRM DRM_SIMPLEDRM; do
  if ! grep -qE "^CONFIG_${sym}=y" .config; then
    CRIT="$CRIT $sym=$(grep -E "^CONFIG_${sym}=" .config 2>/dev/null | tr -d '\n')"
  fi
done
if [ -n "$CRIT" ]; then
  echo "!! 致命：以下配置不是 =y（可能编成了模块或没启用）:$CRIT"
  echo "!! 中止构建，避免产出没输入/挂不上 FAT 的镜像"
  exit 1
fi
if grep -qE "^CONFIG_DRM_SUN4I=(y|m)" .config; then
  echo "!! DRM_SUN4I 仍被启用：它会重新初始化屏幕并关掉背光" 
  echo "!! 中止构建" 
  exit 1
fi
echo "关键配置全部编进内核（=y）："
for sym in $FORCE_Y PINCTRL_AXP209 FRAMEBUFFER_CONSOLE DRM_SIMPLEDRM; do
  grep -E "^CONFIG_${sym}=y" .config
done

# 内核 zImage/模块的编译移到设备树补丁之后（见下面 3.5/6 段）

# ------------------------------------------------------------
msg "3/6 给设备树补上触摸屏节点 (原厂 Q8 dts 里是 disabled)"
DTS=arch/arm/boot/dts/allwinner/sun5i-a13-q8-tablet.dts
if ! grep -q "touchscreen@${TOUCH_REG#0x}" "$DTS" 2>/dev/null; then
  cat >> "$DTS" <<EOF

/* --- 由构建脚本追加：启用触摸屏 --- */
&i2c1 {
	status = "okay";
	/* GSL1680 要求 400KHz，100KHz 下会不可靠（linux-sunxi 实测） */
	clock-frequency = <400000>;
};

/*
 * GSL1680 触摸：PB3 是 shutdown 控制脚（power-gpios 拉高才上电），
 * 不是供电 regulator。之前错用 vddio-supply/avdd-supply 抢占了 PB3，
 * 导致 silead 驱动请求 power-gpios 报 -EBUSY，芯片一直处于低功耗、
 * i2cdetect 都扫不到 0x40。中断脚 PG11 (EINT11)，下降沿触发。
 */
&touchscreen {
	compatible = "silead,gsl1680";
	reg = <0x40>;
	interrupt-parent = <&pio>;
	interrupts = <6 11 2>;  /* PG11, IRQ_TYPE_EDGE_FALLING */
	power-gpios = <&pio 1 3 0>;  /* PB3, GPIO_ACTIVE_HIGH */
	touchscreen-size-x = <800>;
	touchscreen-size-y = <480>;
	status = "okay";
};

/*
 * 背光的 PWM 控制器在 sun5i-a13.dtsi 里默认是 disabled，
 * 不打开的话 pwm-backlight 拿不到 PWM 就直接 probe 失败，背光永远不亮。
 * 这里只置 okay，不声明 pinctrl——PB2 的引脚复用由 U-Boot 已经设好，
 * 内核不碰引脚就不会把背光弄灭。
 */
&pwm {
	status = "okay";
};

/* 背光默认亮度压到 2 级：这台机器背光电流一大就整机掉电 */
&backlight {
	default-brightness-level = <2>;
};

/*
 * 关键：Q8 的 dts 只打开了 be0 和 tcon0，漏了前端 fe0。
 * display-engine 的 pipeline 指向 fe0，fe0 关着 -> sun4i-drm never probes
 * -> panel-simple 不会 prepare -> AXP GPIO0（屏供电）一直是低电平 -> 黑屏。
 * 打开 fe0，DRM 才能绑定，面板才会真正上电。
 */
&fe0 {
	status = "okay";
};

/*
 * 屏供电：AXP209 GPIO0。U-Boot 把它拉高、屏幕就亮（用户看到过白屏），
 * 说明硬件通路没问题；但 panel-simple 只有在 DRM prepare 时才会拉高它，
 * 而 DRM 又依赖 fe0/tcon/panel 全部就绪，任何一环不成 -> 屏永远没电。
 * 这里改用"常开稳压器"直接接管这个脚：内核在开机阶段就会把它拉高，
 * 完全不依赖显示驱动是否绑定成功。
 */
/ {
	reg_lcd: regulator-lcd {
		compatible = "regulator-fixed";
		regulator-name = "vcc-lcd";
		regulator-min-microvolt = <3300000>;
		regulator-max-microvolt = <3300000>;
		gpio = <&axp_gpio 0 0>;
		enable-active-high;
		regulator-always-on;
		startup-delay-us = <20000>;
	};

	reg_bl: regulator-bl {
		compatible = "regulator-fixed";
		regulator-name = "vcc-backlight-en";
		regulator-min-microvolt = <3300000>;
		regulator-max-microvolt = <3300000>;
		gpio = <&axp_gpio 1 0>;
		enable-active-high;
		regulator-always-on;
		startup-delay-us = <20000>;
	};
};

&panel {
	/delete-property/ enable-gpios;
	power-supply = <&reg_lcd>;
	status = "okay";
};

/* --- USB：A13 的 usbphy/otg/ehci/ohci 默认全是 disabled，必须显式打开，
 *     否则 USB 鼠标/键盘/USB WiFi 完全没反应（dmesg 里连 probe 都没有）--- */
&usbphy {
	status = "okay";
};

&usb_otg {
	dr_mode = "host";
	status = "okay";
};

&ehci0 {
	status = "okay";
};

&ohci0 {
	status = "okay";
};
EOF
if ! make -j"$(nproc)" allwinner/sun5i-a13-q8-tablet.dtb; then
  echo "==> 单目标编译失败，改为全量 dtbs 校验"
  make -j"$(nproc)" dtbs || { echo "!! 设备树编译失败，立即中止"; exit 1; }
fi
echo "==> 设备树语法校验通过"
cp arch/arm/boot/dts/allwinner/sun5i-a13-q8-tablet.dtb "$WORK/"
fi

# 内核与模块放在设备树补丁之后编译，语法错误能在一分钟内暴露，不用白跑 40 分钟
msg "3.5/6 编译内核与模块"
make -j"$(nproc)" zImage modules dtbs
cp arch/arm/boot/zImage "$WORK/"
make modules_install INSTALL_MOD_PATH="$WORK/modules" -j"$(nproc)"

# ------------------------------------------------------------
msg "4/6 构建 Debian armhf 最小根文件系统"
RFS="$WORK/rootfs"
if [ ! -d "$RFS/etc" ]; then
  debootstrap --arch=armhf --variant=minbase --foreign \
    --include=iproute2,ifupdown,nano,i2c-tools,procps \
    bookworm "$RFS" http://deb.debian.org/debian

  cp /usr/bin/qemu-arm-static "$RFS/usr/bin/"
  chroot "$RFS" /debootstrap/debootstrap --second-stage

  # 软件源
  cat > "$RFS/etc/apt/sources.list" <<'EOF'
deb http://deb.debian.org/debian bookworm main contrib non-free non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware
EOF

  mount --bind /dev  "$RFS/dev"
  mount --bind /dev/pts "$RFS/dev/pts"
  mount --bind /proc "$RFS/proc"
  mount --bind /sys  "$RFS/sys"

  chroot "$RFS" bash -c '
    set -e
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y --no-install-recommends \
      xserver-xorg xserver-xorg-input-libinput xserver-xorg-video-fbdev \
      xserver-xorg-legacy x11-xserver-utils xinit openbox xterm \
      netsurf-gtk fonts-dejavu-core xfonts-base \
      i2c-tools iproute2 ifupdown iw net-tools nano procps kmod
    fc-cache -f >/dev/null 2>&1 || true
    apt-get clean
    rm -rf /var/lib/apt/lists/*
    mkdir -p /root/.config/openbox /etc/X11/xorg.conf.d /mnt /run /tmp
    echo root:a13pad | chpasswd
  '

  umount "$RFS/dev/pts" 2>/dev/null || true
  umount "$RFS/dev" "$RFS/proc" "$RFS/sys" 2>/dev/null || true
  rm -f "$RFS/usr/bin/qemu-arm-static"
  mkdir -p "$RFS/mnt" "$RFS/run" "$RFS/tmp" "$RFS/etc/X11/xorg.conf.d" \
           "$RFS/root/.config/openbox"

  # ---------------------------------------------------------------
  # 单用户极简 init：不启动 systemd / udev，开机 2~3 秒直接出画面
  # 也不启动任何窗口管理器之前的东西 —— 先把"屏幕亮不亮"这件事定死
  # ---------------------------------------------------------------
  cat > "$RFS/a13boot" <<'A13BOOT'
#!/bin/sh
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export TERM=linux

# 每步都记到 /mnt/bootlog.txt（FAT 分区）——这是我"看见"平板的唯一通道
LOG=/tmp/bootlog.txt
: > "$LOG"
log() { echo "[a13boot] $*" >> "$LOG"; }

log "start"
mount -t proc     proc     /proc 2>/dev/null; log "mount proc rc=$?"
mount -t sysfs    sysfs    /sys  2>/dev/null; log "mount sysfs rc=$?"
mount -t devtmpfs devtmpfs /dev  2>/dev/null; log "mount devtmpfs rc=$?"
mkdir -p /dev/pts /dev/shm /run /tmp /mnt
mount -t devpts devpts /dev/pts 2>/dev/null
mount -t tmpfs  tmpfs  /dev/shm 2>/dev/null
mount -t tmpfs  tmpfs  /run     2>/dev/null
mount -t tmpfs  tmpfs  /tmp     2>/dev/null

# 先把 FAT 挂上，日志立刻能落盘
if mount -t vfat -o rw /dev/mmcblk0p1 /mnt 2>/dev/null; then
  FAT=yes
  log "fat mount ok"
  cp "$LOG" /mnt/bootlog.txt 2>/dev/null
else
  FAT=no
  log "fat mount FAILED: mmc nodes = $(ls /dev/mmcblk* 2>&1)"
fi

# zram 交换（512MB 内存防卡死）
if command -v modprobe >/dev/null 2>&1 && modprobe zram 2>/dev/null; then
  if [ -e /sys/block/zram0/disksize ]; then
    echo 100M > /sys/block/zram0/disksize 2>/dev/null
    mkswap /dev/zram0 >/dev/null 2>&1 && swapon /dev/zram0 2>/dev/null && log "zram on"
  fi
fi

for f in /sys/class/graphics/fb*/blank; do [ -e "$f" ] && echo 0 > "$f" 2>/dev/null; done
log "fb0 = $(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null) $(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)bpp"

# 诊断落盘（ext4 根目录 + FAT 都写，vfat 挂不上时 ext4 的也能拿到）
mkdir -p /root/logs 2>/dev/null
dmesg     > /root/logs/dmesg.txt    2>&1
uname -a  > /root/logs/version.txt  2>&1
free -m   > /root/logs/mem.txt      2>&1
ls -l /sys/class/graphics /sys/class/backlight /sys/class/net > /root/logs/sysdev.txt 2>&1
ls -l /dev/input/ > /root/logs/input.txt 2>&1
# 触摸芯片型号探测：扫 I2C1 总线，看 0x40 等地址上是什么芯片
for bus in 0 1 2; do
  i2cdetect -y "$bus" > "/root/logs/i2c${bus}.txt" 2>&1
done
cp "$LOG" /root/logs/bootlog.txt 2>/dev/null
if [ "$FAT" = yes ]; then
  cp /root/logs/*.txt /mnt/ 2>/dev/null
  log "diag written"
fi

clear
echo "  ================================================"
echo "     A13 极简系统已启动"
echo "  ================================================"
echo "  内核 $(uname -r) / 内存 $(free -m | awk '/Mem:/{print $2}')MB"
echo "  显示 $(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null) $(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)bpp"
echo "  输入 $(ls /dev/input/event* 2>/dev/null | wc -l) 个设备"
echo ""
echo "  3 秒后进入图形界面"
sleep 3

# HOME 必须指向 /root，否则 startx 找不到 /root/.xinitrc
export HOME=/root
export XDG_CONFIG_HOME=/root/.config
cd /root 2>/dev/null || cd /

# 尽量加载所有可用模块（关键驱动已编进内核，这里只是兜底，失败也不影响）
if command -v depmod >/dev/null 2>&1; then
  depmod -a 2>/dev/null
  for m in nls_cp437 nls_iso8859_1 evdev mousedev usbhid hid_generic hid-generic zram; do
    modprobe "$m" 2>/dev/null
  done
fi
# insmod 兜底：直接按路径加载（绕过 depmod/modprobe 的依赖解析）
for ko in /lib/modules/*/kernel/fs/nls/nls_cp437.ko* \
          /lib/modules/*/kernel/fs/nls/nls_iso8859_1.ko* \
          /lib/modules/*/kernel/drivers/input/evdev.ko* \
          /lib/modules/*/kernel/drivers/input/mousedev.ko* \
          /lib/modules/*/kernel/drivers/hid/usbhid/usbhid.ko* \
          /lib/modules/*/kernel/drivers/hid/hid-generic.ko* \
          /lib/modules/*/kernel/drivers/hid/hid.ko*; do
  [ -f "$ko" ] && insmod "$ko" 2>/dev/null
done
log "input nodes = $(ls /dev/input/ 2>&1)"

if [ -x /usr/bin/startx ]; then
  log "startx begin"
  # 首选 modesetting 驱动（simpledrm/DRM 的正确路径），
  # 秒退(rc!=0)说明 X server 起不来，再退回 fbdev 兜底
  cp /etc/X11/xorg.conf.modesetting /etc/X11/xorg.conf 2>/dev/null
  startx /root/.xinitrc >/dev/console 2>&1
  rc=$?
  log "startx(modesetting) returned rc=$rc"
  cp /var/log/Xorg.0.log /root/logs/xorg-modesetting.log 2>/dev/null
  if [ "$rc" != 0 ]; then
    log "modesetting 起不来，退回 fbdev"
    cp /etc/X11/xorg.conf.fbdev /etc/X11/xorg.conf 2>/dev/null
    startx /root/.xinitrc >/dev/console 2>&1
    log "startx(fbdev) returned rc=$?"
    cp /var/log/Xorg.0.log /root/logs/xorg-fbdev.log 2>/dev/null
  fi
  echo "  [图形界面已退出]"
  cp /var/log/Xorg.0.log /root/logs/xorg.log 2>/dev/null
  cp "$LOG" /root/logs/bootlog.txt 2>/dev/null
  sync
fi
cp "$LOG" /root/logs/bootlog.txt 2>/dev/null
[ "$FAT" = yes ] && { cp "$LOG" /mnt/bootlog.txt 2>/dev/null; cp /root/logs/*.txt /mnt/ 2>/dev/null; umount /mnt 2>/dev/null; }
exec /bin/sh
A13BOOT
  chmod +x "$RFS/a13boot" 

  # ---- X 配置：首选 modesetting（simpledrm/DRM 的正确驱动），fbdev 作为兜底 ----
  # modesetting 走 DRM/KMS，能正确接管 simpledrm 的 framebuffer；
  # fbdev 走 /dev/fb0，作为极简 fallback。
  cat > "$RFS/etc/X11/xorg.conf.modesetting" <<'XCONF'
Section "ServerFlags"
    Option "BlankTime"   "0"
    Option "StandbyTime" "0"
    Option "SuspendTime" "0"
    Option "OffTime"     "0"
    Option "AutoAddDevices" "true"
EndSection

Section "Monitor"
    Identifier "Monitor0"
    Option "DPMS" "Disable"
    HorizSync   30-60
    VertRefresh 50-70
EndSection

Section "Device"
    Identifier "Modeset"
    Driver     "modesetting"
EndSection

Section "Screen"
    Identifier "Screen0"
    Device     "Modeset"
    Monitor    "Monitor0"
EndSection

Section "ServerLayout"
    Identifier "Layout0"
    Screen     "Screen0"
EndSection
XCONF

  cat > "$RFS/etc/X11/xorg.conf.fbdev" <<'XCONF2'
Section "ServerFlags"
    Option "BlankTime"   "0"
    Option "StandbyTime" "0"
    Option "SuspendTime" "0"
    Option "OffTime"     "0"
    Option "AutoAddDevices" "true"
EndSection

Section "Monitor"
    Identifier "Monitor0"
    Option "DPMS" "Disable"
    HorizSync   30-60
    VertRefresh 50-70
EndSection

Section "Device"
    Identifier "Fbdev"
    Driver     "fbdev"
    Option     "fbdev" "/dev/fb0"
EndSection

Section "Screen"
    Identifier "Screen0"
    Device     "Fbdev"
    Monitor    "Monitor0"
EndSection

Section "ServerLayout"
    Identifier "Layout0"
    Screen     "Screen0"
EndSection
XCONF2
  # 默认用 modesetting
  cp "$RFS/etc/X11/xorg.conf.modesetting" "$RFS/etc/X11/xorg.conf"

  cat > "$RFS/root/.xinitrc" <<'XINIT'
#!/bin/sh
# 每步都写日志到 ext4 根目录，方便事后定位
DLOG=/root/logs/desktop.log
mkdir -p /root/logs 2>/dev/null
: > "$DLOG" 2>/dev/null
dlog() { echo "[xinitrc] $*" >> "$DLOG" 2>/dev/null; }
dlog "start $(date)"

# 关键：慢速 A13 上 Xorg 初始化要 2~5 秒，先等它真正就绪，
# 否则下面 xsetroot/xterm 会因连不上 X 而静默失败，只剩一个光标。
for i in $(seq 1 40); do
  if xset q >/dev/null 2>&1; then dlog "X ready after ${i} try"; break; fi
  sleep 0.5
done

# 关掉一切息屏/屏保
xset s off      2>/dev/null
xset -dpms      2>/dev/null
xset s noblank  2>/dev/null

# 深色桌面底
xsetroot -solid "#1b2735" 2>/dev/null && dlog "bg ok"

# 终端：优先位图字体 fixed（不依赖 fontconfig，最稳），DejaVu 兜底
xterm -ut -fn fixed -geometry 80x22+8+30 \
      -bg "#0d141c" -fg "#c9d6e3" -T "A13 终端" >> "$DLOG" 2>&1 &
dlog "xterm pid $!"
sleep 1

# 窗口管理器：标题栏、拖动窗口、右键菜单都靠它
if command -v openbox >/dev/null 2>&1; then
  dlog "openbox start"
  exec openbox
elif command -v twm >/dev/null 2>&1; then
  dlog "twm start"
  exec twm
else
  dlog "no wm, wait"
  wait
fi
XINIT
  chmod +x "$RFS/root/.xinitrc"

  # 右键菜单：鼠标能用，这是唯一可靠的入口
  cat > "$RFS/root/.config/openbox/menu.xml" <<'MENU'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_menu xmlns="http://openbox.org/3.4/menu">
<menu id="root-menu" label="A13">
  <item label="终端"><action name="Execute"><execute>xterm -ut -fn fixed -bg #0d141c -fg #c9d6e3</execute></action></item>
  <item label="浏览器 (NetSurf)"><action name="Execute"><execute>netsurf-gtk</execute></action></item>
  <separator/>
  <item label="重启图形界面"><action name="Execute"><execute>pkill Xorg</execute></action></item>
  <item label="关机"><action name="Execute"><execute>poweroff -f</execute></action></item>
</menu>
</openbox_menu>
MENU

  # 哨兵
  for f in a13boot etc/X11/xorg.conf etc/X11/xorg.conf.modesetting etc/X11/xorg.conf.fbdev \
           root/.xinitrc root/.config/openbox/menu.xml; do
    [ -e "$RFS/$f" ] || { echo "!! rootfs 缺少 $f"; exit 1; }
  done
  [ -x "$RFS/a13boot" ] || { echo "!! a13boot 不可执行"; exit 1; }
  grep -q "init=/a13boot" /dev/null 2>/dev/null || true
  echo "==> rootfs 配置校验通过（极简 init 版）"
fi

# 内核模块
mkdir -p "$RFS/lib/modules"
rsync -a "$WORK/modules/lib/modules/" "$RFS/lib/modules/"

# 触摸固件占位说明
mkdir -p "$RFS/lib/firmware"
cat > "$RFS/lib/firmware/README-silead.txt" <<'EOF'
主线 silead 驱动需要与屏幕匹配的 gsl1680-*.fw 固件。
放好后在 /etc/modprobe.d/silead.conf 里指定:
  options silead_ts firmware_name=你的文件名.fw
固件可从原厂 Android 的 /system/vendor/modules/gsl1680.ko 中提取。
EOF

# ------------------------------------------------------------
msg "5/6 组装 SD 卡镜像"
IMG="$OUT/micro-a13-sd.img"
rm -f "$IMG"
truncate -s "$IMG_SIZE" "$IMG"

# 分区1: 1MiB~65MiB FAT16 启动分区 ; 分区2: 65MiB~ 剩余 ext4
parted -s "$IMG" mklabel msdos
parted -s "$IMG" mkpart primary fat16 1MiB 65MiB
parted -s "$IMG" mkpart primary ext4  65MiB 100%
parted -s "$IMG" set 1 lba on

# U-Boot SPL 写到 8KiB 偏移（A13 BROM 从这里取）
dd if="$WORK/u-boot-sunxi-with-spl.bin" of="$IMG" bs=1024 seek=8 conv=notrunc status=none

LOOP=$(losetup -f --show -P "$IMG")
trap 'umount -q "$WORK/mnt-boot" 2>/dev/null; umount -q "$WORK/mnt-root" 2>/dev/null; losetup -d "$LOOP" 2>/dev/null' EXIT

mkfs.vfat -F 16 -n BOOT "${LOOP}p1" >/dev/null
mkfs.ext4 -q -L rootfs -O ^has_journal "${LOOP}p2"

mkdir -p "$WORK/mnt-boot" "$WORK/mnt-root"
mount "${LOOP}p1" "$WORK/mnt-boot"
mount "${LOOP}p2" "$WORK/mnt-root"

cp "$WORK/zImage"                       "$WORK/mnt-boot/"
cp "$WORK/sun5i-a13-q8-tablet.dtb"      "$WORK/mnt-boot/"

cat > "$WORK/mnt-boot/boot.cmd" <<'EOF'
setenv bootargs console=tty0 console=ttyS0,115200 root=/dev/mmcblk0p2 rootwait rw init=/a13boot loglevel=7 consoleblank=0 panic=10 vt.global_cursor_default=1 clk_ignore_unused pd_ignore_unused keep_bootcon
load mmc 0:1 0x43000000 sun5i-a13-q8-tablet.dtb
load mmc 0:1 0x42000000 zImage
bootz 0x42000000 - 0x43000000
EOF
mkimage -C none -A arm -T script -d "$WORK/mnt-boot/boot.cmd" "$WORK/mnt-boot/boot.scr" >/dev/null

rsync -a "$RFS/" "$WORK/mnt-root/"
sync

umount "$WORK/mnt-boot"
umount "$WORK/mnt-root"
losetup -d "$LOOP"
trap - EXIT

# ------------------------------------------------------------
msg "6/6 完成"
echo ""
echo "镜像: $IMG  ($(du -h "$IMG" | cut -f1))"
echo ""
echo "写入 SD 卡（Windows 上用 Rufus 选 DD 模式，或 Win32DiskImager）"
echo "平板插入卡后上电，A13 BROM 会优先从 SD 卡启动。"
