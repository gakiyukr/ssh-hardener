#!/usr/bin/env bash
# SSH 加固脚本（交互版 + 参数版）：
# - 允许用户自定义 SSH 端口
# - 允许用户自定义公钥来源（HTTPS 链接或 SSH 公钥字符串）
# - 强制仅使用密钥认证
# - 保留回滚能力
#
# 用法：
#   交互模式：sudo bash $0
#   参数模式：sudo bash $0 --port 2333 --key '<SSH公钥或HTTPS链接>' [--non-interactive]
#
# 参数说明：
#   -p, --port <端口>        指定 SSH 端口；省略则保持现有端口不变
#   -k, --key <公钥或URL>    指定公钥来源，可重复指定（ssh-/ecdsa-/sk- 公钥或 https:// 链接）
#   -u, --user <用户名>      指定目标用户（默认: root）
#   -n, --non-interactive    跳过确认，直接执行
#   -a, --append             追加模式：保留现有 authorized_keys，不覆盖
#       --sshd               修改 sshd 配置；默认只写公钥
#   -K, --keys-only          只更新 authorized_keys（默认行为）
#       --harden             修改配置并额外加固：认证尝试次数、登录超时、闲置断线等
#   -h, --help              显示此帮助信息
#
# 示例：
#   sudo bash $0 --port 2333 --key 'https://github.com/username.keys'
#   sudo bash $0 -k 'ssh-ed25519 AAAA...' -n            # 只换 key，不动端口
#   sudo bash $0 -K -a -k 'https://github.com/user.keys' -n  # 只追加 key

# Bash 安全模式（暂不启用 -u，因为需要处理可选参数）
set -eo pipefail

SSHD_CONFIG="/etc/ssh/sshd_config"
BACKUP_SUFFIX="$(date +%Y%m%d-%H%M%S)"

log() { echo -e "\033[1;32m[INFO]\033[0m $*"; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $*"; }
err() { echo -e "\033[1;31m[ERR ]\033[0m $*" >&2; }
command_exists() { command -v "$1" >/dev/null 2>&1; }

# 取得单一来源的金钥内容：URL 走 curl，其余视为公钥字符串（可含多行）
fetch_keys() {
  local src="$1"
  if [[ "$src" =~ ^https?:// ]]; then
    curl -fsSL --max-time 30 "$src" | tr -d '\r'
  else
    printf '%s\n' "$src"
  fi
}

# 移除注释行、空行并去重，避免把 sshid.io 的 "#ssh.id" 元数据写进 authorized_keys
normalize_keys() {
  printf '%s\n' "$1" | awk 'NF && $0 !~ /^[[:space:]]*#/' | sort -u
}

# 校验公钥内容：逐行交给 ssh-keygen 解析，覆盖 ssh-/ecdsa-/sk- 全系列
# 缺少 ssh-keygen 时退回算法前缀检查，仍允许 ecdsa- 与 sk-
validate_authorized_keys() {
  local content="$1"
  local tmp line bad=0
  [[ -n "${content//[[:space:]]/}" ]] || return 1
  tmp="$(mktemp)" || return 1
  if ! printf '%s\n' "$content" > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  if command_exists ssh-keygen; then
    while IFS= read -r line; do
      [[ -z "${line//[[:space:]]/}" ]] && continue
      printf '%s\n' "$line" > "${tmp}.one"
      if ! ssh-keygen -l -f "${tmp}.one" >/dev/null 2>&1; then
        bad=1
        break
      fi
    done < "$tmp"
    rm -f "${tmp}.one"
  elif ! awk 'NF && $0 !~ /^[[:space:]]*(#|ssh-|ecdsa-|sk-)/ { exit 1 }' "$tmp"; then
    bad=1
  fi
  rm -f "$tmp"
  return "$bad"
}

# 显示帮助信息
show_help() {
  cat << 'EOF'
SSH 加固脚本 - 交互版 + 参数版

用法：
  sudo bash vps_ssh_interactive.sh [选项]

选项：
  -p, --port <端口>        指定 SSH 端口；省略则保持现有端口
  -k, --key <公钥或URL>    指定公钥来源，可重复指定（ssh-/ecdsa-/sk- 公钥或 https:// 链接）
  -u, --user <用户名>      指定目标用户（默认: root）
  -n, --non-interactive    跳过确认，直接执行（需要配合 -k）
  -a, --append             追加模式：保留现有 authorized_keys，只补入新公钥
      --sshd               修改 sshd 配置；默认只写公钥
  -K, --keys-only          只更新 authorized_keys（默认行为）
      --harden             修改配置并额外加固：认证尝试次数、登录超时、闲置断线等
  -h, --help              显示此帮助信息

示例：
  # 交互模式
  sudo bash vps_ssh_interactive.sh

  # 默认：只写公钥，不改任何 SSH 配置
  sudo bash vps_ssh_interactive.sh -k 'ssh-ed25519 AAAA...'

  # 追加公钥
  sudo bash vps_ssh_interactive.sh -a -k 'https://github.com/username.keys' -n

  # 修改基础 SSH 配置（不改端口）
  sudo bash vps_ssh_interactive.sh --sshd -k 'ssh-ed25519 AAAA...' -n

  # 改端口（隐含 --sshd）
  sudo bash vps_ssh_interactive.sh -p 2333 --key 'https://github.com/username.keys' -n

  # 多来源 + 改端口
  sudo bash vps_ssh_interactive.sh -p 2333 \
    -k 'https://github.com/gakiyukr.keys' \
    -k 'https://sshid.io/gakiyukr' -n

  # 额外加固（隐含 --sshd）
  sudo bash vps_ssh_interactive.sh -p 2333 -k 'ssh-ed25519 AAAA...' --harden -n

  # 指定目标用户（默认只写该用户的公钥）
  sudo bash vps_ssh_interactive.sh -k 'ssh-rsa AAAA...' -u myuser -n
EOF
}

# 初始化参数
TARGET_PORT=""
KEY_SOURCES=()
TARGET_USER_OVERRIDE=""
INTERACTIVE_MODE=true
APPEND_MODE=false
KEYS_ONLY=false
CONFIGURE_SSHD=false
HARDEN=false

# 解析命令行参数
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--port)
      [[ $# -ge 2 ]] || { err "缺少 --port 的参数"; exit 1; }
      TARGET_PORT="$2"
      CONFIGURE_SSHD=true
      shift 2
      ;;
    -k|--key)
      [[ $# -ge 2 ]] || { err "缺少 --key 的参数"; exit 1; }
      KEY_SOURCES+=("$2")
      shift 2
      ;;
    -u|--user)
      [[ $# -ge 2 ]] || { err "缺少 --user 的参数"; exit 1; }
      TARGET_USER_OVERRIDE="$2"
      shift 2
      ;;
    -n|--non-interactive)
      INTERACTIVE_MODE=false
      shift
      ;;
    -a|--append)
      APPEND_MODE=true
      shift
      ;;
    -K|--keys-only)
      KEYS_ONLY=true
      shift
      ;;
    --sshd)
      CONFIGURE_SSHD=true
      shift
      ;;
    --harden)
      HARDEN=true
      CONFIGURE_SSHD=true
      shift
      ;;
    -h|--help)
      show_help
      exit 0
      ;;
    *)
      err "未知参数: $1"
      show_help
      exit 1
      ;;
  esac
done

# 默认只写公钥；--sshd、--harden 或 -p 才修改 SSH 配置
if $KEYS_ONLY && $CONFIGURE_SSHD; then
  err "-K/--keys-only 不能与 --sshd、--harden 或 --port 同时使用"
  exit 1
fi
if ! $CONFIGURE_SSHD; then
  KEYS_ONLY=true
fi

# 必须以 root 运行
if [[ $EUID -ne 0 ]]; then
  err "请使用 root 运行：sudo bash $0"
  exit 1
fi

# 需要 curl 来拉取远程公钥
if ! command_exists curl; then
  err "缺少依赖 curl，请先安装。"
  exit 1
fi

SSHD_DIR="$(dirname "$SSHD_CONFIG")"
DROPIN_DIR="$SSHD_DIR/sshd_config.d"
DROPIN_FILE="$DROPIN_DIR/00-ssh-hardener.conf"
DROPIN_BAK="${DROPIN_FILE}.bak.${BACKUP_SUFFIX}"
INLINE_BEGIN="# BEGIN ssh-hardener"
INLINE_END="# END ssh-hardener"

# keys-only 只写 authorized_keys，不需要 sshd 配置与服务
if ! $KEYS_ONLY; then
  if [[ ! -f "$SSHD_CONFIG" ]]; then
    err "找不到 $SSHD_CONFIG，可能尚未安装 OpenSSH 服务端。"
    exit 1
  fi
  SSH_SERVICE="sshd"
  if command_exists systemctl && systemctl list-unit-files | grep -q "^ssh\.service"; then
    SSH_SERVICE="ssh"
  fi
fi

# 从 sshd 解析后的生效配置读取端口
get_current_port() {
  if command_exists sshd; then
    sshd -T 2>/dev/null | awk '/^port / { print $2; exit }'
  fi
}

CURRENT_PORT=""
if ! $KEYS_ONLY; then
  CURRENT_PORT="$(get_current_port || true)"
  CURRENT_PORT="${CURRENT_PORT:-22}"
  log "当前 SSH 端口：$CURRENT_PORT"
fi

# ============================================
# 处理目标端口
# ============================================

if $KEYS_ONLY; then
  if [[ -n "$TARGET_PORT" ]]; then
    warn "--keys-only 下忽略 --port"
    TARGET_PORT=""
  fi
  if $HARDEN; then
    warn "--keys-only 下忽略 --harden"
    HARDEN=false
  fi
else
  if $INTERACTIVE_MODE && [[ -z "$TARGET_PORT" ]]; then
    read -p "请输入目标 SSH 端口（回车保持 ${CURRENT_PORT}）: " TARGET_PORT_INPUT
    TARGET_PORT="$TARGET_PORT_INPUT"
  fi
  if [[ -n "$TARGET_PORT" ]]; then
    if ! [[ "$TARGET_PORT" =~ ^[0-9]+$ ]] || (( TARGET_PORT < 1 || TARGET_PORT > 65535 )); then
      err "无效的端口号：$TARGET_PORT"
      exit 1
    fi
    log "将使用端口：$TARGET_PORT"
  else
    log "保持现有端口：$CURRENT_PORT"
  fi
fi

# ============================================
# 处理公钥来源
# ============================================

AUTH_KEYS_CONTENT=""

if $INTERACTIVE_MODE && [[ ${#KEY_SOURCES[@]} -eq 0 ]]; then
  # 交互模式：提示用户选择公钥来源方式
  echo
  echo "请选择公钥来源方式："
  echo "1. HTTPS 链接（可以是 GitHub、Gitee、sshid.io 等）"
  echo "2. SSH 公钥字符串（ssh-/ecdsa-/sk- 开头）"
  echo "3. 多个来源（逐一输入，输入空行结束）"

  read -p "请选择 (1/2/3): " KEY_SOURCE_CHOICE

  case "$KEY_SOURCE_CHOICE" in
    1)
      # HTTPS 链接方式
      read -p "请输入 HTTPS 链接: " KEY_URL
      if [[ -z "$KEY_URL" ]]; then
        err "URL 不能为空"
        exit 1
      fi
      KEY_SOURCES+=("$KEY_URL")
      ;;
    2)
      # SSH 公钥字符串
      read -p "请输入 SSH 公钥 (ssh-/ecdsa-/sk-...): " SSH_KEY_STRING
      if [[ -z "$SSH_KEY_STRING" ]]; then
        err "公钥不能为空"
        exit 1
      fi
      KEY_SOURCES+=("$SSH_KEY_STRING")
      ;;
    3)
      # 多个来源
      echo "逐一输入公钥或链接（输入空行结束）:"
      while true; do
        read -p "公钥/链接: " KEY_INPUT
        
        if [[ -z "$KEY_INPUT" ]]; then
          break
        fi
        # 只接受链接或公钥，其余跳过，避免误输入写进 authorized_keys
        if [[ "$KEY_INPUT" =~ ^https?:// || "$KEY_INPUT" =~ ^(ssh-|ecdsa-|sk-) ]]; then
          KEY_SOURCES+=("$KEY_INPUT")
        else
          warn "跳过无效内容：$KEY_INPUT"
        fi
      done
      ;;
    *)
      err "无效选择"
      exit 1
      ;;
  esac

fi

if [[ ${#KEY_SOURCES[@]} -eq 0 ]]; then
  err "必须使用 --key 指定至少一个公钥来源"
  exit 1
fi

# 逐个来源累加；URL 走 curl，其余按公钥字符串处理
for src in "${KEY_SOURCES[@]}"; do
  if [[ "$src" =~ ^https?:// ]]; then
    log "正在从 $src 获取公钥..."
  else
    log "已读取 SSH 公钥参数"
  fi
  if ! fetched="$(fetch_keys "$src")"; then
    err "获取公钥失败：$src"
    exit 1
  fi
  AUTH_KEYS_CONTENT+="${fetched}"$'\n'
done

AUTH_KEYS_CONTENT="$(normalize_keys "$AUTH_KEYS_CONTENT")"

if [[ -z "$AUTH_KEYS_CONTENT" ]]; then
  err "没有获取到有效的公钥"
  exit 1
fi

# 逐行交给 ssh-keygen 解析，覆盖 ssh-/ecdsa-/sk- 全系列
# URL 返回 404 页或 HTML 时会在逐行校验阶段被挡下
if ! validate_authorized_keys "$AUTH_KEYS_CONTENT"; then
  err "公钥内容无效：未通过格式校验。每行必须为可解析的 SSH 公钥（ssh-、ecdsa-、sk- 等）。"
  exit 1
fi

log "已成功读取公钥内容"

# ============================================
# 确认执行
# ============================================
if $APPEND_MODE; then KEY_MODE="追加（保留现有）"; else KEY_MODE="覆写"; fi
if $KEYS_ONLY; then RUN_MODE="仅公钥"; else RUN_MODE="完整加固"; fi
if $HARDEN; then HARDEN_MODE="开"; else HARDEN_MODE="关"; fi
echo
echo "========== 执行摘要 =========="
echo "运行模式: $RUN_MODE"
if ! $KEYS_ONLY; then
  echo "SSH 端口: ${TARGET_PORT:-保持现有（$CURRENT_PORT）}"
  echo "额外加固: $HARDEN_MODE"
  echo "备份文件: ${SSHD_CONFIG}.bak.${BACKUP_SUFFIX}"
fi
echo "公钥模式: $KEY_MODE"
echo "公钥行数: $(echo "$AUTH_KEYS_CONTENT" | wc -l)"
echo "=============================="
echo

# 如果是非交互模式，直接执行；否则提示用户确认
if ! $INTERACTIVE_MODE; then
  log "非交互模式，将直接执行..."
else
  read -p "确认上述设置？(y/n): " CONFIRM
  if [[ "$CONFIRM" != "y" && "$CONFIRM" != "Y" ]]; then
    log "已取消操作"
    exit 0
  fi
fi

# 默认写入 root；需要其他用户时用 -u 明确指定
TARGET_USER="${TARGET_USER_OVERRIDE:-root}"

# 校验目标用户存在，避免在根目录误建 /.ssh
if ! getent passwd "$TARGET_USER" >/dev/null 2>&1; then
  err "目标用户不存在：$TARGET_USER"
  exit 1
fi

if [[ "$TARGET_USER" == "root" ]]; then
  TARGET_HOME="/root"
else
  TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
fi

if [[ -z "$TARGET_HOME" ]]; then
  err "无法确定用户 $TARGET_USER 的主目录"
  exit 1
fi

SSH_DIR="$TARGET_HOME/.ssh"
AUTH_KEYS="$SSH_DIR/authorized_keys"
AUTH_KEYS_BAK="${AUTH_KEYS}.bak.${BACKUP_SUFFIX}"

# 写入公钥前先备份原 authorized_keys（若存在）
if [[ -f "$AUTH_KEYS" ]]; then
  cp -a "$AUTH_KEYS" "$AUTH_KEYS_BAK"
  log "已创建 authorized_keys 备份：$AUTH_KEYS_BAK"
fi

# 写入公钥：默认覆写；追加模式保留现有内容，仅补入尚未出现的行
write_authorized_keys() {
  local target="$1"
  local content="$2"
  local keyline
  if $APPEND_MODE; then
    [[ -f "$target" ]] || : > "$target"
    while IFS= read -r keyline; do
      [[ -z "${keyline//[[:space:]]/}" ]] && continue
      grep -Fqx -- "$keyline" "$target" || printf '%s\n' "$keyline" >> "$target"
    done <<< "$content"
    log "已追加公钥（保留原有内容）：$target"
  else
    printf "%s\n" "$content" > "$target"
    log "已覆写 authorized_keys：$target"
  fi
}

install -d -m 700 "$SSH_DIR"
write_authorized_keys "$AUTH_KEYS" "$AUTH_KEYS_CONTENT"
chmod 600 "$AUTH_KEYS"
chown "$TARGET_USER:" "$SSH_DIR" "$AUTH_KEYS"

if $KEYS_ONLY; then
  echo
  log "========== 完成（仅更新公钥）=========="
  log "authorized_keys：$AUTH_KEYS"
  exit 0
fi

# ============================================
# 执行配置修改
# ============================================

# 公钥已写入并校验通过，此时才修改 sshd 配置；失败回滚不会留下无密钥的登录方式
if ! $KEYS_ONLY; then
  # 先备份配置
  cp -a "$SSHD_CONFIG" "${SSHD_CONFIG}.bak.${BACKUP_SUFFIX}"
  log "已创建备份：${SSHD_CONFIG}.bak.${BACKUP_SUFFIX}"

  # 有 Include sshd_config.d 时写 drop-in（first-wins，00- 最先载入）；
  # 否则在主档第一个 Match 之前插入标记块
  use_dropin() {
    [[ -d "$DROPIN_DIR" ]] && grep -qiE "^[[:space:]]*Include[[:space:]]+.*sshd_config\.d" "$SSHD_CONFIG"
  }

  # Port 允许重复出现，旧行必须注掉，否则会同时监听多个端口
  comment_global_ports() {
    sed -ri 's/^[[:space:]]*Port[[:space:]].*/# &/I' "$SSHD_CONFIG"
  }

  write_inline_block() {
    local config="$1"
    local block="$2"
    local first_match
    local tmp
    sed -i "/^${INLINE_BEGIN}$/,/^${INLINE_END}$/d" "$config"
    first_match="$(grep -niE '^[[:space:]]*Match[[:space:]]' "$config" | head -n1 | cut -d: -f1 || true)"
    tmp="$(mktemp)"
    if [[ -n "$first_match" ]]; then
      head -n $((first_match - 1)) "$config" > "$tmp"
      printf '%s\n' "$block" >> "$tmp"
      tail -n +"$first_match" "$config" >> "$tmp"
    else
      cat "$config" > "$tmp"
      printf '%s\n' "$block" >> "$tmp"
    fi
    cat "$tmp" > "$config"
    rm -f "$tmp"
  }

  build_block() {
    printf '%s\n' "$INLINE_BEGIN"
    if [[ -n "$TARGET_PORT" ]]; then
      printf 'Port %s\n' "$TARGET_PORT"
    fi
    printf 'PubkeyAuthentication yes\n'
    if [[ "$TARGET_USER" == "root" ]]; then
      printf 'PermitRootLogin prohibit-password\n'
    fi
    grep -qiE '^[[:space:]]*UsePAM[[:space:]]' "$SSHD_CONFIG" || printf 'UsePAM yes\n'
    grep -qiE '^[[:space:]]*AuthorizedKeysFile[[:space:]]' "$SSHD_CONFIG" || printf 'AuthorizedKeysFile .ssh/authorized_keys\n'
    if $HARDEN; then
      printf 'MaxAuthTries 5\n'
      printf 'LoginGraceTime 30\n'
      printf 'PermitEmptyPasswords no\n'
      printf 'ClientAliveInterval 600\n'
      printf 'ClientAliveCountMax 5\n'
    fi
    printf '%s\n' "$INLINE_END"
  }

  SSHD_BLOCK="$(build_block)"

  if [[ -n "$TARGET_PORT" ]]; then
    comment_global_ports
  fi

  if use_dropin; then
    if [[ -f "$DROPIN_FILE" ]]; then
      cp -a "$DROPIN_FILE" "$DROPIN_BAK"
      log "已备份 drop-in：$DROPIN_BAK"
    fi
    printf '%s\n' "$SSHD_BLOCK" > "$DROPIN_FILE"
    chmod 644 "$DROPIN_FILE"
    if command_exists restorecon; then
      restorecon "$DROPIN_FILE" 2>/dev/null || true
    fi
    log "已写入 drop-in：$DROPIN_FILE"
  else
    write_inline_block "$SSHD_CONFIG" "$SSHD_BLOCK"
    log "已插入配置块：$SSHD_CONFIG（第一个 Match 之前）"
  fi
fi

# ============================================
# 防火墙配置
# ============================================

open_firewall_port() {
  local port="$1"

  if command_exists ufw && ufw status 2>/dev/null | grep -q "Status: active"; then
    if ! ufw status | grep -qE "[[:space:]]${port}/tcp"; then
      yes | ufw allow "${port}/tcp" >/dev/null 2>&1 || true
      log "UFW 已放行 ${port}/tcp"
    else
      log "UFW 已存在 ${port}/tcp 规则"
    fi
  fi

  if command_exists firewall-cmd && systemctl is-active --quiet firewalld; then
    if ! firewall-cmd --list-ports | tr ' ' '\n' | grep -qx "${port}/tcp"; then
      firewall-cmd --permanent --add-port="${port}/tcp" >/dev/null
      firewall-cmd --reload >/dev/null
      log "firewalld 已放行 ${port}/tcp"
    else
      log "firewalld 已存在 ${port}/tcp 规则"
    fi
  fi
}

if [[ -n "$TARGET_PORT" ]]; then
  open_firewall_port "$TARGET_PORT"
  if [[ "$CURRENT_PORT" != "$TARGET_PORT" ]]; then
    open_firewall_port "$CURRENT_PORT"
  fi
fi

# ============================================
# SELinux 配置
# ============================================

handle_selinux() {
  local port="$1"
  if command_exists getenforce && [[ "$(getenforce 2>/dev/null || echo Permissive)" == "Enforcing" ]]; then
    if command_exists semanage; then
      if ! semanage port -l | awk '$1=="ssh_port_t" { print $0 }' | grep -qw "$port"; then
        semanage port -a -t ssh_port_t -p tcp "$port" 2>/dev/null || \
          semanage port -m -t ssh_port_t -p tcp "$port"
        log "SELinux 已允许 ssh_port_t 使用 ${port}/tcp"
      else
        log "SELinux 已允许 ssh_port_t 使用 ${port}/tcp"
      fi
    else
      warn "SELinux 处于 Enforcing，但缺少 semanage。"
      warn "请安装 policycoreutils-python-utils 后执行："
      warn "  semanage port -a -t ssh_port_t -p tcp ${port}"
    fi
  fi
}

if [[ -n "$TARGET_PORT" ]]; then
  handle_selinux "$TARGET_PORT"
  if [[ "$CURRENT_PORT" != "$TARGET_PORT" ]]; then
    handle_selinux "$CURRENT_PORT"
  fi
fi

# ============================================
# 配置校验与服务重启
# ============================================

if command_exists sshd; then
  if ! sshd -t -f "$SSHD_CONFIG"; then
    err "sshd 配置校验失败，正在完整回滚。"
    cp -a "${SSHD_CONFIG}.bak.${BACKUP_SUFFIX}" "$SSHD_CONFIG"
    if use_dropin; then
      if [[ -f "$DROPIN_BAK" ]]; then
        cp -a "$DROPIN_BAK" "$DROPIN_FILE"
      else
        rm -f "$DROPIN_FILE"
      fi
    fi
    # authorized_keys 若曾有旧值则还原；若原先不存在则删除新文件
    if [[ -f "$AUTH_KEYS_BAK" ]]; then
      cp -a "$AUTH_KEYS_BAK" "$AUTH_KEYS"
      log "已回滚 authorized_keys：$AUTH_KEYS"
    else
      rm -f "$AUTH_KEYS"
      log "已回滚：移除本次写入的 authorized_keys"
    fi
    exit 1
  fi
else
  warn "未找到 sshd 命令，跳过配置校验。"
fi

# 重载或重启 SSH 服务
if command_exists systemctl; then
  if ! { systemctl reload "$SSH_SERVICE" 2>/dev/null || systemctl restart "$SSH_SERVICE"; }; then
    err "SSH 服务重载失败，请立即检查：systemctl status $SSH_SERVICE"
    exit 1
  fi
elif command_exists service; then
  if ! { service "$SSH_SERVICE" reload 2>/dev/null || service "$SSH_SERVICE" restart; }; then
    err "SSH 服务重载失败，请立即检查服务状态。"
    exit 1
  fi
fi
log "SSH 服务已重载/重启。"

# 核对 sshd 解析后的生效值，而不只是语法
verify_effective() {
  local out
  local rc=0
  local prl
  if ! command_exists sshd; then
    warn "未找到 sshd，跳过生效值校验。"
    return 0
  fi
  if ! out="$(sshd -T 2>/dev/null)"; then
    warn "sshd -T 失败，跳过生效值校验。"
    return 0
  fi
  check_eff() {
    local key="$1"
    local want="$2"
    local got
    got="$(printf '%s\n' "$out" | awk -v k="$key" '$1==k { print $2; exit }')"
    if [[ -z "$got" ]]; then
      warn "生效值缺失：$key（当前版本可能不支持）"
      return 0
    fi
    if [[ "$got" == "$want" ]]; then
      log "生效值：$key $got"
    else
      warn "生效值不符：$key=$got（期望 $want）"
      rc=1
    fi
  }
  check_eff pubkeyauthentication yes
  if [[ "$TARGET_USER" == "root" ]]; then
    prl="$(printf '%s\n' "$out" | awk '$1=="permitrootlogin" { print $2; exit }')"
    if [[ "$prl" == "prohibit-password" || "$prl" == "without-password" ]]; then
      log "生效值：permitrootlogin $prl"
    else
      warn "生效值不符：permitrootlogin=$prl（期望 prohibit-password）"
      rc=1
    fi
  fi
  if [[ -n "$TARGET_PORT" ]]; then
    check_eff port "$TARGET_PORT"
  fi
  if $HARDEN; then
    check_eff maxauthtries 5
    check_eff clientaliveinterval 600
    check_eff clientalivecountmax 5
  fi
  return "$rc"
}

if ! verify_effective; then
  warn "部分配置未按预期生效，请检查 $SSHD_CONFIG 与 ${DROPIN_DIR}/*.conf"
fi

# 检查端口监听
if [[ -n "$TARGET_PORT" ]] && command_exists ss; then
  sleep 1
  if ss -ltn | awk '{print $4}' | grep -q ":${TARGET_PORT}\$"; then
    log "检测到 ${TARGET_PORT}/tcp 正在监听。"
  else
    warn "未检测到 ${TARGET_PORT} 监听，请手动检查："
    warn "  ss -ltn | grep :${TARGET_PORT}"
  fi
fi

echo
log "========== 完成 =========="
log "请在新终端测试："
if [[ -n "$TARGET_PORT" ]]; then
  log "  ssh -p ${TARGET_PORT} ${TARGET_USER}@<服务器IP>"
else
  log "  ssh ${TARGET_USER}@<服务器IP>"
fi
# 回滚必须同时还原主档与 drop-in：只还原主档时，first-wins 的 drop-in 仍会覆盖配置
log "如需回滚（当前会话内）："
log "  cp -a ${SSHD_CONFIG}.bak.${BACKUP_SUFFIX} ${SSHD_CONFIG}"
if use_dropin; then
  if [[ -f "$DROPIN_BAK" ]]; then
    log "  cp -a ${DROPIN_BAK} ${DROPIN_FILE}"
  else
    log "  rm -f ${DROPIN_FILE}"
  fi
fi
log "  systemctl reload ${SSH_SERVICE}"
log "如果使用云安全组，请确保 ${TARGET_PORT:-$CURRENT_PORT}/tcp 已放行。"
