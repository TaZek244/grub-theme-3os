#!/usr/bin/env bash
# Kiểm thử các đường hoàn tác mà không chạm cấu hình thật của máy.
set -u

if [ "${1:-}" != --inside ]; then
    if unshare -r true 2>/dev/null; then
        exec unshare -r -m bash "$0" --inside
    fi
    printf 'SKIP: unshare -r không khả dụng; bỏ qua kiểm thử cần namespace.\n'
    exit 0
fi

repo=$(cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
trap 'umount /etc/default /etc/grub.d /boot/grub /root 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir -p "$work/etc/default" "$work/etc/grub.d" "$work/boot/grub" "$work/root"
# Phải đang ở user namespace riêng (uid_map không phải bản đồng nhất của máy) — gọi tay --inside / chạy bằng root thật thì dừng
if awk 'NR == 1 { exit !($1 == 0 && $2 == 0) }' /proc/self/uid_map; then
    printf 'ABORT: không ở trong user namespace riêng — dừng để không đụng hệ thống thật\n'
    exit 1
fi
# Mỗi đích phải bind thành công VÀ nhìn thấy file dấu đặt trong thư mục thử (mountpoint -q thôi chưa đủ:
# trong sandbox /etc/default có thể vốn đã là mountpoint dù lệnh bind lỗi)
token="triboot-test-$$-$RANDOM"
for m in /etc/default /etc/grub.d /boot/grub /root; do
    printf '%s\n' "$token" >"$work$m/.triboot-test-marker"
    if ! mount --bind "$work$m" "$m" 2>/dev/null || [ "$(cat "$m/.triboot-test-marker" 2>/dev/null)" != "$token" ]; then
        printf 'ABORT: %s chưa được thay bằng thư mục thử — dừng để không đụng hệ thống thật\n' "$m"
        exit 1
    fi
done

source "$repo/lib/config.sh"
source "$repo/lib/common.sh"
source "$repo/lib/grub.sh"
source "$repo/lib/refind.sh"
source "$repo/lib/effects.sh"

ROOT_DIR=$repo
GRUB_DEFAULT_FILE=/etc/default/grub
GRUB_THEME_DIR=/tmp/triboot-test-theme
GRUB_HOOK_FILE=/etc/pacman.d/hooks/triboot-test.hook
REFIND_CONF=/tmp/triboot-test-refind.conf
REFIND_THEME_DIR=/tmp/triboot-test-refind
GREET_BIN=/tmp/triboot-test-greeting
GREET_SERVICE=/tmp/triboot-test-greeting.service
MKINITCPIO_CONF=/tmp/triboot-test-mkinitcpio.conf
PLYMOUTH_ARCH_DIR=/tmp/triboot-test-plymouth
PLYMOUTH_UBUNTU_DIR=/tmp/triboot-test-plymouth-ubuntu
UBUNTU_FLAG_DIR=/tmp/triboot-test-ubuntu-flag
UBUNTU_REFRESH_SERVICE=/tmp/triboot-test-refresh.service
BK_GRUB=/root/test-bk-grub
BK_FIXMENU=/root/test-bk-fixmenu
BK_FASTBOOT=/root/test-bk-fastboot
BK_EFFECTS=/root/test-bk-effects
BK_UBUNTU=/root/test-bk-ubuntu

update_grub_cfg() { printf 'regenerated\n' > /boot/grub/grub.cfg; }
grub-mkconfig() { :; }
update-grub() { :; }
mkinitcpio() { :; }
plymouth-set-default-theme() { :; }
systemctl() { :; }
update-alternatives() { :; }
update-initramfs() { :; }
efibootmgr() { :; }
refind_set_splash() { :; }
is_ubuntu() { return 0; }

pass=0
fail=0
check() {
    local name=$1
    if eval "$2"; then
        printf 'PASS: %s\n' "$name"
        pass=$((pass + 1))
    else
        printf 'FAIL: %s\n' "$name"
        fail=$((fail + 1))
    fi
}
reset_state() {
    rm -rf /root/test-bk-* /tmp/triboot-test-*
    mkdir -p /etc/grub.d /boot/grub
    GRUB_SNAPSHOT_FILES=
}
write_common_grub() {
    printf '%s\n' \
        'GRUB_THEME=/new/theme.txt' \
        'GRUB_GFXMODE=1024x768' \
        'GRUB_TIMEOUT=1' \
        'GRUB_TIMEOUT_STYLE=hidden' \
        'GRUB_TERMINAL_OUTPUT=console' \
        'GRUB_CMDLINE_LINUX_DEFAULT="quiet custom splash"' \
        'GRUB_DISABLE_OS_PROBER=false' > /etc/default/grub
}

# Base: khóa được phục hồi, phần người dùng sửa và grub.cfg hiện tại được giữ.
reset_state
mkdir -p "$BK_GRUB" "$GRUB_THEME_DIR"
printf '%s\n' 'GRUB_THEME=/old/theme.txt' 'GRUB_GFXMODE=1920x1080' 'GRUB_TIMEOUT=8' \
    'GRUB_TIMEOUT_STYLE=menu' '#GRUB_TERMINAL_OUTPUT=console' \
    'GRUB_CMDLINE_LINUX_DEFAULT="quiet"' > "$BK_GRUB/grub"
touch "$BK_GRUB/.done" "$BK_GRUB/40_custom" "$BK_GRUB/11_triboot" "$BK_GRUB/grub.cfg"
printf 'old cfg\n' > /boot/grub/grub.cfg
printf 'current custom\n' > /etc/grub.d/40_custom
printf 'current triboot\n' > /etc/grub.d/11_triboot
write_common_grub
TRIBOOT_SNAPSHOT_DIR=/tmp/triboot-test-snap-base grub_undo_base
check 'base giữ cmdline và khóa người dùng' 'grep -qx "GRUB_CMDLINE_LINUX_DEFAULT=\"quiet custom splash\"" /etc/default/grub && grep -qx GRUB_DISABLE_OS_PROBER=false /etc/default/grub'
check 'base phục hồi khóa và tạo lại grub.cfg' 'grep -qx GRUB_TIMEOUT=8 /etc/default/grub && grep -qx "#GRUB_TERMINAL_OUTPUT=console" /etc/default/grub && grep -qx regenerated /boot/grub/grub.cfg'
check 'base tạo snapshot' '[ -f /tmp/triboot-test-snap-base/grub ] && [ -f /tmp/triboot-test-snap-base/40_custom ]'

# Fixmenu, fastboot và effects đều dùng cùng cơ chế khóa/word.
reset_state
mkdir -p "$BK_FIXMENU" "$BK_FASTBOOT" "$BK_EFFECTS" "$REFIND_THEME_DIR"
printf '%s\n' 'GRUB_DEFAULT=saved' 'GRUB_TIMEOUT=7' 'GRUB_TIMEOUT_STYLE=menu' > "$BK_FIXMENU/grub"
touch "$BK_FIXMENU/.done" "$BK_FIXMENU/11_triboot"
write_common_grub
grub_undo_fixmenu
check 'fixmenu chỉ phục hồi khóa' 'grep -qx GRUB_DEFAULT=saved /etc/default/grub && grep -qx GRUB_TIMEOUT=7 /etc/default/grub && grep -qx GRUB_DISABLE_OS_PROBER=false /etc/default/grub'

write_common_grub
printf '%s\n' 'GRUB_TIMEOUT=6' 'GRUB_TIMEOUT_STYLE=menu' 'GRUB_TERMINAL_OUTPUT=gfxterm' 'GRUB_THEME=/old' 'GRUB_GFXMODE=old' > "$BK_FASTBOOT/grub"
touch "$BK_FASTBOOT/.done"
printf 'refind\n' > "$REFIND_CONF"
refind_undo_fastboot
check 'fastboot chỉ phục hồi khóa' 'grep -qx GRUB_TIMEOUT=6 /etc/default/grub && grep -qx GRUB_THEME=/old /etc/default/grub && grep -qx GRUB_DISABLE_OS_PROBER=false /etc/default/grub'

write_common_grub
printf '%s\n' 'GRUB_CMDLINE_LINUX_DEFAULT="quiet"' > "$BK_EFFECTS/grub"
printf x > "$BK_EFFECTS/mkinitcpio.conf"
touch "$BK_EFFECTS/.done"
effects_undo_arch
check 'effects Arch xóa splash đã thêm' 'grep -qx "GRUB_CMDLINE_LINUX_DEFAULT=\"quiet custom\"" /etc/default/grub && grep -qx GRUB_DISABLE_OS_PROBER=false /etc/default/grub'

# Ubuntu: quiet/splash và bốn khóa ẩn menu được khôi phục theo backup.
reset_state
mkdir -p "$BK_UBUNTU"
printf '%s\n' 'GRUB_CMDLINE_LINUX_DEFAULT="quiet"' 'GRUB_TIMEOUT_STYLE=menu' 'GRUB_TIMEOUT=8' \
    'GRUB_RECORDFAIL_TIMEOUT=30' 'GRUB_DISABLE_OS_PROBER=false' > "$BK_UBUNTU/grub"
write_common_grub
effects_undo_ubuntu
check 'effects Ubuntu giữ chỉnh sửa khác và phục hồi khóa' 'grep -qx "GRUB_CMDLINE_LINUX_DEFAULT=\"quiet custom\"" /etc/default/grub && grep -qx GRUB_TIMEOUT=8 /etc/default/grub && grep -qx GRUB_DISABLE_OS_PROBER=false /etc/default/grub'

# Từ kernel: chỉ dòng GRUB_CMDLINE_LINUX_DEFAULT, đúng từ nguyên văn, giữ dấu nháy và các dòng khác.
reset_state
mkdir -p "$BK_EFFECTS"
printf '%s\n' "GRUB_CMDLINE_LINUX_DEFAULT='loglevel=3'" > "$BK_EFFECTS/grub"
printf x > "$BK_EFFECTS/mkinitcpio.conf"
touch "$BK_EFFECTS/.done"
printf '%s\n' "GRUB_CMDLINE_LINUX_DEFAULT='splash loglevel=3 nosplash splash'" \
    'GRUB_CMDLINE_LINUX="splash rd.luks=1"' '# splash ở chú thích' 'GRUB_DISTRIBUTOR="splash quiet"' > /etc/default/grub
effects_undo_arch
check 'cmdline: bỏ splash cả ở đầu, giữ nosplash và nháy đơn' "grep -qx \"GRUB_CMDLINE_LINUX_DEFAULT='loglevel=3 nosplash'\" /etc/default/grub"
check 'cmdline: không đụng GRUB_CMDLINE_LINUX, chú thích, biến khác' 'grep -qx "GRUB_CMDLINE_LINUX=\"splash rd.luks=1\"" /etc/default/grub && grep -qx "# splash ở chú thích" /etc/default/grub && grep -qx "GRUB_DISTRIBUTOR=\"splash quiet\"" /etc/default/grub'
printf '%s\n' 'GRUB_CMDLINE_LINUX_DEFAULT="splash quiet"' > "$BK_EFFECTS/grub"
printf '%s\n' 'GRUB_CMDLINE_LINUX_DEFAULT="splash quiet"' > /etc/default/grub
effects_undo_arch
check 'cmdline: splash có sẵn từ trước (đứng đầu) thì giữ' 'grep -qx "GRUB_CMDLINE_LINUX_DEFAULT=\"splash quiet\"" /etc/default/grub'

# Khoá trùng / export: mọi dòng của khoá về một giá trị, dòng trùng phía sau không còn thắng.
reset_state
mkdir -p "$BK_FIXMENU"
printf '%s\n' 'GRUB_DEFAULT=saved' 'GRUB_TIMEOUT=7' 'GRUB_TIMEOUT_STYLE=menu' > "$BK_FIXMENU/grub"
touch "$BK_FIXMENU/.done"
printf '%s\n' 'GRUB_TIMEOUT=1' 'export GRUB_DEFAULT=0' 'GRUB_TIMEOUT_STYLE=hidden' 'GRUB_TIMEOUT=1' > /etc/default/grub
printf 'x\n' > /etc/grub.d/11_triboot
grub_undo_fixmenu
check 'khoá trùng/export về đúng một dòng' '[ "$(grep -c "^GRUB_TIMEOUT=" /etc/default/grub)" = 1 ] && grep -qx GRUB_TIMEOUT=7 /etc/default/grub && grep -qx GRUB_DEFAULT=saved /etc/default/grub && ! grep -q "export GRUB_DEFAULT" /etc/default/grub'
check 'fixmenu gỡ 11_triboot khi bản sao lưu không có' '[ ! -e /etc/grub.d/11_triboot ]'

# Bản sao lưu có .done nhưng thiếu file: không dừng giữa chừng.
reset_state
mkdir -p "$BK_GRUB"
printf '%s\n' 'GRUB_TIMEOUT=8' > "$BK_GRUB/grub"
touch "$BK_GRUB/.done"
write_common_grub
printf 'cfg\n' > /boot/grub/grub.cfg
(set -e; grub_undo_base) >/dev/null 2>&1
check 'base thiếu 40_custom vẫn chạy hết' 'grep -qx regenerated /boot/grub/grub.cfg && grep -qx GRUB_TIMEOUT=8 /etc/default/grub'

# Bản sao lưu dùng export và có dấu \ trong giá trị: khôi phục nguyên văn.
reset_state
mkdir -p "$BK_FASTBOOT"
printf '%s\n' 'export GRUB_TIMEOUT=5' 'GRUB_THEME="/a\tb/theme.txt"' > "$BK_FASTBOOT/grub"
touch "$BK_FASTBOOT/.done"
printf 'refind\n' > "$REFIND_CONF"
write_common_grub
refind_undo_fastboot
check 'backup export và dấu \ được giữ nguyên văn' 'grep -qx "export GRUB_TIMEOUT=5" /etc/default/grub && grep -qxF "GRUB_THEME=\"/a\tb/theme.txt\"" /etc/default/grub'

# set_grub_opt: thay cả dòng comment cũ, gom dòng trùng thành đúng một dòng và
# để awk/ENVIRON giữ nguyên các ký tự đặc biệt trong giá trị.
reset_state
printf '%s\n' '#GRUB_TEST=old' 'GRUB_TEST=duplicate' 'GRUB_OTHER="giữ nguyên & | \\"' 'GRUB_TEST=last' > /etc/default/grub
set_grub_opt GRUB_TEST 'a&b|c\d' /etc/default/grub
expected_other='GRUB_OTHER="giữ nguyên & | \\"'
expected_grub_test='GRUB_TEST=a&b|c\d'
check 'set_grub_opt thay đúng một dòng và giữ ký tự đặc biệt' '[ "$(grep -c "^GRUB_TEST=" /etc/default/grub)" = 1 ] && grep -qxF "$expected_grub_test" /etc/default/grub && grep -qxF "$expected_other" /etc/default/grub'

reset_state
printf '%s\n' 'HOOKS=(base udev systemd filesystems)' > "$MKINITCPIO_CONF"
_mkinitcpio_add_plymouth
check 'mkinitcpio thêm plymouth sau systemd' 'grep -qx "HOOKS=(base udev systemd plymouth filesystems)" "$MKINITCPIO_CONF"'
_mkinitcpio_remove_plymouth
check 'undo HOOKS chỉ gỡ plymouth, giữ hook khác' 'grep -qx "HOOKS=(base udev systemd filesystems)" "$MKINITCPIO_CONF"'

reset_state
printf '%s\n' 'HOOKS=(base udev encrypt filesystems)' > "$MKINITCPIO_CONF"
check 'mkinitcpio chặn encrypt khi chưa cho phép' '! ( _mkinitcpio_add_plymouth ) 2>/dev/null'
TRIBOOT_ALLOW_ENCRYPT=1
_mkinitcpio_add_plymouth
check 'mkinitcpio cho phép encrypt khi có cờ rõ ràng' 'grep -qx "HOOKS=(base udev plymouth encrypt filesystems)" "$MKINITCPIO_CONF"'

printf 'Tổng kết: %d PASS, %d FAIL\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
