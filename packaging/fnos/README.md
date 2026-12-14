# 飞牛 fnOS 应用包（`.fpk`）构建与安装说明

本目录把 iOS Backup 封装为飞牛 fnOS 应用中心可安装的 `.fpk`，复用官方
[`ghcr.io/razeencheng/iosbackup`](https://github.com/razeencheng/iosbackup/pkgs/container/iosbackup)
多架构镜像，不引入第二套实现。

## 1. 为什么是「特权容器 + host 网络」

iOS 设备发现与备份无法在桥接网络、非特权容器里正常工作：

| 能力 | 依赖 |
| --- | --- |
| USB 备份 | `--privileged`、`/dev/bus/usb`、`/run/udev:ro` |
| Wi-Fi 备份（mDNS 发现） | `network_mode: host` |
| 配对记录持久化 | `/var/lib/lockdown` 卷 |

因此安装向导会提示这一点。`config/resource` **不声明 `docker-project`**：飞牛会在
`install_init` 与 `install_callback` 之间直接解析 compose 并创建容器，此时 `.env` 尚未生成、
镜像也未经过代理拉取或离线加载，在线包在受限网络下会以笼统的「初始化 docker-project 失败」
告终。容器生命周期改由 `cmd/main` 与 `cmd/*_callback` 显式执行 `docker compose`（见
`cmd/common` 的 `compose_up`/`compose_down`）。容器内为 root，宿主机侧生命周期脚本仍以
飞牛包用户（`iosbackup`）运行，两者不是同一层权限。

## 2. 构建

必须在 **Linux 或 macOS** 上构建。Windows 文件系统不保存 Unix 可执行位，`cmd/main`
等脚本会丢失 `0755`，装到 NAS 上必然起不来。

```bash
# 1) 安装官方打包工具
curl -fsSL -o /tmp/fnpack https://static2.fnnas.com/fnpack/fnpack-1.3.4-linux-amd64
chmod +x /tmp/fnpack && sudo mv /tmp/fnpack /usr/local/bin/fnpack

# 2) 构建在线包（约 60 KB，安装时拉取镜像；默认跟随 release/manifest.env 的版本）
./packaging/fnos/build_fpk.sh --online --platform all

# 3) 构建离线包（约 30 MB，内置 docker save 归档，NAS 无需联网拉镜像）
./packaging/fnos/build_fpk.sh --offline --platform x86

# 指定版本、镜像或本地已有的镜像归档
./packaging/fnos/build_fpk.sh --offline --version 1.6.0 --image-tar /path/to/image.tar
./packaging/fnos/build_fpk.sh --online --version 1.6.0 --image ghcr.io/razeencheng/iosbackup:v1.6.0
```

产物在 `dist/`：

```
dist/iosbackup_1.6.0_fnos_all_online.fpk
dist/iosbackup_1.6.0_fnos_x86_offline.fpk
```

`fnpack build` 默认要求开发者证书，本仓库的构建脚本使用 `--nosign` 生成**未签名包**，
仅供自用与内部分发；需要上架应用中心时用 `--key` / `--cert` 提供飞牛开发者证书。

也可通过 GitHub Actions 构建：仓库 **Actions → fnos-fpk → Run workflow**，
可同时产出在线包与离线包，产物在运行记录的 Artifacts 中；打 `v*` 标签推送时会自动
附加到同名 Release。CI 会校验 `cmd/main` 的可执行位，避免打出不能用的包。

## 3. 安装

1. 飞牛网页端 → **应用中心 → 手动安装**，上传 `.fpk`。
2. 未签名包会提示「签名风险 / 未经验证的应用」，勾选确认后继续。
   手机 App 端安装未签名包可能失败，请用**浏览器网页端**。
3. 向导第 1 步填时区；第 2 步可自定义管理员密码
   （≥24 字符，留空则由应用随机生成，见容器日志），并选择日志级别与实验功能开关。
4. 安装完成后在桌面打开 **iOS Backup**，用管理员密码登录。

## 4. 目录布局

| 用途 | 宿主机路径 | 容器路径 | 说明 |
| --- | --- | --- | --- |
| 备份数据 | 共享目录 `iosbackup/backups` | `/backups` | 文件管理里可直接查看、校验 |
| 配置与主密钥 | `/var/apps/iosbackup/etc/configs` | `/configs` | 私有目录，不进共享 |
| 配对记录 | `/var/apps/iosbackup/var/lockdown` | `/var/lib/lockdown` | 丢失需重新信任设备 |

卸载会移除容器与镜像，但**保留**上述备份与配置目录；重装后自动继续使用。

运行时配置由 `cmd/*` 写入 `app/docker/.env`（`IOSBK_PORT`、`IOSBK_LOG_LEVEL`、
`IOSBK_TIMEZONE` 等），请通过应用设置页修改，不要手工编辑。

## 5. 镜像与网络

- **在线包**：首次启动时按顺序尝试 `ghcr.io` → `docker.m.daocloud.io/ghcr.io` →
  `ghcr.nju.edu.cn` → `ghcr.m.daocloud.io`，成功后回贴为原始镜像名。安装阶段不做网络拉取，
  因此安装本身不会因镜像问题失败；若首次启动失败，原因会写入应用日志（见下）并以明确提示展示。
- **离线包**：`app/docker/image.tar` 在安装阶段由 `docker load` 载入并在安装完成时即启动容器，
  完全不依赖外网。

应用日志统一写入 `/var/apps/iosbackup/var/iosbackup.log`（含完整 docker / compose 输出），
启动失败时提示信息会给出该路径。

## 6. 已知限制

- 离线包当前只随附 `linux/amd64` 镜像；ARM 设备请用在线包，或在 ARM 机器上用
  `--image-tar` 提供 arm64 镜像归档后重新打包。
- **端口固定为 9000**：`manifest.service_port`、`app/ui/config`、compose 三处一致。不要改成
  向导变量 `${wizard_http_port}` —— 飞牛注册桌面入口时不会可靠解析该占位符，入口会丢失端口而
  落到 80，表现为「NAS IP 拒绝连接」。若 9000 被占用，改这三处后重新打包。
- 未在真机上完成升级、USB 热插拔与 Wi-Fi 备份的全流程验收；首次部署请用
  `/healthz` 与一次完整的 USB 备份确认，再启用定时备份。
- 特权容器等同于宿主机设备级访问。仅部署在可信局域网，不要把 Web 控制台直接暴露到公网。
