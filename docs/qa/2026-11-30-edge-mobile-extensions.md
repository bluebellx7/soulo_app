# Edge 移动端扩展兼容检查

2026 年 11 月 30 日，按商店简体中文页面实际渲染的 14 个条目验收。下载 Microsoft 发布的 CRX，在独立的 iPhone 模拟器上通过 Soulo 的常规安装流程导入。原包测试使用 iOS 18.6，通用接口回归使用 iOS 27.2。 [Edge 移动端合集](https://microsoftedge.microsoft.com/addons/collections/mobile_android_extensions?hl=zh-CN)

## 原包结果

| 扩展 | 版本 | 实测结果 | 仍需验收 |
| --- | --- | --- | --- |
| Keepa | 5.80 | 安装、后台启动、打开设置页。iOS 27.2 通过等待初始化完成后写入持久图表范围 Cookie 的复测，原包读回并更新设置 | iOS 18.6 和 26.2 的延迟复测能读回 Cookie，设置刷新失败。Amazon 商品页历史价格图、提醒和账户同步待验收 |
| Tampermonkey | 5.5.1 | 安装、后台启动、弹窗及管理面板入口 | 脚本编辑和运行、完整 GM 接口、同步的逐项验收 |
| Dark Reader | 4.9.135 | 安装、打开弹窗、本地网页应用暗色样式。iOS 18.6 原包读到实际系统字体，网页计算样式为所选的 Avenir Next | 按站点设置、重启后恢复 |
| Global Speed | 3.4.124 | 从原包界面选择 1.5 倍，本地视频的实际播放速率变为 1.5 | 音量增强的 `tabCapture` 流程、快捷方式、站点记忆 |
| 沉浸式翻译 | 1.35.4 | 安装、后台启动、弹窗控件渲染。WebKit 仍报告一条 `web_accessible_resources` 清单警告 | 网页双语、PDF、字幕、图片和各翻译服务 |
| SponsorBlock | 6.1.6 | iOS 18.6 从「界面」页切换「即将跳过」并读回保存值。在本地模拟的 YouTube 页面，原包从测试服务读取片段，把实际视频跳到 2.30 秒并继续播放 | iOS 27.2 未能启动模拟页面的视频播放。真实 YouTube 片段、其他类别规则和投稿待验收 |
| AdGuard VPN | 2.12.0.3 | 可读原包，WebKit 后台启动失败 | Chrome 代理设置、代理认证和真实流量路由 |
| Browsec VPN | 4.1.1 | 首次下载的文件未通过 ZIP 校验。重取的原包通过校验，WebKit 后台启动失败 | Chrome 代理设置、代理认证和真实流量路由 |
| FetchV | 4.0.4 | 通过 Soulo 工具栏识别本地 MP4 和 HLS。iOS 18.6 原包保存了 MDN 的公开 MP4 和 Mux 的公开 HLS，HLS 产物为 634.63 秒的 MP4，共 19,786,288 字节，H.264 与 AAC 均通过完整解码 | 本地 HTTP MP4 和 HLS 在 FetchV 的 HTTPS 任务页仍报 Load failed。直播和 MPD 待验收 |
| 暴力猴 | 2.50.0 | 弹窗和设置页恢复。通过发布者的 `ParseScript` 保存本地脚本，在匹配的测试网页实际执行 | 扩展后台主动发送给脚本的命令、同步及完整 GM 接口 |
| 脚本猫 | 1.5.2 | 管理页正常返回脚本列表。通过发布者的 `installByCode` 安装后可以从列表读回脚本，脚本在匹配的测试网页实际执行 | 商店链接的自动安装重定向、后台定时、同步及完整 GM 接口 |
| Unhook | 1.6.9 | 原包的推荐、评论、Shorts、直播聊天、播放列表等 13 项开关在模拟的 YouTube 文档中分别隐藏了对应元素。总开关关闭后，该测试文档恢复显示 | YouTube 真实页面、其余开关、重启后恢复 |
| I don't care about cookies | 3.7.1 | iOS 18.6 原包隐藏测试页面的 Cookie 横幅，正文继续显示。从原包弹窗停用该网站后，例外设置保存，刷新后横幅恢复 | 实际网站横幅处理、规则重启恢复 |
| Cookie-Editor | 1.13.0 | 在本地网站读取、更新、列举并删除 Cookie | 隐私会话和导入导出见 [12 月 23 日原包复测](2026-12-23-cookie-editor.md)，分区 Cookie 待验收 |

## 本轮代码改动

- 暴力猴 Edge 2.50.0 的准备阶段按资源 SHA‑256 匹配。扩展页面走发布者已有的消息接口，保留 WebKit 提供的发送方身份。注入器先配置用于联系所属扩展的消息环境，跳过当前环境缺少的反向监听，并复用已经存在的 `browser` 绑定。站点访问与权限判断仍由现有宿主处理。 [发布者后台源码](https://github.com/violentmonkey/violentmonkey/blob/v2.50.0/src/background/sw.js) · [Chrome userScripts 消息接口](https://developer.chrome.com/docs/extensions/reference/api/userScripts#messaging)
- 脚本猫 Edge 1.5.2 通过 UTF‑8 非持久事件页启动，已经安装的同版隐式事件页也会迁移。安装会话规则采用异步提交，保留原规则条件，用现有日志记录 WebKit 拒绝的规则。脚本执行使用发布者已有的页内沙箱和无标记请求队列，浏览器发出的请求无需带上内部标记头。 [脚本猫商店页](https://microsoftedge.microsoft.com/addons/detail/scriptcat/liilgpjgabokdklappibcjfablkpcekh) · [Chrome DNR 会话规则](https://developer.chrome.com/docs/extensions/reference/api/declarativeNetRequest#method-updateSessionRules)
- 商店原包测试支持在模拟文档中验证网站功能。Unhook 使用本地提供的 YouTube 页面结构，未向实际 YouTube 发送测试操作。
- Keepa 5.80 原包在 WebKit 发出缺少变更详情的事件时重读自己的设置 Cookie。延迟复测发现旧版系统启动后仍可能收不到事件。实验性的额外观察器也无法稳定收到后续通知，已移除。 [Apple 扩展 API 兼容说明](https://developer.apple.com/documentation/safariservices/assessing-your-safari-web-extension-s-browser-compatibility) · [WebKit Cookie 事件问题](https://bugs.webkit.org/show_bug.cgi?id=267514)
- FetchV 公开样片由播放器正常加载。通过 Soulo 工具栏进入原任务页，按「保存文件」后对实际落盘的 MP4 进行解码检查。 [Mux 测试清单](https://test-streams.mux.dev/x36xhzz/url_2/193039199_mp4_h264_aac_ld_7.m3u8)

暴力猴和脚本猫的最终原包均在 iOS 18.6 和 iOS 27.2 iPhone 模拟器上完成本地脚本保存、页面执行、停用及重新启用。脚本猫还验证了安装后列表能读回脚本。启停结果从新标签页验证，脚本猫在 iOS 27.2 用独立测试进程完成复测。App 冷启动后的脚本恢复及真机表现仍待验证。

两款 VPN 的原包都使用 `pac_script` 和代理认证。12 月 2 日在 iOS 27.2 用完整原包复现，Browsec 4.1.1 与 AdGuard VPN 2.12.0.3 均在注册 `runtime.onSuspend` 时中止启动。模拟器用本地代理配置请求验证了 `set` 和 `clear` 会被拒绝，随后普通网页的本地 HTTP 请求成功。 [Chrome 后台生命周期](https://developer.chrome.com/docs/extensions/reference/api/runtime#event-onSuspend) · [Chrome 代理认证](https://developer.chrome.com/docs/extensions/reference/api/webRequest#event-onAuthRequired) · [Apple ProxyConfiguration](https://developer.apple.com/documentation/network/proxyconfiguration)

iOS 27.2 的归档、安装管理、权限、下载、消息、后台和扩展页面回归通过 111 项，另有 28 项等待特定原包或测试环境。两款脚本管理器的原包用例单独运行。12 月 2 日最终定向回归通过 7 项，包括扩展弹窗和页面在 WebContent 退出后的恢复。
