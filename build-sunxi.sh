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
scripts/config --enable CONFIG_DRM_SUN4I
scripts/config --enable CONFIG_DRM_PANEL_SIMPLE
scripts/config --enable CONFIG_BACKLIGHT_PWM
scripts/config --enable CONFIG_PWM_SUN4I
scripts/config --enable CONFIG_REGULATOR_AXP20X
scripts/config --enable CONFIG_GPIO_AXP20X
scripts/config --enable CONFIG_FB_SIMPLE
scripts/config --enable CONFIG_I2C_CHARDEV
scripts/config --enable CONFIG_MMC_SUNXI
scripts/config --enable CONFIG_RTL8XXXU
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
scripts/config --enable CONFIG_PWM_SYSFS
make olddefconfig

# 哨兵：确认关键配置真的落进 .config 了（否则编译一小时才发现白做）
CRIT=""
for sym in PINCTRL_AXP209 BACKLIGHT_PWM FRAMEBUFFER_CONSOLE DRM_SIMPLEDRM; do
  if ! grep -qE "^CONFIG_${sym}=(y|m)" .config; then CRIT="$CRIT $sym"; fi
done
if [ -n "$CRIT" ]; then
  echo "!! 致命：以下配置未生效:$CRIT"
  echo "!! 中止构建，避免产出一个必然黑屏的镜像"
  exit 1
fi
for sym in DRM_SUN4I DRM_FBDEV_EMULATION PWM_SUN4I DRM_PANEL_SIMPLE \
           REGULATOR_AXP20X AXP20X_POWER MMC_SUNXI TOUCHSCREEN_SILEAD; do
  grep -qE "^CONFIG_${sym}=(y|m)" .config || echo "   [警告] $sym 未生效"
done
echo "关键配置全部就绪"
grep -E "^CONFIG_(PINCTRL_AXP209|BACKLIGHT_PWM|FRAMEBUFFER_CONSOLE|DRM_SIMPLEDRM|DRM_SUN4I)=" .config

# 内核 zImage/模块的编译移到设备树补丁之后（见下面 3.5/6 段）

# ------------------------------------------------------------
msg "3/6 给设备树补上触摸屏节点 (原厂 Q8 dts 里是 disabled)"
DTS=arch/arm/boot/dts/allwinner/sun5i-a13-q8-tablet.dts
if ! grep -q "touchscreen@${TOUCH_REG#0x}" "$DTS" 2>/dev/null; then
  cat >> "$DTS" <<EOF

/* --- 由构建脚本追加：启用触摸屏 --- */
&i2c1 {
	status = "okay";
};

/* 触摸芯片供电：PB3 (pio 1, pin 3)，2.8V 常开。
 * silead 驱动只认 vddio-supply / avdd-supply，不认 power-gpios。 */
/ {
	reg_touch: regulator-touch {
		compatible = "regulator-fixed";
		regulator-name = "vdd-touch";
		regulator-min-microvolt = <2800000>;
		regulator-max-microvolt = <2800000>;
		gpio = <&pio 1 3 0>;
		enable-active-high;
		regulator-always-on;
		startup-delay-us = <10000>;
	};
};

&touchscreen {
	compatible = "$TOUCH_COMPAT";
	reg = <$TOUCH_REG>;
	firmware-name = "gsl1680-q8.fw";
	touchscreen-size-x = <800>;
	touchscreen-size-y = <480>;
	vddio-supply = <&reg_touch>;
	avdd-supply = <&reg_touch>;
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
};

&panel {
	/delete-property/ enable-gpios;
	power-supply = <&reg_lcd>;
	status = "okay";
};

/* --- micro-USB 从 OTG 改成 host，才能给外接鼠标/键盘供电 --- */
&usb_otg {
	dr_mode = "host";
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
    --include=systemd-sysv,udev,ifupdown,iproute2,openssh-server \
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
    # 桌面极简：Xorg + openbox + 轻量浏览器，不加 recommends 控制体积
    apt-get install -y --no-install-recommends \
      xserver-xorg xserver-xorg-input-libinput xserver-xorg-input-evdev \
      xserver-xorg-video-fbdev xserver-xorg-legacy x11-xserver-utils \
      xinit openbox obconf tint2 xterm \
      netsurf-gtk fonts-noto-cjk fonts-dejavu-core \
      wpasupplicant wireless-tools iw net-tools i2c-tools \
      sudo nano htop alsa-utils \
      firmware-realtek firmware-ralink
    apt-get clean
    rm -rf /var/lib/apt/lists/*

    # hostname / fstab / 自动登录到 X
    echo a13pad > /etc/hostname
    echo "127.0.0.1 localhost a13pad" > /etc/hosts
    cat > /etc/fstab <<FSTAB
/dev/mmcblk0p2  /      ext4  defaults,noatime,errors=remount-ro  0 1
proc            /proc  proc  defaults                              0 0
FSTAB

    # tty1 自动登录，给一个不需要键盘密码的文字控制台
    sed -i "s|^ExecStart=.*|ExecStart=-/sbin/agetty --autologin root --noclear %I \$TERM|" \
      /lib/systemd/system/getty@.service

    # 关键诊断：把内核日志和硬件探测结果写到 FAT 启动分区，Windows 上可直接读
    cat > /usr/local/bin/dumplog.sh <<"DLSH"
#!/bin/sh
mkdir -p /mnt/boot
mount -t vfat -o rw /dev/mmcblk0p1 /mnt/boot 2>/dev/null || exit 0
dmesg > /mnt/boot/dmesg.txt 2>&1
journalctl -b --no-pager > /mnt/boot/journal.txt 2>&1
cp /proc/mtd /mnt/boot/proc_mtd.txt 2>/dev/null
cp /proc/bus/input/devices /mnt/boot/input.txt 2>/dev/null
lsmod > /mnt/boot/modules.txt 2>&1
uname -a > /mnt/boot/version.txt 2>&1
ls -l /sys/class/net/ /sys/class/graphics/ > /mnt/boot/sysdev.txt 2>&1

# 背光 / PWM / GPIO / 时钟 全量快照（定位黑屏的关键证据）
{
  echo "===== backlight attrs ====="
  for b in /sys/class/backlight/*/; do
    [ -d "$b" ] || continue
    echo "dev: $b"
    for f in brightness actual_brightness max_brightness bl_power power type scale; do
      [ -f "$b/$f" ] && echo "  $f = $(cat "$b/$f" 2>/dev/null)"
    done
  done
  echo "===== pwm class ====="
  ls -l /sys/class/pwm/ 2>&1
  for p in /sys/class/pwm/pwmchip*/pwm*/*; do
    [ -f "$p" ] && echo "  $p = $(cat "$p" 2>/dev/null)"
  done
  echo "===== debugfs pwm ====="
  cat /sys/kernel/debug/pwm 2>&1
  echo "===== debugfs gpio ====="
  cat /sys/kernel/debug/gpio 2>&1
  echo "===== clk pwm/pll/hosc ====="
  grep -iE "pwm|pll6|hosc" /sys/kernel/debug/clk/clk_summary 2>&1
  echo "===== dmesg pwm/backlight ====="
  dmesg | grep -iE "pwm|backlight|bl_power" 2>&1
} > /mnt/boot/bl.txt 2>&1

{
  echo "===== usb dmesg ====="
  dmesg | grep -iE "usb|ehci|ohci|musb|dwc|vbus" 2>&1
  echo "===== usb devices ====="
  ls -l /sys/bus/usb/devices/ 2>&1
} > /mnt/boot/usb.txt 2>&1

{
  echo "===== i2c devices ====="
  ls -l /sys/bus/i2c/devices/ 2>&1
  echo "===== gpio dump ====="
  cat /sys/kernel/debug/gpio 2>&1
} > /mnt/boot/i2c.txt 2>&1

dmesg | grep -iE "touch|silead|gsl|goodix|ft5|gt9|i2c" > /mnt/boot/touch.txt 2>&1
dmesg | grep -iE "wlan|wifi|8188|8192|esp8089|8723|4330|xr819|sdio|mmc" > /mnt/boot/wifi.txt 2>&1
sync
umount /mnt/boot
DLSH
    chmod +x /usr/local/bin/dumplog.sh

    cat > /etc/systemd/system/dumplog.service <<"DLOG"
[Unit]
Description=Dump boot log to FAT boot partition
After=local-fs.target
[Service]
Type=oneshot
RemainAfterExit=yes
TimeoutStartSec=60
ExecStartPre=/bin/sleep 4
ExecStart=/usr/local/bin/dumplog.sh
[Install]
WantedBy=multi-user.target
DLOG
    mkdir -p /etc/systemd/system/multi-user.target.wants
    ln -sf /etc/systemd/system/dumplog.service /etc/systemd/system/multi-user.target.wants/dumplog.service

    # 强制点亮屏幕 + 背光（针对 pwm-backlight 在 A13 上误关背光的内核已知缺陷）
    # 点亮流程：屏供电(AXP GPIO0) + 背光使能(AXP GPIO1) + 背光 PWM 扫值
    # 点亮流程：屏供电(AXP GPIO0) + 背光使能(AXP GPIO1) + 低亮度常亮
    # 注意：这台机器背光电流一大就整机掉电（PMIC 保护），所以绝不高亮度、绝不扫值
    cat > /usr/local/bin/fixdisplay.sh <<"FDSH"
#!/bin/sh
# A13 Q8 平板点亮脚本（低功耗版）。结果写进 FAT 启动分区，Windows 上可直接读。
mkdir -p /mnt/fix
if mount -t vfat -o rw /dev/mmcblk0p1 /mnt/fix 2>/dev/null; then
  exec >>/mnt/fix/fixdisplay.log 2>&1
else
  exec >/dev/null 2>&1
fi

echo ""
echo "===== fixdisplay $(date) ====="

# 0) 解除 framebuffer 空白（不做白屏测试：白屏是全像素点亮，电流最大）
for f in /sys/class/graphics/fb*/blank; do
  [ -e "$f" ] && echo 0 > "$f"
done

# 1) 电源状态（判断是不是电池撑不住）
echo "--- power ---"
for ps in /sys/class/power_supply/*/; do
  [ -d "$ps" ] || continue
  n=$(cat "$ps/name" 2>/dev/null)
  echo "  $n type=$(cat "$ps/type" 2>/dev/null) online=$(cat "$ps/online" 2>/dev/null) status=$(cat "$ps/status" 2>/dev/null) capacity=$(cat "$ps/capacity" 2>/dev/null)"
  for f in voltage_now voltage_min_design current_now power_now health; do
    [ -f "$ps/$f" ] && echo "    $f=$(cat "$ps/$f" 2>/dev/null)"
  done
done

# 2) AXP209 的 GPIO：0 = 屏幕供电，1 = 背光使能，都拉高
AXPBASE=""
for gc in /sys/class/gpio/gpiochip*; do
  if [ "$(cat "$gc/label" 2>/dev/null)" = "axp20x-gpio" ]; then
    AXPBASE=$(cat "$gc/base" 2>/dev/null)
  fi
done
echo "axp20x-gpio base=$AXPBASE"
if [ -n "$AXPBASE" ]; then
  for off in 0 1; do
    n=$((AXPBASE + off))
    echo $n > /sys/class/gpio/export 2>/dev/null
    echo out > /sys/class/gpio/gpio$n/direction 2>/dev/null
    echo 1 > /sys/class/gpio/gpio$n/value 2>/dev/null
    echo "  AXP GPIO$off (line $n) value=$(cat /sys/class/gpio/gpio$n/value 2>/dev/null)"
  done
fi

# 3) 背光：只给低亮度。实测 3 级(30%)就会整机掉电，所以固定 2 级(约 20%)
BL=""
for b in /sys/class/backlight/*/; do
  [ -d "$b" ] && BL="$b" && break
done
if [ -n "$BL" ]; then
  MAX=$(cat "$BL/max_brightness" 2>/dev/null)
  SAFE=2
  [ -n "$MAX" ] && [ "$SAFE" -gt "$MAX" ] && SAFE=$MAX
  echo 0 > "$BL/bl_power" 2>/dev/null
  echo "$SAFE" > "$BL/brightness" 2>/dev/null
  echo "backlight=$BL max=$MAX set=$SAFE actual=$(cat "$BL/actual_brightness" 2>/dev/null) bl_power=$(cat "$BL/bl_power" 2>/dev/null)"
else
  echo "没有背光设备"
fi

# 4) 兜底：直接写 AXP209 寄存器把 GPIO0 设成"输出高"（= 屏供电）
#    AXP209 在 i2c-0，地址 0x34；寄存器 0x90 bits[2:0] : 0=输出低 1=输出高 2=输入
if [ -e /dev/i2c-0 ] && command -v i2cget >/dev/null 2>&1; then
  OLD=$(i2cget -y 0 0x34 0x90 2>/dev/null)
  if [ -n "$OLD" ]; then
    NEW=$(printf "0x%02x" $(( (OLD & 0xf8) | 0x01 )))
    i2cset -y 0 0x34 0x90 $NEW 2>/dev/null
    echo "AXP 0x90: $OLD -> $(i2cget -y 0 0x34 0x90 2>/dev/null) (目标 $NEW)"
  else
    echo "AXP 0x90 读不到"
  fi
fi

# 5) 最后再确认 AXP GPIO1 是高（pwm-backlight 可能重新申请过这个脚）
if [ -n "$AXPBASE" ]; then
  n=$((AXPBASE + 1))
  echo 1 > /sys/class/gpio/gpio$n/value 2>/dev/null
  echo "  最终 AXP GPIO1 value=$(cat /sys/class/gpio/gpio$n/value 2>/dev/null)"
fi

echo "===== end ====="
sync
umount /mnt/fix 2>/dev/null
exit 0
FDSH
    chmod +x /usr/local/bin/fixdisplay.sh

    # 桌面上的亮度调节：一次只动一级，方便找出这台机器的稳定上限
    cat > /usr/local/bin/bl.sh <<"BLSH"
#!/bin/sh
BL=/sys/class/backlight/backlight
[ -d "$BL" ] || exit 0
CUR=$(cat "$BL/brightness" 2>/dev/null)
MAX=$(cat "$BL/max_brightness" 2>/dev/null)
[ -n "$MAX" ] || MAX=10
case "$1" in
  +) [ "$CUR" -lt "$MAX" ] && CUR=$((CUR + 1)) ;;
  -) [ "$CUR" -gt 1 ] && CUR=$((CUR - 1)) ;;
  *) CUR=2 ;;
esac
echo 0 > "$BL/bl_power" 2>/dev/null
echo "$CUR" > "$BL/brightness" 2>/dev/null
echo "亮度 = $CUR / $MAX"
BLSH
    chmod +x /usr/local/bin/bl.sh

    cat > /etc/systemd/system/fixdisplay.service <<"FDSP"
[Unit]
Description=Force framebuffer on and backlight max
After=sysinit.target local-fs.target
[Service]
Type=oneshot
RemainAfterExit=yes
TimeoutStartSec=120
ExecStart=/usr/local/bin/fixdisplay.sh
# 背光设备可能比本服务更晚注册，十几秒后再补一次
ExecStartPost=/bin/sh -c "sleep 12; /usr/local/bin/fixdisplay.sh"
[Install]
WantedBy=multi-user.target
FDSP
    ln -sf /etc/systemd/system/fixdisplay.service /etc/systemd/system/multi-user.target.wants/fixdisplay.service

    # tty1 登录后直接在屏上打印一块状态，肉眼即可判断系统走到哪一步
    cat > /etc/profile.d/00-a13-info.sh <<"INFO"
#!/bin/sh
[ -n "$DISPLAY" ] && return 0
echo ""
echo "================ A13 Linux 已启动 ================"
echo " 背光:"
for b in /sys/class/backlight/*; do
  [ -e "$b" ] && echo "   $b brightness=$(cat $b/brightness 2>/dev/null)/$(cat $b/max_brightness 2>/dev/null) bl_power=$(cat $b/bl_power 2>/dev/null)"
done
[ -e /sys/class/backlight ] && [ -z "$(ls -A /sys/class/backlight 2>/dev/null)" ] && echo "   (无背光设备)"
echo " 显示:"
for f in /sys/class/graphics/fb*; do [ -e "$f" ] && echo "   $f"; done
echo " 网络:"
ip -4 addr show 2>/dev/null | grep "inet " | sed "s/^/   /"
echo " 图形界面: 输入 startx"
echo "=================================================="
INFO
    chmod +x /etc/profile.d/00-a13-info.sh

    # X 配置：simpledrm 提供 /dev/fb0，用 fbdev 驱动；关掉所有息屏/DPMS，避免黑屏
    mkdir -p /etc/X11/xorg.conf.d
    cat > /etc/X11/xorg.conf <<"XCONF"
Section "Device"
    Identifier  "Framebuffer"
    Driver      "fbdev"
    Option      "fbdev"     "/dev/fb0"
    Option      "ShadowFB"  "true"
EndSection

Section "Screen"
    Identifier  "Screen0"
    Device      "Framebuffer"
    DefaultDepth 24
EndSection

Section "ServerFlags"
    Option "BlankTime"   "0"
    Option "StandbyTime" "0"
    Option "SuspendTime" "0"
    Option "OffTime"     "0"
    Option "DontZap"     "false"
EndSection

Section "ServerLayout"
    Identifier  "Layout0"
    Screen      "Screen0"
EndSection
XCONF

    # 允许从 tty 以 root 启动 X
    cat > /etc/X11/Xwrapper.config <<"XWRAP"
allowed_users=anybody
needs_root_rights=yes
XWRAP

    # xinit：登录后直接进 openbox 桌面（深色底 + 任务栏 + 终端 + 提示）
    cat > /root/.xinitrc <<"XINIT"
#!/bin/sh
xset s off
xset s noblank
xset -dpms
xsetroot -solid "#1b2735" 2>/dev/null
# 任务栏（含时钟、任务列表、桌面切换）
tint2 >/dev/null 2>&1 &
# 一个终端窗口，保证屏幕上一定有东西可看可点
xterm -fa Monospace -fs 10 -geometry 96x26+8+30 -bg "#0d141c" -fg "#c9d6e3" \
      -T "A13 Linux" -e /etc/a13-welcome.sh &
exec openbox
XINIT
    chmod +x /root/.xinitrc

    # 桌面欢迎/自检窗口内容
    cat > /etc/a13-welcome.sh <<"WELC"
#!/bin/sh
MEM=$(free -m 2>/dev/null | sed -n 2p | tr -s " " | cut -d" " -f2,4)
echo "================================================"
echo "        A13 Linux 桌面已启动"
echo "================================================"
echo ""
echo " 触摸:  $(ls /dev/input/event* 2>/dev/null | wc -l) 个输入设备"
echo "        $(dmesg 2>/dev/null | grep -ci silead) 条 silead 记录"
echo " 背光:  $(cat /sys/class/backlight/*/brightness 2>/dev/null)/$(cat /sys/class/backlight/*/max_brightness 2>/dev/null)"
echo " 内存(MB): $MEM"
echo " 网络:  $(ip -4 addr show 2>/dev/null | grep "inet " | cut -d" " -f6 | tr "\n" " ")"
echo ""
echo " 右键桌面 = 菜单（浏览器 / 终端 / 关机）"
echo " 触摸若不能用，插 USB 鼠标（micro-USB 已设为 host 模式）"
echo "================================================"
echo ""
exec sh
WELC
    chmod +x /etc/a13-welcome.sh

    # 登录 shell 也把 /etc/profile 读一遍（图形启动逻辑在 profile.d/99 里）
    cat > /root/.bash_profile <<"BPROF"
[ -f /etc/profile ] && . /etc/profile
[ -f /root/.bashrc ] && . /root/.bashrc
BPROF
    chmod +x /root/.bash_profile

    # 兜底：登录 tty1 自动进图形界面（bash 登录时 /etc/profile 一定先被读）
    cat > /etc/profile.d/99-autostart-x.sh <<"AXS"
#!/bin/sh
if [ -z "$DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ] && [ -z "$A13_X_TRIED" ]; then
  export A13_X_TRIED=1
  mkdir -p /mnt/boot 2>/dev/null
  mount -t vfat -o rw /dev/mmcblk0p1 /mnt/boot 2>/dev/null
  echo "===== startx $(date) =====" >> /mnt/boot/xorg.log 2>&1
  startx -- -logverbose 3 >> /mnt/boot/xorg.log 2>&1
  echo "===== startx exited code=$? =====" >> /mnt/boot/xorg.log 2>&1
  sync
  # X 退出后停在这里，别把控制台刷掉
  exec sh -c "cat /mnt/boot/xorg.log | tail -40; exec sh"
fi
AXS
    chmod +x /etc/profile.d/99-autostart-x.sh

    # openbox 右键菜单：浏览器 + 终端
    mkdir -p /root/.config/openbox
    cat > /root/.config/openbox/menu.xml <<"MENU"
<?xml version="1.0" encoding="UTF-8"?>
<openbox_menu>
<menu id="root-menu" label="A13">
  <item label="浏览器 NetSurf"><action name="Execute"><execute>netsurf-gtk</execute></action></item>
  <item label="终端"><action name="Execute"><execute>xterm</execute></action></item>
  <separator/>
  <item label="亮度 +"><action name="Execute"><execute>/usr/local/bin/bl.sh +</execute></action></item>
  <item label="亮度 -"><action name="Execute"><execute>/usr/local/bin/bl.sh -</execute></action></item>
  <separator/>
  <item label="重启"><action name="Execute"><execute>systemctl reboot</execute></action></item>
  <item label="关机"><action name="Execute"><execute>systemctl poweroff</execute></action></item>
</menu>
</openbox_menu>
MENU

    # 根密码
    echo "root:a13pad" | chpasswd
  '

  umount "$RFS/dev/pts" 2>/dev/null || true
  umount "$RFS/dev" "$RFS/proc" "$RFS/sys"
  rm -f "$RFS/usr/bin/qemu-arm-static"

  # 哨兵检查：确认 chroot 里的配置真的写进去了
  if [ ! -f "$RFS/etc/systemd/system/dumplog.service" ]; then
    echo "!! rootfs 配置未生效，chroot 段可能被引号破坏"
    exit 1
  fi
  if [ ! -f "$RFS/usr/local/bin/fixdisplay.sh" ]; then
    echo "!! fixdisplay.sh 缺失"
    exit 1
  fi
  if [ ! -f "$RFS/etc/X11/xorg.conf" ]; then
    echo "!! xorg.conf 缺失，图形界面起不来"
    exit 1
  fi
  if [ ! -x "$RFS/etc/profile.d/99-autostart-x.sh" ]; then
    echo "!! 自动启动图形界面的脚本缺失"
    exit 1
  fi
  echo "==> rootfs 配置校验通过"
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
IMG="$OUT/sunxi-a13-sd.img"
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
setenv bootargs console=tty0 console=ttyS0,115200 root=/dev/mmcblk0p2 rootwait rw loglevel=8 consoleblank=0 panic=10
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
