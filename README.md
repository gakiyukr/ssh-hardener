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

# 多来源（-k 可重复，GitHub + sshid）
sudo bash vps_ssh_interactive.sh -p 2333 \
  -k 'https://github.com/gakiyukr.keys' \
  -k 'https://sshid.io/gakiyukr' -n

# 追加模式（-a 保留现有 authorized_keys，再加入第三个来源）
sudo bash vps_ssh_interactive.sh -p 2333 -a \
  -k 'https://sshid.io/gakiyukr/ED25519' -n

# 只换 key，不改端口（省略 -p）
sudo bash vps_ssh_interactive.sh -k 'ssh-ed25519 AAAA...'

# 只追加公钥，完全不碰 SSH 服务配置
sudo bash vps_ssh_interactive.sh -K -a -k 'https://github.com/你的用户名.keys' -n

# 改端口并额外加固
sudo bash vps_ssh_interactive.sh -p 2333 -k 'https://github.com/你的用户名.keys' --harden -n

# 自动化模式（跳过确认）
sudo bash vps_ssh_interactive.sh -p 2333 -k 'https://github.com/你的用户名.keys' -n
```

## 参数

| 参数                | 简写 | 说明                                       |
| ------------------- | ---- | ------------------------------------------ |
| `--port`            | `-p` | SSH 端口，1-65535；省略则保持现有端口      |
| `--key`             | `-k` | 公钥来源，可重复指定；支持 HTTPS URL 或 SSH 公钥字符串 |
| `--user`            | `-u` | 目标用户，默认 root 或当前 sudo 用户       |
| `--non-interactive` | `-n` | 跳过确认，直接执行                         |
| `--append`          | `-a` | 追加模式：保留现有 authorized_keys，只补入新公钥 |
| `--keys-only`       | `-K` | 只更新 authorized_keys，不修改 SSH 服务配置 |
| `--harden`          |      | 额外加固：root 登录限制、认证尝试次数、登录超时等 |
| `--help`            | `-h` | 显示帮助                                   |

## `-k` 支持 URL、公钥字符串，且可重复

脚本自动识别来源类型；`-k` 出现多次时按顺序合并，剥离注释行、去重后写入同一份 `authorized_keys`。

- **HTTPS URL**：以 `https://` 或 `http://` 开头

  ```bash
  -k 'https://github.com/用户名.keys'
  -k 'https://gitee.com/用户名.keys'
  ```

- **SSH 公钥字符串**：以 `ssh-`、`ecdsa-` 或 `sk-` 开头

  ```bash
  -k 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5...'
  -k 'ecdsa-sha2-nistp256 AAAA...'
  -k 'sk-ecdsa-sha2-nistp256@openssh.com AAAA...'
  ```

- **多個來源**：重复 `-k` 即可

  ```bash
  -k 'https://github.com/用户名.keys' -k 'https://sshid.io/用户名'
  ```

- **追加而非覆写**：默认覆写 `authorized_keys`；加 `-a` 保留原有内容，只补入尚未出现的行（整行去重）

## 脚本做了什么

- 修改前**自动备份** `sshd_config` 与 `authorized_keys`（若存在）；写 drop-in 时也备份旧文件
- **端口可选**：给 `-p` 才改；省略则保持现有端口。交互模式下直接回车同样保持不变
- 强制密钥认证、停用密码与交互式认证；`--harden` 追加 root 登录限制、认证尝试次数、登录超时等
- 写入 `authorized_keys`：默认覆写（仅保留所有 `-k` 指定的公钥，去重后写入）；加 `-a` 则追加，保留原有内容并整行去重；`-K` 只做这一步
- 自动放行防火墙端口（UFW / firewalld）与 SELinux 端口策略，仅在改端口时
- **配置写入策略**：主档含 `Include sshd_config.d` 时写 `00-ssh-hardener.conf`（先出现者生效，00- 最先载入）；否则在主档第一个 `Match` 之前插入标记块。旧 `Port` 行会被注释，避免同时监听多个端口
- **配置校验**：`sshd -t` 失败自动回滚（主档与 drop-in）；重载后再用 `sshd -T` 核对实际生效值
- 偏好 `reload` 保持现有连接，失败才 `restart`

## 端口处理

| 需求 | 做法 |
|---|---|
| 改端口 | `-p 2333`；交互模式下输入端口 |
| 不改端口 | 省略 `-p`；交互模式直接回车 |
| 只换 key | 加 `-K`，端口与 sshd 配置完全不碰 |

OpenSSH 的 `Port` 可以出现多次，多行会同时监听多个端口。因此改端口时脚本会先注释主档中所有全局 `Port` 行，再写入新值；不改端口时不碰任何 `Port` 行。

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

### 同时使用 GitHub 与 sshid.io 的公钥

```bash
sudo bash vps_ssh_interactive.sh \
  -p 2333 \
  -k 'https://github.com/gakiyukr.keys' \
  -k 'https://sshid.io/gakiyukr' \
  -n
```

GitHub 返回 Ed25519/RSA，sshid.io 返回 ECDSA 与 ECDSA-SK；脚本逐行用 `ssh-keygen` 校验后合并去重。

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
ls /etc/ssh/sshd_config.d/00-ssh-hardener.conf.bak.* 2>/dev/null

# 還原指定備份（含 authorized_keys）
sudo cp /etc/ssh/sshd_config.bak.20260101-120000 /etc/ssh/sshd_config
sudo systemctl restart sshd

# 若使用 drop-in，還原舊檔或直接刪除本次寫入
sudo cp /etc/ssh/sshd_config.d/00-ssh-hardener.conf.bak.20260101-120000 /etc/ssh/sshd_config.d/00-ssh-hardener.conf
# 或：sudo rm -f /etc/ssh/sshd_config.d/00-ssh-hardener.conf
```

若 `authorized_keys` 曾被改過，腳本也會在同一時刻備份（`authorized_keys.bak.YYYYMMDD-HHMMSS`），回滾時一併還原；若原先不存在，校驗失敗會自動刪除本次寫入的新檔。請見腳本中 `sshd -t` 失敗的回滾段。

## 环境要求

- Linux（Debian/Ubuntu/CentOS/RHEL 等）
- OpenSSH 服务端已安装
- curl
- root 权限

## 注意事项

- **公鑰來源與格式校驗**：每個來源取得後先剝離註解行與空行、去重，再逐行交給 `ssh-keygen -l -f` 解析；`ssh-`、`ecdsa-`、`sk-` 系列都支持。任一來源拉取失敗、或任一行的內容不是可解析的公鑰（例如 404 頁面、劫持響應、HTML），腳本都會報錯中斷，不會寫入 `authorized_keys`。
- **追加模式去重**：`-a` 以完整行比對，完全相同的行不會重複寫入；同一把金鑰若註解或選項不同，仍會各寫一行（SSH 會逐一嘗試，行為不受影響）。
- **`-K` 只写公钥**：不修改 `sshd_config`、防火墙、SELinux，也不重载服务；此时 `--port` 会被忽略并给出警告。
- **`--harden` 追加项**：`PermitRootLogin prohibit-password`、`MaxAuthTries 3`、`LoginGraceTime 30`、`PermitEmptyPasswords no`、`X11Forwarding no`、`ClientAliveInterval 300`、`ClientAliveCountMax 2`。
- **不覆盖已有 UsePAM / AuthorizedKeysFile**：仅在完全未设置时补默认值，不会把 `UsePAM no` 改成 yes。
- **drop-in 优先级**：有 `Include sshd_config.d` 时写 `00-ssh-hardener.conf`，按字典序最先载入；同目录下字典序更靠前的文件仍可能覆盖，最终以 `sshd -T` 的结果为准。
- **目標用戶校驗**：若 `-u` 指定的使用者不存在，腳本會直接報錯中斷，不會在根目錄誤建 `/.ssh`。
- 云服务器需在安全组中放行新端口（TCP）
- 执行后务必新开终端测试，**不要关闭当前会话**，以防配置出问题时无法恢复
