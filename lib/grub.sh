#!/usr/bin/env bash
# ==============================================================================
# THƯ VIỆN QUẢN LÝ GRUB (lib/grub.sh)
# Gồm: cài đặt theme GRUB, tạo các mục boot 3 OS, ẩn mục thừa, tối ưu fast-boot
# ==============================================================================

# Chụp bản hiện tại của file trước khi hoàn tác (mỗi file một lần mỗi lượt chạy, chung một thư mục)
grub_snapshot() {
    : "${TRIBOOT_SNAPSHOT_DIR:=/root/triboot-undo-snapshots/$(date +%Y%m%d-%H%M%S)-$$}"
    local file snapshot_dir=$TRIBOOT_SNAPSHOT_DIR
    local done=" ${GRUB_SNAPSHOT_FILES:-} "

    for file in "$@"; do
        [ -f "$file" ] || continue
        case "$done" in
            *" $file "*) continue ;;
        esac
        mkdir -p "$snapshot_dir"
        cp -a "$file" "$snapshot_dir/$(basename "$file")"
        GRUB_SNAPSHOT_FILES="${GRUB_SNAPSHOT_FILES:-} $file"
        done=" $GRUB_SNAPSHOT_FILES "
        log_info "Đã chụp snapshot trước hoàn tác: $snapshot_dir/$(basename "$file")"
    done
}

# Khôi phục riêng các khóa GRUB, giữ nguyên mọi dòng cấu hình khác của người dùng.
grub_restore_keys() {
    local backup=$1 key target=${GRUB_DEFAULT_FILE:-/etc/default/grub} tmp backup_line
    shift
    [ -f "$backup" ] && [ -f "$target" ] || return 0
    grub_snapshot "$target"

    for key in "$@"; do
        backup_line=$(awk -v key="$key" '$0 ~ "^[[:space:]]*(export[[:space:]]+)?" key "=" { line = $0 } END { if (line != "") print line }' "$backup")
        tmp=$(mktemp)
        if [ -n "$backup_line" ]; then
            REPLACEMENT=$backup_line awk -v key="$key" '
                BEGIN { replacement = ENVIRON["REPLACEMENT"] }
                $0 ~ "^[[:space:]]*#?[[:space:]]*(export[[:space:]]+)?" key "=" {
                    if (!done) print replacement   # dòng trùng phía sau bị bỏ, không thì nó vẫn thắng khi grub-mkconfig đọc
                    done = 1
                    next
                }
                { print }
                END { if (!done) print replacement }
            ' "$target" > "$tmp"
        else
            awk -v key="$key" '
                $0 ~ "^[[:space:]]*(export[[:space:]]+)?" key "=" {
                    sub(/^[[:space:]]*/, "")
                    print "#" $0
                    next
                }
                { print }
            ' "$target" > "$tmp"
        fi
        cat "$tmp" >"$target" && rm -f "$tmp"   # ghi đè nội dung: giữ quyền/chủ của file gốc
    done
}

# Xóa các từ kernel mà lần cài đặt đã thêm, không thay thế cả dòng cmdline.
grub_restore_cmdline_words() {
    local backup=$1 key=GRUB_CMDLINE_LINUX_DEFAULT target=${GRUB_DEFAULT_FILE:-/etc/default/grub}
    local old_value tmp remove=()
    shift
    [ -f "$backup" ] && [ -f "$target" ] || return 0
    # Giá trị cũ (bỏ export/dấu nháy) → từ nào đã có từ trước thì KHÔNG xoá
    old_value=$(sed -nE "s/^[[:space:]]*(export[[:space:]]+)?${key}=[\"']?([^\"']*)[\"']?.*/\\2/p" "$backup" | tail -n 1)
    local word
    for word in "$@"; do
        [[ " $old_value " == *" $word "* ]] || remove+=("$word")
    done
    [ "${#remove[@]}" -gt 0 ] || return 0
    grub_snapshot "$target"
    tmp=$(mktemp)
    # Chỉ dòng KEY= (đang bật); tách theo dấu cách, bỏ đúng từ khớp nguyên văn, giữ dấu nháy và các dòng khác
    awk -v key="$key" -v words="${remove[*]}" '
        BEGIN { n = split(words, w, " "); for (i = 1; i <= n; i++) drop[w[i]] = 1 }
        $0 ~ "^[[:space:]]*(export[[:space:]]+)?" key "=" {
            eq = index($0, "="); head = substr($0, 1, eq); val = substr($0, eq + 1)
            q = substr(val, 1, 1)
            if (q == "\"" || q == "'\''") { tail = val; sub(/^.[^"'\'']*/, "", tail); val = substr(val, 2); sub(/["'\''].*$/, "", val) }
            else { q = ""; tail = "" }
            out = ""; m = split(val, parts, /[[:space:]]+/)
            for (i = 1; i <= m; i++) if (parts[i] != "" && !(parts[i] in drop)) out = out (out == "" ? "" : " ") parts[i]
            print head q out tail
            next
        }
        { print }
    ' "$target" >"$tmp"
    cat "$tmp" >"$target" && rm -f "$tmp"   # ghi đè nội dung: giữ quyền/chủ của file gốc
}

# Sinh file /etc/grub.d/11_triboot từ cấu hình UUID trong lib/config.sh
grub_write_11_triboot() {
    cat > /etc/grub.d/11_triboot <<EOF
#!/bin/sh
exec tail -n +3 \$0
# Mục boot cho Arch Linux, Windows 11 và Ubuntu (tự sinh từ lib/config.sh)

menuentry 'Arch Linux' --class arch --class gnu-linux --class os {
    load_video
    set gfxpayload=keep
    insmod gzio
    insmod part_gpt
    insmod fat
    search --no-floppy --fs-uuid --set=root ${ARCH_ESP_UUID}
    linux  /vmlinuz-linux root=UUID=${ARCH_ROOT_UUID} rw loglevel=3 quiet splash
    initrd /initramfs-linux.img
}

menuentry 'Windows 11' --class windows --class os {
    insmod part_gpt
    insmod fat
    insmod chain
    search --no-floppy --fs-uuid --set=root ${NVME_ESP_UUID}
    chainloader /EFI/Microsoft/Boot/bootmgfw.efi
}

menuentry 'Ubuntu' --class ubuntu --class gnu-linux --class os {
    insmod part_gpt
    insmod ext2
    search --no-floppy --fs-uuid --set=root ${UBUNTU_ROOT_UUID}
    if [ -f /boot/vmlinuz -a -f /boot/initrd.img ]; then
        linux /boot/vmlinuz root=UUID=${UBUNTU_ROOT_UUID} ro quiet splash
        initrd /boot/initrd.img
    else
        insmod fat
        insmod chain
        search --no-floppy --fs-uuid --set=root ${NVME_ESP_UUID}
        chainloader /EFI/ubuntu/shimx64.efi
    fi
}
EOF
    chmod 755 /etc/grub.d/11_triboot
}

# Sinh file /etc/grub.d/40_custom (Khởi động lại / Tắt máy)
grub_write_40_custom() {
    cat > /etc/grub.d/40_custom <<'EOF'
#!/bin/sh
exec tail -n +3 $0
# Mục nguồn của theme Triboot

menuentry 'Khởi động lại' --class restart {
    insmod reboot
    reboot
}

menuentry 'Tắt máy' --class shutdown {
    insmod halt
    halt
}
EOF
    chmod 755 /etc/grub.d/40_custom
}

# Sinh mục đầu tiên (09_refind hoặc 09_triboot) để GRUB chainload sang menu ngang
grub_set_chainloader() {
    local target=${1:-refind}
    rm -f /etc/grub.d/09_refind /etc/grub.d/09_triboot
    if [ "$target" = "uefi" ]; then
        cat > /etc/grub.d/09_triboot <<EOF
#!/bin/sh
exec tail -n +3 \$0
# Mục đầu tiên: menu ngang Triboot (ứng dụng UEFI tự viết).
# Lỗi thì GRUB tự rơi xuống mục 1 (Arch Linux).
set fallback=1

menuentry 'Triboot' --class triboot --class efi {
    insmod part_gpt
    insmod fat
    insmod chain
    search --no-floppy --fs-uuid --set=root ${ARCH_ESP_UUID}
    chainloader /EFI/triboot/triboot.efi
}
EOF
        chmod 755 /etc/grub.d/09_triboot
    elif [ "$target" = "kafka-line" ]; then
        cat > /etc/grub.d/09_triboot <<EOF
#!/bin/sh
exec tail -n +3 \$0
# Mục đầu tiên: menu tuyến tàu ngang KAFKA.SYS (ứng dụng UEFI tự viết).
# Lỗi thì GRUB tự rơi xuống mục 1 (Arch Linux).
set fallback=1

menuentry 'KAFKA.SYS' --class kafka --class efi {
    insmod part_gpt
    insmod fat
    insmod chain
    search --no-floppy --fs-uuid --set=root ${ARCH_ESP_UUID}
    chainloader /EFI/kafka/kafka.efi
}
EOF
        chmod 755 /etc/grub.d/09_triboot
    elif [ "$target" = "refind" ]; then
        cat > /etc/grub.d/09_refind <<EOF
#!/bin/sh
exec tail -n +3 \$0
# Mục đầu tiên: mở menu ngang rEFInd. Lỗi thì GRUB tự rơi xuống mục 1 (Arch Linux).
set fallback=1

menuentry 'Triboot' --class triboot --class efi {
    insmod part_gpt
    insmod fat
    insmod chain
    search --no-floppy --fs-uuid --set=root ${ARCH_ESP_UUID}
    chainloader /EFI/refind/refind_x64.efi
}
EOF
        chmod 755 /etc/grub.d/09_refind
    fi
}

# Sao lưu cấu hình GRUB gốc (chỉ lần đầu)
grub_backup_init() {
    if [ ! -f "$BK_GRUB/.done" ]; then
        rm -rf "$BK_GRUB"; mkdir -p "$BK_GRUB"
        [ -f /etc/grub.d/11_triboot ] && cp -a /etc/grub.d/11_triboot "$BK_GRUB/11_triboot"
        [ -d "$GRUB_THEME_DIR" ] && cp -a "$GRUB_THEME_DIR" "$BK_GRUB/theme"
        [ -f "${GRUB_DEFAULT_FILE:-/etc/default/grub}" ] && cp -a "${GRUB_DEFAULT_FILE:-/etc/default/grub}" "$BK_GRUB/grub"
        [ -f /etc/grub.d/40_custom ] && cp -a /etc/grub.d/40_custom "$BK_GRUB/40_custom"
        [ -f /boot/grub/grub.cfg ] && cp -a /boot/grub/grub.cfg "$BK_GRUB/grub.cfg"
        touch "$BK_GRUB/.done"
    fi
}

# Cài đặt theme GRUB dọc truyền thống + các mục 3 OS
grub_install_base() {
    log_info "Cài đặt theme GRUB ($GRUB_THEME_NAME) & các mục khởi động 3 hệ điều hành..."
    grub_backup_init

    rm -rf "$GRUB_THEME_DIR"
    mkdir -p "$GRUB_THEME_DIR"
    [ -f "$ROOT_DIR/$GRUB_THEME_NAME/theme.txt" ] || die "Không có theme $ROOT_DIR/$GRUB_THEME_NAME/theme.txt"
    [ -f "$ROOT_DIR/$GRUB_THEME_NAME/background.png" ] || die "Thiếu background.png trong theme $ROOT_DIR/$GRUB_THEME_NAME"
    compgen -G "$ROOT_DIR/$GRUB_THEME_NAME/*.pf2" >/dev/null || die "Thiếu font .pf2 trong theme $ROOT_DIR/$GRUB_THEME_NAME"
    cp -r "$ROOT_DIR/$GRUB_THEME_NAME/." "$GRUB_THEME_DIR/"
    rm -f "$GRUB_THEME_DIR"/.asset-*

    grub_write_11_triboot
    grub_write_40_custom
    kafka_grub_hook           # hiệu ứng xuất hiện của theme kafka (theme khác: gỡ)

    local grub_file=${GRUB_DEFAULT_FILE:-/etc/default/grub}
    set_grub_opt GRUB_THEME         "\"$GRUB_THEME_DIR/theme.txt\"" "$grub_file"
    set_grub_opt GRUB_GFXMODE       "${RESOLUTION},auto" "$grub_file"
    set_grub_opt GRUB_TIMEOUT       "$MENU_TIMEOUT" "$grub_file"
    set_grub_opt GRUB_TIMEOUT_STYLE "menu" "$grub_file"
    sed -i -E 's|^\s*GRUB_TERMINAL_OUTPUT=.*|#&|' "$grub_file"

    update_grub_cfg
    log_ok "Đã cài đặt GRUB theme và mục boot."
}

# Ẩn các mục thừa trong GRUB (10_linux, 30_uefi-firmware, 31_efi_bootnext) và tạo pacman hook
grub_hide_extra_entries() {
    local target=${1:-uefi}
    log_info "Ẩn các mục thừa trong GRUB và cài đặt chuyển tiếp ($target)..."
    [ -f "$ARCH_ESP_MNT/vmlinuz-linux" ] && [ -f "$ARCH_ESP_MNT/initramfs-linux.img" ] || die "Không thấy kernel Arch trong $ARCH_ESP_MNT"

    if [ ! -f "$BK_FIXMENU/.done" ]; then
        rm -rf "$BK_FIXMENU"; mkdir -p "$BK_FIXMENU"
        cp -a "${GRUB_DEFAULT_FILE:-/etc/default/grub}" "$BK_FIXMENU/grub"
        [ -f /etc/grub.d/11_triboot ] && cp -a /etc/grub.d/11_triboot "$BK_FIXMENU/11_triboot"
        touch "$BK_FIXMENU/.done"
    fi

    grub_set_chainloader "$target"
    grub_write_11_triboot
    for f in $GRUB_HIDE_SCRIPTS; do
        [ -f "/etc/grub.d/$f" ] && chmod -x "/etc/grub.d/$f"
    done

    mkdir -p "$(dirname "$GRUB_HOOK_FILE")"
    cat > "$GRUB_HOOK_FILE" <<EOF
[Trigger]
Type = Package
Operation = Install
Operation = Upgrade
Target = grub

[Action]
Description = Triboot: ẩn mục thừa trong GRUB
When = PostTransaction
Exec = /bin/sh -c 'cd /etc/grub.d && for f in $GRUB_HIDE_SCRIPTS; do [ -f "\$f" ] && chmod -x "\$f"; done; grub-mkconfig -o /boot/grub/grub.cfg.new && grub-script-check /boot/grub/grub.cfg.new && mv -f /boot/grub/grub.cfg.new /boot/grub/grub.cfg'
EOF

    local grub_file=${GRUB_DEFAULT_FILE:-/etc/default/grub}
    set_grub_opt GRUB_DEFAULT       "0" "$grub_file"
    set_grub_opt GRUB_TIMEOUT       "1" "$grub_file"
    set_grub_opt GRUB_TIMEOUT_STYLE "hidden" "$grub_file"

    update_grub_cfg
    log_ok "Đã ẩn mục thừa GRUB và trỏ mặc định vào menu $target."
}

# Tối ưu GRUB trung gian: tắt theme/font/gfxterm, không chờ (GRUB_TIMEOUT=0)
grub_enable_fastboot() {
    log_info "Tối ưu GRUB trung gian (chế độ chữ, không chờ, không nạp theme)..."
    local grub_file=${GRUB_DEFAULT_FILE:-/etc/default/grub}
    set_grub_opt GRUB_TIMEOUT         "0" "$grub_file"
    set_grub_opt GRUB_TIMEOUT_STYLE   "hidden" "$grub_file"
    set_grub_opt GRUB_TERMINAL_OUTPUT "console" "$grub_file"
    sed -i -E 's|^\s*(GRUB_THEME=.*)|#\1|; s|^\s*(GRUB_GFXMODE=.*)|#\1|' "$grub_file"

    update_grub_cfg
    if grep -qE '^\s*(set theme=|loadfont|terminal_output gfxterm)' /boot/grub/grub.cfg; then
        log_warn "grub.cfg vẫn còn theme/gfxterm, hãy kiểm tra lại /etc/default/grub"
    else
        log_ok "GRUB trung gian đã chuyển sang chế độ khởi động tức thì."
    fi
}

# Hoàn tác cấu hình GRUB
grub_undo_fixmenu() {
    if [ -f "$BK_FIXMENU/.done" ]; then
        grub_restore_keys "$BK_FIXMENU/grub" GRUB_DEFAULT GRUB_TIMEOUT GRUB_TIMEOUT_STYLE
        grub_snapshot /etc/grub.d/11_triboot
        if [ -f "$BK_FIXMENU/11_triboot" ]; then cp -a "$BK_FIXMENU/11_triboot" /etc/grub.d/11_triboot; else rm -f /etc/grub.d/11_triboot; fi
        rm -f /etc/grub.d/09_refind /etc/grub.d/09_triboot "$GRUB_HOOK_FILE"
        for f in $GRUB_HIDE_SCRIPTS; do [ -f "/etc/grub.d/$f" ] && chmod +x "/etc/grub.d/$f"; done
        update_grub_cfg
        log_ok "Đã khôi phục menu GRUB từ $BK_FIXMENU."
    else
        log_warn "Không có bản sao lưu $BK_FIXMENU (chưa cài bước này hoặc bản sao lưu đã mất) — bỏ qua"
    fi
}

grub_undo_base() {
    if [ -f "$BK_GRUB/.done" ]; then
        grub_restore_keys "$BK_GRUB/grub" GRUB_THEME GRUB_GFXMODE GRUB_TIMEOUT GRUB_TIMEOUT_STYLE GRUB_TERMINAL_OUTPUT
        grub_snapshot /etc/grub.d/40_custom /etc/grub.d/11_triboot
        if [ -f "$BK_GRUB/40_custom" ]; then cp -a "$BK_GRUB/40_custom" /etc/grub.d/40_custom; else log_warn "Thiếu $BK_GRUB/40_custom — giữ 40_custom hiện tại"; fi
        if [ -f "$BK_GRUB/11_triboot" ]; then cp -a "$BK_GRUB/11_triboot" /etc/grub.d/11_triboot; else rm -f /etc/grub.d/11_triboot; fi
        rm -rf "$GRUB_THEME_DIR"
        rm -f /etc/grub.d/05_kafka_intro
        [ -d "$BK_GRUB/theme" ] && cp -a "$BK_GRUB/theme" "$GRUB_THEME_DIR"
        update_grub_cfg
        log_ok "Đã khôi phục cấu hình GRUB gốc từ $BK_GRUB."
    else
        log_warn "Không có bản sao lưu $BK_GRUB (chưa cài bước này hoặc bản sao lưu đã mất) — bỏ qua"
    fi
}
