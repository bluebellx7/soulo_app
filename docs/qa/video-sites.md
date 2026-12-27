# 视频嗅探、播放与下载实测

测试日期：2026-09-25。环境：iPhone 17 Pro 模拟器，iOS 26.2，使用 `SouloTests/WebViewScriptsTests.swift` 的实时网页检查。测试结果只对应下列公开样本和当时网站响应；网站页面、权限和视频分发方式可能变化。

| 网站 | 嗅探 | 播放验证 | 下载验证 |
| --- | --- | --- | --- |
| 哔哩哔哩 | 找到真实媒体资源；过滤了混入播放器数据的统计、个人资料链接 | 下载后用 AVFoundation 确认有 1 条视频轨、1 条音频轨 | 样本完整下载，2,175,078 字节；同一 CDN 地址在另一次测试返回 404 |
| YouTube | 识别到 SABR 播放资源 | 下载后用 AVFoundation 确认有 1 条视频轨、1 条音频轨 | 样本经分段下载和音视频合并，生成 29,901,412 字节 MP4 |
| 抖音 | 找到直连视频资源，HEAD 返回 200 | 下载后用 AVFoundation 确认有 1 条视频轨、1 条音频轨 | 样本完整下载，15,785,310 字节 |
| 芒果 TV | 找到 HLS 清单，清单返回 200 | HLS 样本取得 960 × 540 视频帧 | 未完成离线下载验证 |
| 爱奇艺 | 找到 HLS 清单，清单返回 200 | 所测旧样本在模拟器内 20 秒未产生视频帧，待换有效样本并在真机复测 | 未完成离线下载验证 |
| 优酷 | 所测移动页面引导打开 App，网页未暴露媒体地址 | 无法进行 | 无法进行 |
| 腾讯视频 | 所测移动页面引导打开 App／小程序，网页未暴露媒体地址 | 无法进行 | 无法进行 |

另使用 Apple 公开 HLS 测试流验证了网页嗅探及 AVPlayer 输出视频帧。使用本地 MP4 测试文件验证了直连下载的完整流程。HLS 离线下载依赖系统后台下载服务；该服务在本次模拟器环境中报 XPC 不可用，因此尚未完成真机 HLS 下载验证。

复测公开样本：在模拟器的 `launchctl` 环境设置 `SOULO_LIVE_MEDIA_QA=1`，运行 `SouloTests/WebViewScriptsTests/testLiveVideoSiteInspectionMatrix`。可选 `SOULO_QA_SITE` 限定网站（如 `MangoTV`），`SOULO_QA_PLAY_SITE` 验证 HLS 画面，`SOULO_QA_DOWNLOAD_SITE` 完整下载直连资源。网站样本 URL 见测试文件。实时测试会发起真实网络请求，且网站可能拒绝自动化客户端。

## 本轮复测：2026-09-25

本轮改为所有网站都记录页面发起的 Fetch/XHR 媒体请求；直连预览不再强制按 MP4 解码；资源下载与 HLS 离线任务使用网页实际的 User-Agent。模拟器定向测试还覆盖了 HLS 任务创建前的暂停、恢复和取消。

| 样本 | 本轮观察 |
| --- | --- |
| Apple 公开 HLS | 嗅探到清单并在 AVPlayer 输出视频帧 |
| 本地 H.264/AAC MP4 | 直连下载完成，文件含视频轨 |
| 哔哩哔哩 | 找到 1 个 MP4 地址，但这次 CDN 返回 404；未验证本轮下载 |
| 芒果 TV | 找到 1 个 HLS 清单；清单及首个分片返回 200，AVPlayer 输出 960 × 540 视频帧 |
| 爱奇艺 | 找到 1 个 HLS 清单，清单返回 200；分片使用 HTTP，原生请求受 ATS 拦截。相同分片改用 HTTPS 的 HEAD 请求返回 200，但 App 尚未改写清单地址 |
| YouTube、抖音 | 本轮样本在 WKWebView 中加载为空白，未取得媒体资源；之前成功的下载记录仍只对应当时样本 |
| 优酷、腾讯视频 | 页面主要引导打开 App 或小程序，未暴露可用媒体地址 |

本轮没有完成真机 HLS 离线下载验证，也不能据此承诺上述网站的视频均可下载。带登录权限、短期签名、分段传输或 DRM 的资源需要分别验证；过期 CDN 地址不能作为下载能力回归的证据。

## 麦田影院《书卷一梦》第 1 集（2026-12-07）

第 4 线路的网页及播放清单返回 HTTP 200。网页播放器反复请求同一个分片，重定向后的 CDN 返回 HTTP 404。在该页面发起下载时，Soulo 会尝试站点列出的同一集 HLS 线路，并在同一条下载记录中从替代线路重新下载分片。启用这项恢复需要 Soulo 保持前台且原网页仍然打开。[第 4 线路](https://www.mtyy5.com/vodplay/189491-4-1.html)

iOS 27.2 模拟器从第 4 线路启动，成功换线并保存 634,279,905 字节的 HLS。清单包含 695 个分片，时长 2,780.36 秒。独立解码验证了第 1、348、695 个分片的 H.264 视频和 AAC 音频。自动 MP4 封装失败后保留了完整 HLS，单独的 MP4 验证在整集导出期间超时。[第 1 线路](https://www.mtyy5.com/vodplay/189491-1-1.html)

FastStream 1.3.78 在第 4 线路显示已启用，但它没有将无常规 m3u8 扩展名的清单请求登记成视频源。首次排查时，第 1 线路在独立网站数据存储中能接管播放器并缓冲视频，复用已有网站缓存时观察到了已启用但未接管，刷新和再次启停的测试也未通过。[第 4 线路](https://www.mtyy5.com/vodplay/189491-4-1.html)

可离线运行 `DownloadPlaybackTests/testHLSMissingRedirectedSegmentPreservesSourceHTTPStatus` 和 `DownloadPlaybackTests/testMTYYAlternateSourcesOnlyUseSiteLinksForTheSameEpisode`。设定 `TEST_RUNNER_SOULO_LIVE_MTY_RECOVERY=1` 可用 `DownloadPlaybackTests/testLiveMTYYUnavailableLineRecoversInSameDownload` 复测实际换线，收到替代线路分片后测试会取消下载。

设定 `TEST_RUNNER_SOULO_LIVE_MTY_FASTSTREAM=1`，在模拟器的 Soulo 文稿目录放入 `faststream-compatibility-qa.crx`，可用 `ExtensionLifecycleTests/testFastStreamOnMTYYReportedEpisode` 复测第 1 线路在独立网站数据存储中的接管。

本轮复查确认第 1 线路在清单标记的分段边界切换了画面尺寸和 AAC 采样率。直接封装检测到格式变化时，Soulo 先保存 HLS，再用现有的前台转换队列处理。只有校验完整时长、轨道和抽样画面通过后才替换下载文件。混合格式的回归样本验证了自动转换，原站跨越两次格式边界的三个分片也成功导出为 MP4。整集的重新编码时长尚未实测。

FastStream 在缓存里找到当前播放器的媒体来源时，会在站点和媒体地址均已授权的情况下补报给扩展。第 1 线路首次打开和复用网站数据后再次打开均成功接管。第 4 线路的上游分片仍返回 404。

## 模拟器的 WebContent 进程退出

2026-12-23 在 macOS 27.2.1、Xcode 27.2 上核对了 53 份 WebContent 崩溃报告。报告的 `parentProc` 均为 `launchd_sim`，`coalitionName` 都指向同一台 iOS 26.2（23C54）模拟器。部分记录在动态加载器初始化时退出，其他记录涉及 JavaScriptCore。单凭这些报告无法判断真机上的 Soulo 是否存在相同问题。

| 本地测试 | iOS 26.2 模拟器 | iOS 27.2 模拟器 |
| --- | --- | --- |
| FastStream 1.3.78 接管两个本地视频并反复切页 | 首个或第二个播放器未就绪。重启、重建动态库缓存后仍复现 | 常规播放、ManagedMediaSource、内存压力后恢复均通过 |
| 网页进程退出后的浏览页、备用网页视图和扩展弹窗恢复 | 3 项通过 | 3 项通过 |

日常回归可用 `xcrun simctl list devices available` 选择现有 iOS 27.2 设备。测试原包时，在测试设备的 Soulo 文稿目录临时放入 `faststream-compatibility-qa.crx`，串行运行 `ExtensionLifecycleTests` 中的三项 `testOriginalFastStream` 切页测试。检查用例实际执行情况、播放器进度和测试附件中的诊断分类。遇到系统退出提示时，先按报告时间和模拟器标识核对来源，再决定是否复测。仅有面板打开成功的结果无法验证播放。

## 切到其他 App 后重新全屏播放 · 2026-12-23

使用本地网页和 HTTP 测试服务器验证换源、过期响应与 HLS 分片，未使用真实账号或网站签名。旧版在播放器保留初始配置或旧清晰度信息时，第二次全屏仍可能选中旧签名。同一播放列表地址再次打开时，也可能继续使用首次捕获的分片地址。

- `WebMediaPlaybackBridgeTests.testReopeningFullscreenUsesRenewedSignatureOfTheSelectedStream` 覆盖旧配置、控制器换源、重定向、同页广告及其他剧集。页面的直接地址优先，同源同路径且非签名参数相同的成功响应才参与签名更新。
- `testRenewedStreamIgnoresFailedRequestsAndTracksRepeatedSuccess` 验证切回先前的地址时更新顺序，拒绝把 403 响应当作新源。
- `testReopeningFullscreenRevalidatesAnUnchangedPlaylistWithRenewedSegments` 验证首次使用网页已有清单，重开时重新核对清单并读取新的 TS 分片。仅清单失效时，仍能用网页已取得的清单读取有效分片。
- `SearchVideoNavigationTests.testWebFullscreenRetryAndReopenFollowTheSameElementOnlyWhileOnItsPage` 通过网页消息触发播放器请求，验证原视频换源后刷新和重新打开的结果，以及页面导航后旧请求失效。

真机复测时，先在网页播放并进入全屏，切到其他 App 等待站点签名过期。返回时分别尝试在全屏内重试、退出后等网页恢复播放再点全屏。确认播放时间和倍速，确认没有切到广告或下一集。如果原站没有提供新的有效地址，且旧分片已经失效，需要网页自身重新取得播放授权。

## 退出全屏后首次点击「更多」 · 1.2.39

播放器退出动画尚未结束时，网页工具栏可能已经收到点击。此时直接展示弹窗可能被 UIKit 拒绝，界面却保留了已打开状态。修改播放器转场、工具栏弹窗或键盘收起逻辑时，发布前复测以下路径。

- `BrowserUIPreferencesTests.testToolbarMenuRequestedDuringPlayerDismissalOpensOnceAndReopens` 在开始退出全屏的同一轮事件中请求弹窗，检查只打开一层。再由 UIKit 主动关闭面板，在绑定仍显示已打开的情况下单击，检查新面板已经挂到窗口。两个时序均在修复前复现过漏点。首次计时包含播放器退出动画，普通弹出的计时单独记录。
- `WebEpisodeAndAdNavigationUITests.testBrowserToolbarAfterAdvancingTwoFullscreenEpisodes` 用本地视频连续切两集，分别触发下载后退出全屏。直接点击原按钮坐标一次，确认出现「网页工具」，随后检查地址栏、标签页和首页。
- `DeviceIntegrationUITests.testMorePopoverStaysNextToItsButtonAfterKeyboardDismissal` 验证收起键盘后单击按钮中心或边缘都能打开面板。查看红蓝测试页截图，确认面板内色彩过渡柔和、四角一致、没有尖角。录屏检查展开方向始终跟随按钮。
- `BrowserToolbarResponsivenessUITests.testMoreButtonsStayReachableAtEachToolbarSizeAndOpenFromTheirOwnSlots` 验证不同大小、左右位置及同一工具栏的两个入口每次只弹出一个面板。`testMoreDropdownsStayOpenAndRunActions` 验证反复开关及页面缩放操作。后者需在测试设备启用内置阅读脚本。

真机复测时，分别在竖屏和横屏退出播放器，工具栏出现时立即轻点一次「更多」。检查菜单能直接操作，点空白收起后再点可重新打开。若首次点击无响应，即使第二次点击成功也应记录为失败。
