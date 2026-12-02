# App Proxy

按应用的透明代理 KernelSU 模块：只让你选中的应用走代理，其他应用照常直连。不需要 VPN，也不需要应用本身支持代理设置。

原理：用 iptables 按应用 UID 把 TCP 流量重定向（`nat REDIRECT`）到本机的 sing-box，再由 sing-box 转发给你配置的上游 HTTP / SOCKS5 代理。

```
目标应用 ──TCP──▶ iptables (按 UID 匹配) ──REDIRECT──▶ sing-box 127.0.0.1:7893 ──▶ 上游代理 ──▶ 目标服务器
其他应用 ──────────────────────────────────────────────────────────────────────────────▶ 直连
```

sing-box 以 root（UID 0）运行，它自己发出的流量不会被规则匹配，所以不会形成回环。

## 功能

- **按应用代理**：从已安装应用列表里勾选，也可以手动填包名或 `uid:12345`。一个包名会匹配它在所有用户（包括分身、工作资料）下的 UID。
- **多套代理配置**：可以保存多个代理，同一时间只启用其中一个，随时切换；运行中切换会自动重启 sing-box。
  - 简单模式：表单填写 HTTP / SOCKS5 的地址、端口和可选的账号密码，自动生成 sing-box 配置。
  - 高级 JSON：直接写完整的 sing-box 配置，可以用分流规则、多出站等功能。
  - 导入：粘贴 `http://user:pass@host:port#名称`、`socks5://host:port` 链接或 JSON。
- **连通性测试**：通过某个代理访问测试地址，显示耗时或失败原因。代理运行时也能测，不影响正在用的代理。
- **防止流量绕过代理**（都可以在「应用」页关闭）：
  - 拦截目标应用的 UDP 443（QUIC），迫使应用回退到 TCP。
  - 拦截目标应用的 IPv6，因为重定向规则只处理 IPv4。
  - 内网和本地地址直连，不走代理。
- **守护进程**：sing-box 意外退出会自动拉起。连续多次拉起失败后会删除 iptables 规则，避免目标应用因为指向一个没人监听的端口而断网。
- **重启手机后恢复上次状态**：重启前代理是开着的，开机后自动启动（用的是当时选中的代理）；重启前是关着的，开机后保持关闭。
- **WebUI**：在 KernelSU 管理器里打开，有「状态 / 代理 / 应用 / 日志」四个页面。KernelSU 的「操作」按钮可以一键开关代理。

## 限制

- 只代理 **TCP**。目标应用的 UDP 不会被重定向：UDP 443 和 IPv6 默认会被拦截，其他 UDP（包括 DNS）仍然直连。
- 目标应用的 DNS 查询不经过代理，域名在本机解析。
- 只支持 arm64 设备（构建时打包的是 `android-arm64` 版本的 sing-box）。
- WebUI 依赖 KernelSU 提供的 `ksu` 接口。安装脚本也兼容 Magisk，但 Magisk 没有 WebUI，只能用命令行操作。

## 构建

需要 Python 3 和 sing-box 的 Android 可执行文件（仓库里不包含二进制文件）。

1. 从 [sing-box Releases](https://github.com/SagerNet/sing-box/releases) 下载 `sing-box-<版本>-android-arm64.tar.gz`，解压出 `sing-box` 文件，放到 `third_party/sing-box/sing-box`。需要 1.11 或更高版本（用到了 `route` 的 `sniff` 动作和 `tools fetch` 子命令）；目前在 1.14.4 上测试过。
2. 打包：

   ```sh
   python tools/build.py
   ```

   输出 `dist/app_proxy-<版本>.zip`。也可以用 `--singbox <路径>` 指定 sing-box 文件。

## 安装

- **手动安装**：把 zip 传到手机上，在 KernelSU 管理器的「模块」里选择安装，然后重启手机。
- **通过 adb 安装**（设备需要已获得 root，并且电脑上有 adb）：

  ```sh
  tools/install.sh [adb 序列号]
  adb reboot
  ```

  这个脚本会构建 zip、推送到设备，再调用 `ksud module install` 安装。

## 使用

1. 打开 KernelSU 管理器，进入模块的 WebUI。
2. **代理**页：新建或导入一个代理，可以先点「测试」确认能连通。第一个保存的代理会自动成为当前代理。
3. **应用**页：勾选要走代理的应用，点「保存」。
4. **状态**页：点「启动」。之后可以在这里切换当前代理，查看重定向的包数、守护进程状态等；iptables 规则也能在这里查看。
5. **日志**页：查看 sing-box 日志。

### 入站端口

sing-box 的 redirect 入站端口默认是 `7893`，可以在「应用」页修改。简单模式的代理会自动使用新端口；高级 JSON 的代理需要自己保证有一个 `type: redirect`、`listen_port` 等于这个端口的入站，保存时页面会检查并提醒。

一个最小的高级 JSON 配置示例：

```json
{
  "log": { "level": "info", "timestamp": true },
  "inbounds": [
    { "type": "redirect", "tag": "redirect-in", "listen": "127.0.0.1", "listen_port": 7893 }
  ],
  "outbounds": [
    { "type": "http", "tag": "upstream", "server": "192.168.1.10", "server_port": 8080 }
  ],
  "route": {
    "rules": [{ "action": "sniff" }, { "network": "udp", "action": "reject" }],
    "final": "upstream"
  }
}
```

## 命令行

WebUI 的所有操作都是调用同一个脚本，也可以在 root shell 里直接用：

```sh
sh /data/adb/modules/app_proxy/scripts/proxy.sh <命令>
```

| 命令 | 说明 |
|---|---|
| `start` / `restart` | 用当前代理启动（会先停止已运行的实例） |
| `stop` | 停止，删除 iptables 规则 |
| `status` | 输出运行状态（`key=value` 格式） |
| `switch <id>` | 把 `<id>` 设为当前代理；如果正在运行就自动重启 |
| `test <id> [url]` | 通过该代理访问 url，输出 `ok=`、`ms=`、`err=` |
| `check <file>` | 用 `sing-box check` 校验配置文件 |
| `uids` | 列出目标应用解析出的 UID |
| `rules` | 显示本模块添加的 iptables 规则和计数 |
| `migrate` | 把旧版本的单个 `config.json` 迁移成名为"默认配置"的代理（安装时自动执行） |

## 文件位置

数据目录是 `/data/adb/app_proxy/`，权限 700，只有 root 能读写。更新模块时会保留，卸载模块后下次开机删除。

```
/data/adb/app_proxy/
├── settings.conf      # 目标应用、入站端口、各项开关、当前代理 ACTIVE_PROFILE、是否启用 ENABLED
├── profiles.json      # 代理列表：名称、类型、简单模式的表单字段
├── profiles/<id>.json # 每个代理的完整 sing-box 配置
└── run/               # sing-box.log、watchdog.log、boot.log、pid 文件等
```

代理的账号密码以明文保存在这个目录里。

## 目录结构

```
module/           模块本体（打包进 zip）
  customize.sh    安装脚本：设置权限、创建默认设置、迁移旧配置
  service.sh      开机脚本：恢复重启前的状态（开着就重新启动）
  action.sh       KernelSU「操作」按钮：开关代理
  uninstall.sh    卸载后删除数据目录
  scripts/proxy.sh  主控制脚本（iptables 规则、sing-box 进程、守护进程、代理切换）
  webroot/index.html  WebUI（单文件）
tools/
  build.py        打包模块 zip
  install.sh      构建并通过 adb 安装到设备
testapp/          测试用 APK：分别用 Java 网络库和 C 原生 socket 发请求，验证各种方式的流量都会被代理
```

### 测试应用

`testapp/` 是一个用来验证代理是否生效的小应用。它会用 `HttpURLConnection` 和 JNI 里的原生 socket 分别请求一个查询 IP 的网址，结果显示出口 IP，以此判断请求是否经过了上游代理。构建时直接调用 Android SDK / NDK 里的工具，不需要 Gradle：

```sh
testapp/build.sh           # 输出 testapp/build/proxytest.apk
testapp/build.sh install   # 同时用 adb 安装
```

脚本里写死了 build-tools 36.1.0、platform android-36.1 和 NDK 26.3.11579264 的路径，如果你的 SDK 版本不同，需要先改脚本。
