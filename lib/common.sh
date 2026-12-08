#!/usr/bin/env bash
# ==============================================================================
# THƯ VIỆN HÀM TIỆN ÍCH DÙNG CHUNG (COMMON HELPERS)
# ==============================================================================

log_info()  { printf '\033[1;34m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
log_ok()    { printf '\033[1;32m  ✓\033[0m %s\n' "$*"; }
log_warn()  { printf '\033[1;33m  !\033[0m %s\n' "$*" >&2; }
die()       { printf '\033[1;31m  ✗ Lỗi:\033[0m %s\n' "$*" >&2; exit 1; }

# Đang chạy trong Ubuntu (hoặc bản dẫn xuất) không
is_ubuntu() {
    grep -qiE '^(ID|ID_LIKE)=.*ubuntu' /etc/os-release 2>/dev/null
}

require_root() {
    [ "$(id -u)" -eq 0 ] || die "Cần chạy bằng quyền root: sudo ./install.sh $*"
}

# Chạy lệnh với quyền user thường (tránh tạo file build thuộc sở hữu root trong repo)
run_as_user() {
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        sudo -u "$SUDO_USER" "$@"
    else
        "$@"
    fi
}

# Nạp các thư viện rồi chạy một hàm dưới quyền user thường. Mọi giá trị đi qua
# tham số positional của bash -c, nên đường dẫn có dấu nháy đơn vẫn an toàn.
run_lib_as_user() {
    local libs=() command
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
        libs+=("$1")
        shift
    done
    [ "${1:-}" = -- ] || die "Thiếu -- trong run_lib_as_user"
    shift
    command=${1:?Thiếu lệnh trong run_lib_as_user}
    shift
    # shellcheck disable=SC2016 # Nội dung này được cố ý thực thi trong bash -c dưới quyền user.
    run_as_user bash -c '
        set -e
        ROOT_DIR=$1
        KAFKA_DESKTOP_DIR=$2
        lib_list=$3
        shift 3
        for lib in $lib_list; do source "$ROOT_DIR/lib/$lib.sh"; done
        USER_NAME=$1
        shift
        "$@"
    ' _ "$ROOT_DIR" "$KAFKA_DESKTOP_DIR" "${libs[*]}" "$USER_NAME" "$command" "$@"
}

# Đặt hoặc thay thế dòng KEY=VALUE trong /etc/default/grub
set_grub_opt() {
    local k=$1 v=$2 file=${3:-/etc/default/grub}
    local tmp
    tmp=$(mktemp)
    SET_GRUB_REPLACEMENT="$k=$v" awk -v key="$k" '
        BEGIN { replacement = ENVIRON["SET_GRUB_REPLACEMENT"] }
        $0 ~ "^[[:space:]]*#?[[:space:]]*" key "=" {
            if (!done) print replacement
            done = 1
            next
        }
        { print }
        END { if (!done) print replacement }
    ' "$file" >"$tmp"
    cat "$tmp" >"$file"
    rm -f "$tmp"
}

# Sinh lại grub.cfg và kiểm tra cú pháp an toàn
update_grub_cfg() {
    # Sinh ra file mới, kiểm cú pháp rồi mới thay: grub-mkconfig lỗi giữa chừng không để lại grub.cfg cụt
    local cfg=/boot/grub/grub.cfg
    grub-mkconfig -o "$cfg.new" || { rm -f "$cfg.new"; die "grub-mkconfig lỗi — giữ nguyên $cfg cũ"; }
    grub-script-check "$cfg.new" || { rm -f "$cfg.new"; die "grub.cfg mới sai cú pháp — giữ nguyên $cfg cũ"; }
    mv -f "$cfg.new" "$cfg" || { rm -f "$cfg.new"; die "Không thay được $cfg"; }
}

# Liệt kê các mục menu hiện có trong grub.cfg
print_grub_entries() {
    echo "Các mục hiện có trong GRUB:"
    grep -E "^\s*menuentry '" /boot/grub/grub.cfg | sed -E "s/^\s*menuentry '([^']*)'.*/  - \1/" || true
}

# Phân vùng có tồn tại không (theo UUID / PARTUUID), không cần root: udev đã tạo sẵn liên kết
_uuid_exists()     { [ -e "/dev/disk/by-uuid/$1" ] || [ -e "/dev/disk/by-uuid/${1,,}" ] || blkid -U "$1" >/dev/null 2>&1; }
_same_id()         { [ -n "$1" ] && [ "${1,,}" = "${2,,}" ]; }   # UUID/PARTUUID không phân biệt hoa thường
_partuuid_exists() { [ -e "/dev/disk/by-partuuid/$1" ] || [ -e "/dev/disk/by-partuuid/${1,,}" ] || blkid -t "PARTUUID=$1" >/dev/null 2>&1 || blkid -t "PARTUUID=${1,,}" >/dev/null 2>&1; }

# Kiểm UUID/PARTUUID trong lib/config.sh khớp máy đang chạy TRƯỚC khi ghi bất cứ gì vào luồng khởi động.
# Sai UUID = mục GRUB/rEFInd trỏ vào phân vùng không có → máy có thể không vào được Arch.
# Bỏ qua (tự chịu rủi ro): TRIBOOT_SKIP_UUID_CHECK=1
check_partitions() {
    if [ "${TRIBOOT_SKIP_UUID_CHECK:-0}" = 1 ]; then
        log_warn "Bỏ qua kiểm tra UUID phân vùng (TRIBOOT_SKIP_UUID_CHECK=1)"
        return 0
    fi
    local errors=() warns=() actual
    if is_ubuntu; then
        actual=$(findmnt -no UUID / 2>/dev/null || true)
        _same_id "$actual" "$UBUNTU_ROOT_UUID" || errors+=("UBUNTU_ROOT_UUID=\"$UBUNTU_ROOT_UUID\" nhưng / của Ubuntu là \"${actual:-?}\"")
        _uuid_exists "$ARCH_ROOT_UUID" || warns+=("không thấy phân vùng Arch ARCH_ROOT_UUID=\"$ARCH_ROOT_UUID\"")
    else
        if ! findmnt -n "$ARCH_ESP_MNT" >/dev/null 2>&1; then
            errors+=("ESP chưa gắn vào $ARCH_ESP_MNT (ARCH_ESP_MNT) — gắn vào rồi chạy lại")
        else
            actual=$(findmnt -no UUID "$ARCH_ESP_MNT" 2>/dev/null || true)
            _same_id "$actual" "$ARCH_ESP_UUID" || errors+=("ARCH_ESP_UUID=\"$ARCH_ESP_UUID\" nhưng $ARCH_ESP_MNT có UUID \"${actual:-?}\"")
            actual=$(lsblk -dno PARTUUID "$(findmnt -no SOURCE "$ARCH_ESP_MNT")" 2>/dev/null || true)
            _same_id "$actual" "$ARCH_ESP_PARTUUID" || errors+=("ARCH_ESP_PARTUUID=\"$ARCH_ESP_PARTUUID\" nhưng $ARCH_ESP_MNT có PARTUUID \"${actual:-?}\"")
        fi
        actual=$(findmnt -no UUID / 2>/dev/null || true)
        _same_id "$actual" "$ARCH_ROOT_UUID" || errors+=("ARCH_ROOT_UUID=\"$ARCH_ROOT_UUID\" nhưng / có UUID \"${actual:-?}\"")
        # Windows/Ubuntu: sai thì chỉ hỏng mục của hệ đó (Arch vẫn vào được) → báo lỗi khi tạo mục boot, cảnh báo khi không
        _uuid_exists "$NVME_ESP_UUID" || warns+=("không thấy ESP Windows/Ubuntu NVME_ESP_UUID=\"$NVME_ESP_UUID\"")
        _partuuid_exists "$NVME_ESP_PARTUUID" || warns+=("không thấy NVME_ESP_PARTUUID=\"$NVME_ESP_PARTUUID\"")
        _uuid_exists "$UBUNTU_ROOT_UUID" || warns+=("không thấy phân vùng Ubuntu UBUNTU_ROOT_UUID=\"$UBUNTU_ROOT_UUID\"")
    fi
    local w
    for w in "${warns[@]}"; do log_warn "$w"; done
    if [ "${1:-}" = warn ] && [ "${#errors[@]}" -gt 0 ]; then
        for w in "${errors[@]}"; do log_warn "$w"; done
        log_warn "UUID trong lib/config.sh lệch máy — vẫn hoàn tác (hoàn tác chỉ trả lại cấu hình cũ), kiểm tra kỹ trước khi khởi động lại"
        return 0
    fi
    if [ "${#errors[@]}" -gt 0 ] || { [ "${1:-}" = strict ] && [ "${#warns[@]}" -gt 0 ]; }; then
        for w in "${errors[@]}"; do printf '\033[1;31m  ✗\033[0m %s\n' "$w" >&2; done
        if [ "${1:-}" = strict ]; then
            for w in "${warns[@]}"; do printf '\033[1;31m  ✗\033[0m %s (thao tác này tạo mục boot cho cả hệ đó)\n' "$w" >&2; done
        fi
        printf '    Phân vùng trên máy này (sửa lib/config.sh mục 2 cho khớp):\n' >&2
        lsblk -o NAME,FSTYPE,UUID,PARTUUID,MOUNTPOINTS 2>/dev/null | sed 's/^/      /' >&2 || true
        die "UUID phân vùng trong lib/config.sh không khớp máy — dừng, chưa ghi gì. (Chắc chắn đúng: TRIBOOT_SKIP_UUID_CHECK=1)"
    fi
    log_ok "UUID phân vùng khớp lib/config.sh."
}

# GRUB còn mục đầu chuyển sang một menu ngang (rEFInd / triboot.efi / kafka.efi) không
grub_has_chainloader() {
    [ -f /etc/grub.d/09_refind ] || [ -f /etc/grub.d/09_triboot ]
}
