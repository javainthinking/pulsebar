# PulseBar

macOS 常驻悬浮小窗（默认在屏幕右上角，不占菜单栏、不显示在 Dock）：

<p>
  <img src="docs/expanded.png" width="364" alt="展开的卡片：IP 变化横幅、出口网络、IP 变化记录、存储空间">
  &nbsp;
  <img src="docs/collapsed.png" width="150" alt="最小化胶囊：国旗和可用空间，橙点表示 IP 有变化">
</p>

<sub>左：展开卡片；右：最小化胶囊（橙点＝有未确认的 IP 变化）。截图里的 IP 是文档保留地址，用 `PULSEBAR_DEMO=1` 演示模式生成。</sub>

- **存储空间**：启动盘和外接硬盘的可用 / 已用 / 总量（与 Finder 口径一致，含可清除空间），每 20 秒刷新，插拔硬盘时立即更新；只读的硬盘（如 NTFS）也会显示，挂载的只读 .dmg 不显示；最小化胶囊显示所有可写硬盘的可用空间总和
- **出口 IP**：IP、国旗、国家 / 城市、运营商；每 15 秒检查一次，网络切换（Wi-Fi、VPN/代理开关）时立即检查
- **IP 变化**：变化时弹系统通知、卡片顶部出现横幅、最小化胶囊亮橙点；所有出现过的 IP 记在 `~/Library/Application Support/PulseBar/ip-history.json`（最多 200 条）

操作：点「–」最小化成胶囊、点胶囊展开；拖动标题栏或胶囊移动（记住位置）；右键或「⋯」菜单：立即刷新、回到右上角、开机自动启动、清空记录、退出。

## 构建

```bash
./build.sh            # → build/PulseBar.app
./build.sh --install  # 装到 ~/Applications 并启动
```

需要 macOS 13+、Xcode 命令行工具。首次启动会自动打开开机自启（可在菜单里关掉），并请求通知权限。

演示模式（示例 IP、不联网查 IP、不写记录，用于截图）：

```bash
PULSEBAR_DEMO=1 build/PulseBar.app/Contents/MacOS/PulseBar
```

## 数据来源

- 出口 IP + 国家：`https://1.1.1.1/cdn-cgi/trace`（Cloudflare，仅 IPv4），失败时用 `api-ipv4.ip.sb/geoip`
- 城市 / 运营商（只在 IP 变化时查）：`ipwho.is`，失败时用 `api-ipv4.ip.sb`

走规则分流的代理时，「出口 IP」指访问 Cloudflare 1.1.1.1 时的出口；不同网站可能走不同线路。

## 许可证

MIT，见 [LICENSE](LICENSE)。
