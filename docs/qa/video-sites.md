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
