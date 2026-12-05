# FlClash v0.9.5 iOS 15–16 云端打包指南（Win10 零本地环境）

## 使用步骤（全程仅需浏览器 + 你的签名工具）

1. **Fork 仓库**：打开 `https://github.com/concord-net/FlClash`，点右上角 **Fork** 到你自己的 GitHub 账号下。
2. **覆盖补丁文件**：将本压缩包（`FlClash-0.9.5-ios-overlay.zip`）解压后，把里面的 `core/`、`lib/`、`plugins/`、`ios/` 和 `.github/` 覆盖提交到你 Fork 出来的仓库中（可用 GitHub 网页端上传，或在 Win10 用 GitHub Desktop 一键推送，不需要安装 Flutter/Go/Rust）。
3. **触发云端编译**：
   - 打开你仓库顶部的 **Actions** 标签页。
   - 左侧选择 **Build iOS IPA (Unsigned)**，点击右侧 **Run workflow**。
   - 填入 `bundle_id`（建议与你淘宝证书允许的 Bundle ID 一致，默认 `com.follow.clash`）和 `app_group`（默认 `group.com.follow.clash`），`min_ios_version` 保持 `15.0`（完美兼容你的 iPhone 8 Plus iOS 16.7.16）。
4. **下载并签名安装**：
   - 等待约 10–15 分钟编译完成，在本次 Action 页面底部的 **Artifacts** 中下载 `FlClash-0.9.5-ios-unsigned-ipa`。
   - 用你平时签小火箭的签名工具对主 App 与内嵌的 `PacketTunnel.appex` 签名，安装到 iPhone 8 Plus。
5. **排错方式**：
   - 如果 GitHub Actions 某一步报错，直接复制那一段红字日志发回对话，我立即帮你修补。
   - 如果装进手机后开启 VPN 闪退，可通过文件共享查看 App Group 下的 `FlClash/packet_tunnel.log`（里面会记录剩余内存和每一步启动日志）。
