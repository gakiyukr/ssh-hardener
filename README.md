# vps_ssh_interactive.sh

一键加固 Linux SSH 配置：自定义端口、密钥认证、防火墙放行、自动回滚。

## 快速开始

```bash
# 交互模式（按提示输入）
sudo bash vps_ssh_interactive.sh

# 参数模式（从 GitHub 拉取公钥）
sudo bash vps_ssh_interactive.sh -p 2333 -k 'https://github.com/你的用户名.keys'

# 参数模式（直接指定公钥字符串）
sudo bash vps_ssh_interactive.sh -p 2333 -k 'ssh-ed25519 AAAA...'

# 自动化模式（跳过确认）
sudo bash vps_ssh_interactive.sh -p 2333 -k 'https://github.com/你的用户名.keys' -n
```

## 参数

| 参数                | 简写 | 说明                                       |
| ------------------- | ---- | ------------------------------------------ |
| `--port`            | `-p` | SSH 端口，1-65535，默认 2333               |
| `--key`             | `-k` | 公钥来源，支持 HTTPS URL 或 SSH 公钥字符串 |
| `--user`            | `-u` | 目标用户，默认 root 或当前 sudo 用户       |
| `--non-interactive` | `-n` | 跳过确认，直接执行                         |
| `--help`            | `-h` | 显示帮助                                   |

## `-k` 支持两种格式

脚本自动识别：

- **HTTPS URL**：以 `https://` 或 `http://` 开头

  ```bash
  -k 'https://github.com/用户名.keys'
  -k 'https://gitee.com/用户名.keys'
  ```

- **SSH 公钥字符串**：以 `ssh-` 开头

  ```bash
  -k 'ssh-rsa AAAAB3NzaC1yc2E...'
  -k 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5...'
  ```

## 脚本做了什么

- 修改前**自动备份**原配置：`/etc/ssh/sshd_config.bak.20260222-120000`；同時備份 `authorized_keys`（若存在）
- 將 SSH 埠改為指定值
- 強制密鑰認證，停用密碼登入
- 覆寫 `authorized_keys`（僅保留你指定的公鑰）
- 自動放行防火牆埠（UFW / firewalld）
- 如 SELinux 為 Enforcing，自動配置埠策略
- **配置校驗**：重啟前校驗新配置有效性，**失敗自動完整回滾**（還原 `sshd_config`，且有舊值時還原 `authorized_keys`、無舊值時刪除新檔）
- 偏好 `reload` 保持現有連線，失敗才 `restart`

## 常用场景

### 新服务器首次配置

```bash
sudo bash vps_ssh_interactive.sh
```

交互模式逐步输入，适合手动作业。

### 配合 GitHub 公钥，一键完成

```bash
sudo bash vps_ssh_interactive.sh \
  -p 2222 \
  -k 'https://github.com/你的用户名.keys' \
  -n
```

### 指定非 root 用户

```bash
sudo bash vps_ssh_interactive.sh \
  -p 2333 \
  -k 'ssh-rsa AAAAB3NzaC1yc2E...' \
  -u ubuntu \
  -n
```

### 嵌入自动化部署脚本

```bash
PUB_KEY=$(cat ~/.ssh/id_ed25519.pub)
sudo bash vps_ssh_interactive.sh -p 2333 -k "$PUB_KEY" -n
```

## 执行后

```bash
ssh -p 2333 user@服务器IP
```

## 回滾

腳本會在修改前自動備份原配置與 `authorized_keys`。如果出問題：

```bash
# 查看所有備份
ls /etc/ssh/sshd_config.bak.*

# 還原指定備份（含 authorized_keys）
sudo cp /etc/ssh/sshd_config.bak.20260101-120000 /etc/ssh/sshd_config
sudo systemctl restart sshd
```

若 `authorized_keys` 曾被改過，腳本也會在同一時刻備份（`authorized_keys.bak.YYYYMMDD-HHMMSS`），回滾時一併還原；若原先不存在，校驗失敗會自動刪除本次寫入的新檔。請見腳本中 `sshd -t` 失敗的回滾段。

## 环境要求

- Linux（Debian/Ubuntu/CentOS/RHEL 等）
- OpenSSH 服务端已安装
- curl
- root 权限

## 注意事项

- **公鑰來源與誠信校驗**：腳本會在寫入 `authorized_keys` 前先用 `ssh-keygen -l -f` 解析驗證。URL 模式下，若 curl 回來的不是合法 SSH 公鑰（例如 404 頁面、劫持響應、空檔案），腳本會直接報錯並中斷，不會寫入 `authorized_keys`。
- **目標用戶校驗**：若 `-u` 指定的使用者不存在，腳本會直接報錯中斷，不會在根目錄誤建 `/.ssh`。
- 云服务器需在安全组中放行新端口（TCP）
- 执行后务必新开终端测试，**不要关闭当前会话**，以防配置出问题时无法恢复
