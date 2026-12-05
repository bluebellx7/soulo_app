# Chrome 应用商店三个榜单兼容检查

2026 年 12 月 1 日按简体中文商店页取样，每个榜单 25 项，共 75 个不同扩展。使用 Google 更新端点取得原始 CRX，在独立的 iPhone 模拟器中通过 Soulo 的常规安装流程验收。原包安装以 iOS 18.6 为主，功能和回归也覆盖 iOS 26.2 与 iOS 27.2。

已取得 75 个原包，已执行 75 项安装检查，其中 72 项至少一次安装成功。测试使用本地页面和空白账户状态。

[趋势](https://chromewebstore.google.com/top-charts/trending?hl=zh-cn) · [热门](https://chromewebstore.google.com/top-charts/popular?hl=zh-cn) · [人气新榜](https://chromewebstore.google.com/top-charts/notable?hl=zh-cn)

## 本轮修复

- 内置广告过滤只移除自己的规则，第三方规则在启停和白名单变更后继续生效。uBlock Origin Lite 原包复测时，广告脚本请求被拦截，普通请求返回 200。
- 处理公开资源清单里重复的本地文件匹配，保留文件专用条目、站点限制及发布者源包。MoviPlayer 与沉浸式翻译复测时，原有清单警告消失。
- AdBlock 6.56.0 通过匹配原包的后台适配恢复启动。iOS 18.6 和 iOS 27.2 都能打开弹窗并拦截测试广告请求，普通请求返回 200。iOS 27.2 需要等待较长的规则初始化。基于桌面空闲接口的提醒仍待验收。
- AdGuard 5.6.2.9 原包在 iOS 26.2 拦住本地匹配的广告脚本，同站普通请求返回 200。
- Adblock Plus 4.54.0 的原包在 iOS 26.2 后台启动超时，在 iOS 18.6 未拦住测试广告。按发布者的脚本顺序改用非持久后台页，在 WebKit 缺少规则计数接口时继续执行原有规则更新。两个系统的复测均拦住广告脚本，普通请求返回 200。 [规则计数接口](https://developer.chrome.com/docs/extensions/reference/api/declarativeNetRequest#method-getAvailableStaticRuleCount)
- 补齐 `management.getSelf`。AdBlock、AdGuard、Adblock Plus 和 Zotero Connector 的 Chrome 原包在 iOS 18.6 验证了回调和 Promise，均读到各自的名称、版本和权限。 [Chrome 接口文档](https://developer.chrome.com/docs/extensions/reference/api/management#method-getSelf)
- Dark Reader 4.9.135 Chrome 原包在 iOS 18.6 读取实际字体，并把 Avenir Next 应用到测试网页。关闭字体权限后，字体列表请求被拒绝，原包弹窗仍可操作。 [Chrome 字体接口](https://developer.chrome.com/docs/extensions/reference/api/fontSettings#method-getFontList)
- 工具栏补测完成。微软和任天堂香港分别使用 Microsoft 365 中文页与支持页，两个入口页仍有加载失败。合计 30 个实站地址通过固定元素避让检查。

## 回归

- 31 项扩展管理、权限、隔离、旁栏与资源处理测试通过。最终构建的 29 项复验通过。
- 广告过滤启停、白名单、订阅规则、页面元素恢复及工具栏避让通过。
- GoFullPage 8.12 在工具栏打开结果并保存 1206 × 8247 的 PNG 和 6 页 PDF。
- Tampermonkey 5.5.1 Chrome 原包在 iOS 26.2 与 27.2 均通过后台启动、接口探针与脚本生命周期。iOS 26.2 曾因 WebContent 退出而中止，12 月 2 日重新运行通过，扩展页面和弹窗恢复用例也通过。
- 12 月 2 日，iOS 27.2 的权限、隐私会话、网页脚本、扩展下载、离屏文档、播放器与工具栏共通过 14 项回归。另用 iOS 27.2 实测了 Soulo 的原生 MP4、HLS 保存与播放文件检查，均通过。
- 最终构建在 iOS 27.2 通过 8 项扩展权限、隐私隔离、WebContent 恢复、二进制文件保存和选集下载回归。提供本地清单地址后单独执行原生 HLS 保存与离线播放，结果通过。iOS 26.2 的固定底栏避让和内层滚动缩小工具栏两项界面回归通过。一轮中间构建曾在二进制下载组合测试中收到 WebKit 回调中止，独立复测与最终组合均通过。

## 影响功能验收的依赖

- Volume Master 和 Volume Booster 使用标签页音频捕获。音量增益仍需实测。 [Chrome tabCapture 接口](https://developer.chrome.com/docs/extensions/reference/api/tabCapture)
- VPN 使用 PAC 与代理认证。当前宿主尚未实现这条路由。 [Chrome proxy 接口](https://developer.chrome.com/docs/extensions/reference/api/proxy) · [Apple ProxyConfiguration](https://developer.apple.com/documentation/network/proxyconfiguration)
- iOS 27.2 启动日志确认 Browsec 4.1.2 缺 `runtime.onSuspend`，Proton VPN 1.3.12 缺 `idle.onStateChanged`。这两个原包仍无法完成安装启动。 [Chrome 后台生命周期](https://developer.chrome.com/docs/extensions/reference/api/runtime#event-onSuspend) · [Chrome 空闲事件](https://developer.chrome.com/docs/extensions/reference/api/idle#event-onStateChanged)
- Chrome Remote Desktop、Moxby、opencode-chromium 等调用桌面宿主或专用接口。相关功能仍待对接。 [Google 远程桌面说明](https://support.google.com/chrome/answer/1649523?co=GENIE.Platform%3DiOS&hl=zh-Hans) · [Apple 原生消息接口](https://developer.apple.com/documentation/safariservices/messaging-between-the-app-and-javascript-in-a-safari-web-extension)
- 另外 9 个游戏原包在 iOS 27.2 通过工具栏打开了本地游戏页。其中 8 个的错误日志确认，WebAssembly 仍受扩展页 CSP 限制。它们在 Chrome 的清单中声明了独立沙箱，运行时需要等效隔离。 [Chrome 沙箱清单](https://developer.chrome.com/docs/extensions/reference/manifest/sandbox)
- 依赖真实账号、订阅、远程服务、交易、申请提交或生产数据的流程仍待端到端验收。表中未列出实测结果的功能均保持待验收。

## 趋势

| 排名 | 扩展 | 商店版本 | 实测安装与界面 | 功能与待验收事项 |
| --- | --- | --- | --- | --- |
| 1 | [TTD Pilgrims Manager](https://chromewebstore.google.com/detail/ttd-pilgrims-manager/fblcbgppokdepgjckcjnehpnppdjdjff) | 1.1.4 | 安装成功 | 功能待验收 |
| 2 | [Tirumala Darshan Assistant – Pilgrim Details Autofill](https://chromewebstore.google.com/detail/tirumala-darshan-assistan/obolokkfagmhejpbhcglpbdkonoabfdm) | 1.6.3 | 安装成功 | 功能待验收 |
| 3 | [Tirumala Info Booking Helper](https://chromewebstore.google.com/detail/tirumala-info-booking-hel/gbnefkodchpakicbhgkcgnfiaimcenkh) | 1.17.9 | 安装成功 | 功能待验收 |
| 4 | [TopNod](https://chromewebstore.google.com/detail/topnod/dplmpomngmlplmdbloihfopnnakiddfm) | 0.7.5 | 安装成功，页面正文未显示 | 功能待验收 |
| 5 | [Rakuten: Get Cash Back For Shopping](https://chromewebstore.google.com/detail/rakuten-get-cash-back-for/chhjbpecpncaggjpdakmflnfcopglcmi) | 26.23.0 | 安装成功，页面正文未显示 | 功能待验收 |
| 6 | [Head Soccer 2022 Sports Game](https://chromewebstore.google.com/detail/head-soccer-2022-sports-g/nckenifnpgfcfilkdciacogdpmdjejif) | 2 | 安装成功 | 打开游戏标签页并渲染画布 |
| 7 | [Geometry Dash Strategy Game - HTML5 Game](https://chromewebstore.google.com/detail/geometry-dash-strategy-ga/lgngoflnfecmgofdhciehddbjhffopha) | 9 | 安装成功，页面正文未显示 | 有运行诊断，功能待验收 |
| 8 | [Helix Fruit Jump Arcade Game](https://chromewebstore.google.com/detail/helix-fruit-jump-arcade-g/jhegmncopobmnnmcdaobcepcamekoomb) | 4.0 | 安装成功 | 工具栏打开游戏页，内容就绪检查超时 |
| 9 | [Granny 2 – Horror Escape Game](https://chromewebstore.google.com/detail/granny-2-%E2%80%93-horror-escape/amjefoeoihjomghpafincodeekfddieh) | 2.7 | 安装成功 | 功能待验收 |
| 10 | [Flappy Basketball Game](https://chromewebstore.google.com/detail/flappy-basketball-game/dajfjkknefodcaoncilnjfkkpgpioolh) | 5.0 | 安装成功 | 工具栏打开游戏页，WebAssembly 被扩展页 CSP 拒绝 |
| 11 | [Strike Football Sports Game](https://chromewebstore.google.com/detail/strike-football-sports-ga/omedihokilejbaeplcdgjjeebomlbjok) | 2.3 | 安装成功 | 工具栏打开游戏页，WebAssembly 被扩展页 CSP 拒绝 |
| 12 | [AI-Powered Search - 强化搜索结果！](https://chromewebstore.google.com/detail/ai-powered-search-%E5%BC%BA%E5%8C%96%E6%90%9C%E7%B4%A2%E7%BB%93%E6%9E%9C%EF%BC%81/nkkbjfnedhadfcmmmgafkbaadigoahid) | 1.1.0 | 安装成功，界面有内容 | 功能待验收 |
| 13 | [Extreme Car Traffic Racing Game](https://chromewebstore.google.com/detail/extreme-car-traffic-racin/ghnhfbiidbbolhkiaheaflffnddkmbno) | 2.3 | 安装成功 | 工具栏打开游戏页，WebAssembly 被扩展页 CSP 拒绝 |
| 14 | [Soccer Online Game Football - HTML5 Game](https://chromewebstore.google.com/detail/soccer-online-game-footba/eknjiacpaibimgjdeldfhepofgjkngck) | 8 | 安装成功，页面正文未显示 | 有运行诊断，功能待验收 |
| 15 | [Free AI ReCaptcha Solver by Raptor (Captcha Plugin)](https://chromewebstore.google.com/detail/free-ai-recaptcha-solver/iomcoelgdkghlligeempdbfcaobodacg) | 0.2.4300 | 安装失败 | 后台启动失败 |
| 16 | [IDMe Shop: Discover Shopping Discounts](https://chromewebstore.google.com/detail/idme-shop-discover-shoppi/iifmmpcbkkjplbamhfohikljoogdbadp) | 3.23.0 | 安装成功 | 功能待验收 |
| 17 | [Extreme Motorbike Driving Game](https://chromewebstore.google.com/detail/extreme-motorbike-driving/elloicllndngfpfabfghcejefajglepe) | 4.0 | 安装成功 | 工具栏打开游戏页，WebAssembly 被扩展页 CSP 拒绝 |
| 18 | [iGraal \| Shopping with Savings](https://chromewebstore.google.com/detail/igraal-shopping-with-savi/kmhkepipobnjllejbafajoemahjejdcm) | 10.2.0 | 安装成功，页面正文未显示 | 有运行诊断，功能待验收 |
| 19 | [Wanteeed : cashback et codes promo](https://chromewebstore.google.com/detail/wanteeed-cashback-et-code/emnoomldgleagdjapdeckpmebokijail) | 2.798.0 | 安装成功 | 功能待验收 |
| 20 | [Drift Car Multiplayer Racing Game](https://chromewebstore.google.com/detail/drift-car-multiplayer-rac/npflfkoccaiokdjoojnibefbpbeelodd) | 2.3 | 安装成功 | 工具栏打开游戏页，WebAssembly 被扩展页 CSP 拒绝 |
| 21 | [Rolling Ball Unblocked](https://chromewebstore.google.com/detail/rolling-ball-unblocked/decchghldbjdfjepcmhfdiolekpdfcka) | 2 | 安装成功 | 工具栏打开游戏页，WebAssembly 被扩展页 CSP 拒绝 |
| 22 | [X (Twitter) Video Saver - 一键下载推特视频](https://chromewebstore.google.com/detail/x-twitter-video-saver-%E4%B8%80%E9%94%AE%E4%B8%8B/cdiepbclbdekidfbjkiiapppmepoafpa) | 1.2.2 | 安装成功，界面有内容 | 功能待验收 |
| 23 | [Stickman Ball Hook Game](https://chromewebstore.google.com/detail/stickman-ball-hook-game/mgpnkodomacjhfimcapmdbfpiljefjei) | 1 | 安装成功 | 工具栏打开游戏页，WebAssembly 被扩展页 CSP 拒绝 |
| 24 | [Sniper Gun Shooting Game](https://chromewebstore.google.com/detail/sniper-gun-shooting-game/icdhilhfkbabomhmfcgoejcfhpalhdfd) | 3.0 | 安装成功 | 工具栏打开游戏页，WebAssembly 被扩展页 CSP 拒绝 |
| 25 | [FNAF 4 – Five Nights at Freddy’s Horror Game](https://chromewebstore.google.com/detail/fnaf-4-%E2%80%93-five-nights-at-f/abecdlbnekbnepmcklhmjepnnnccnijf) | 1.6 | 安装成功 | 功能待验收 |

## 热门

| 排名 | 扩展 | 商店版本 | 实测安装与界面 | 功能与待验收事项 |
| --- | --- | --- | --- | --- |
| 1 | [Volume Master - 音量控制器](https://chromewebstore.google.com/detail/volume-master-%E9%9F%B3%E9%87%8F%E6%8E%A7%E5%88%B6%E5%99%A8/jghecgabfgfdldnmbfkhmffcabddioke) | 2.4.0 | 安装成功 | 音量放大需要标签页音频捕获 |
| 2 | [适用于 Chrome 的免费 VPN - VPN 代理 VeePN](https://chromewebstore.google.com/detail/%E9%80%82%E7%94%A8%E4%BA%8E-chrome-%E7%9A%84%E5%85%8D%E8%B4%B9-vpn-vpn-%E4%BB%A3%E7%90%86/majdfhpaihoncoakbjgbdhglocklcgno) | 6.0.1 | 安装成功 | 代理连接、PAC 和认证待验收 |
| 3 | [AdBlock - 拦截整个网络的广告](https://chromewebstore.google.com/detail/adblock-%E6%8B%A6%E6%88%AA%E6%95%B4%E4%B8%AA%E7%BD%91%E7%BB%9C%E7%9A%84%E5%B9%BF%E5%91%8A/gighmmpiobklfepjocnamgkkbiglidom) | 6.56.0 | 安装成功，界面有内容 | 恢复启动与弹窗，拦下测试广告请求 |
| 4 | [uBlock Origin Lite](https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh) | 2026.1124.1811 | 安装成功，界面有内容 | 拦截匹配的广告脚本，普通请求返回 200 |
| 5 | [Browsec VPN - Free VPN for Chrome](https://chromewebstore.google.com/detail/browsec-vpn-free-vpn-for/omghfjlpggmjjaagoclmmobgdodcjboh) | 4.1.2 | 安装失败 | 后台启动失败，代理与认证待验收 |
| 6 | [Chrome Remote Desktop](https://chromewebstore.google.com/detail/chrome-remote-desktop/inomeogfingihgjfjlpeplalcfajhgai) | 2.4 | 安装成功 | 缺少桌面原生宿主的接入验证 |
| 7 | [AdGuard 广告拦截器](https://chromewebstore.google.com/detail/adguard-%E5%B9%BF%E5%91%8A%E6%8B%A6%E6%88%AA%E5%99%A8/bgnkhhnnamicmpeenaelnjfhikgbkllg) | 5.6.2.9 | 安装成功 | 匹配广告脚本被拦截，普通请求返回 200。站点例外和自定义过滤待验收 |
| 8 | [免费VPN - 翻墙梯子 - Free VPN - 1VPN](https://chromewebstore.google.com/detail/%E5%85%8D%E8%B4%B9vpn-%E7%BF%BB%E5%A2%99%E6%A2%AF%E5%AD%90-free-vpn-1vpn/akcocjjpkmlniicdeemdceeajlmoabhg) | 4.2.3 | 安装成功，界面有内容 | 代理连接、PAC 和认证待验收 |
| 9 | [篡改猴](https://chromewebstore.google.com/detail/%E7%AF%A1%E6%94%B9%E7%8C%B4/dhdgffkkebhmkfjojejmpbldmpobfkfo) | 5.5.1 | 安装成功，界面有内容 | 发布者的脚本保存请求成功 |
| 10 | [Adblock Plus - 免费的广告拦截器](https://chromewebstore.google.com/detail/adblock-plus-%E5%85%8D%E8%B4%B9%E7%9A%84%E5%B9%BF%E5%91%8A%E6%8B%A6%E6%88%AA%E5%99%A8/cfhdojbkjhnklbpkdaibdccddilifddb) | 4.54.0 | 安装成功，界面有内容 | iOS 18.6 和 26.2 通过拦截广告与保留普通请求检查。订阅、站点例外及自定义过滤待验收 |
| 11 | [Video Download Helper](https://chromewebstore.google.com/detail/video-download-helper/lmjnegcaeklhafolokijcfjliaokphfk) | 10.7.9.2 | 安装成功，页面正文未显示 | iOS 18.6 的本地 MP4 已实际播放，原包的侧栏和弹窗都未显示资源列表 |
| 12 | [Grammarly: AI Writing Assistant and Grammar Checker App](https://chromewebstore.google.com/detail/grammarly-ai-writing-assi/kbfnbcaeplbcioakkpcpgfkobkghlhen) | 14.1352.0 | 安装成功，界面有内容 | 功能待验收 |
| 13 | [过滤广告 為 Youtube™](https://chromewebstore.google.com/detail/%E8%BF%87%E6%BB%A4%E5%B9%BF%E5%91%8A-%E7%82%BA-youtube/cmedhionkhpnakcndndgjdbohmhepckk) | 7.2.7 | 安装成功，测试页或扩展页超时 | 功能待验收 |
| 14 | [Get Token Cookie](https://chromewebstore.google.com/detail/get-token-cookie/naciaagbkifhpnoodlkhbejjldaiffcm) | 1.6.9 | 安装成功，界面有内容 | 功能待验收 |
| 15 | [Ambient light for YouTube™](https://chromewebstore.google.com/detail/ambient-light-for-youtube/paponcgjfojgemddooebbgniglhkajkj) | 2.38.17 | 安装成功，界面有内容 | 功能待验收 |
| 16 | [Ad Blocker: Stands AdBlocker](https://chromewebstore.google.com/detail/ad-blocker-stands-adblock/lgblnfidahcdcjddiepkckcfdhpknnjh) | 2.1.75 | 安装成功，测试页或扩展页超时 | 功能待验收 |
| 17 | [Google 翻译](https://chromewebstore.google.com/detail/google-%E7%BF%BB%E8%AF%91/aapbdbdomjkkjkaonfhkkikfgjllcleb) | 2.0.18 | 安装成功，界面有内容 | 功能待验收 |
| 18 | [Dark Reader](https://chromewebstore.google.com/detail/dark-reader/eimadpbcbfnmbkopoojfekhnkhdbieeh) | 4.9.135 | 安装成功，界面有内容 | 给本地网页应用暗色样式 |
| 19 | [Proton VPN: Fast & Secure](https://chromewebstore.google.com/detail/proton-vpn-fast-secure/jplgfhpmjnbigmhklmmbgecoobifkmpa) | 1.3.12 | 安装失败 | 后台启动失败，代理与认证待验收 |
| 20 | [Zotero Connector](https://chromewebstore.google.com/detail/zotero-connector/ekhagklcjbdpajgpjgmbionohlpdbjgc) | 5.0.218 | 安装成功，界面有内容 | 功能待验收 |
| 21 | [GoFullPage - Full Page Screen Capture](https://chromewebstore.google.com/detail/gofullpage-full-page-scre/fdpohaocaechififmbbbbbknoalclacl) | 8.12 | 安装成功，界面有内容 | 从浏览器工具栏截图并导出 PNG 和 PDF |
| 22 | [Custom Cursor for Chrome™ - 自定义光标](https://chromewebstore.google.com/detail/custom-cursor-for-chrome/ogdlpmhglpejoiomcodnpjnfgcpmgale) | 4.1.5 | 安装成功，界面有内容 | 功能待验收 |
| 23 | [1Password - 密码管理器](https://chromewebstore.google.com/detail/1password-%E5%AF%86%E7%A0%81%E7%AE%A1%E7%90%86%E5%99%A8/aeblfdkhhhdcdjpifhhbdiojplfjncoa) | 8.12.46.29 | 安装成功，页面正文未显示 | 保管库登录、填充和桌面联动待验收 |
| 24 | [Volume Booster](https://chromewebstore.google.com/detail/volume-booster/ejkiikneibegknkgimmihdpcbcedgmpo) | 1.0.7 | 安装成功，界面有内容 | 音量放大需要标签页音频捕获 |
| 25 | [沉浸式翻译 - AI 双语网页翻译 \| PDF翻译 \| 视频翻译 \| 漫画翻译](https://chromewebstore.google.com/detail/%E6%B2%89%E6%B5%B8%E5%BC%8F%E7%BF%BB%E8%AF%91-ai-%E5%8F%8C%E8%AF%AD%E7%BD%91%E9%A1%B5%E7%BF%BB%E8%AF%91-pdf%E7%BF%BB%E8%AF%91-%E8%A7%86%E9%A2%91%E7%BF%BB/bpoadfkcbjbfhfodiogcnhhhpibjhbnh) | 1.35.4 | 安装成功，界面有内容 | 复测通过资源清单校验，打开原包弹窗 |

## 人气新榜

| 排名 | 扩展 | 商店版本 | 实测安装与界面 | 功能与待验收事项 |
| --- | --- | --- | --- | --- |
| 1 | [Canva可画Chrome扩展程序](https://chromewebstore.google.com/detail/canva%E5%8F%AF%E7%94%BBchrome%E6%89%A9%E5%B1%95%E7%A8%8B%E5%BA%8F/bjegfnhaogjfneindkaobkliokknbnfn) | 1.1.1 | 安装成功 | 功能待验收 |
| 2 | [PureKick - Ad Blocker for Kick](https://chromewebstore.google.com/detail/purekick-ad-blocker-for-k/mhicbhkhokaocipkioiibmficljoijnf) | 10.28 | 安装成功 | 功能待验收 |
| 3 | [myjobb AI - Auto Apply to jobs in seconds!](https://chromewebstore.google.com/detail/myjobb-ai-auto-apply-to-j/aeoggmbongnapneiobbkonlicmfagpfg) | 1.0.9 | 安装成功 | 功能待验收 |
| 4 | [MoviPlayer](https://chromewebstore.google.com/detail/moviplayer/ckleeigcopjnpehkjokijokjegknfgej) | 0.4.1 | 安装成功，工具栏打开原包播放器 | 通过资源清单校验。模拟文件选择后播放列表仍为空，系统文件选择器的实测待完成 |
| 5 | [Discord Web Plus \| Themes, Icons & UI Tweaks](https://chromewebstore.google.com/detail/discord-web-plus-themes-i/hcbklcddgdgdfmlappncepolopnlgfcp) | 1.9.7.3 | 安装成功，界面有内容 | 功能待验收 |
| 6 | [Coursera 视频翻译器](https://chromewebstore.google.com/detail/coursera-%E8%A7%86%E9%A2%91%E7%BF%BB%E8%AF%91%E5%99%A8/gipljhilblgebbldeiefbfcaidmhaofa) | 4.2.3 | 安装成功，界面有内容 | 功能待验收 |
| 7 | [Moxby](https://chromewebstore.google.com/detail/moxby/kogdciljkfifplhdainlinbppfpeenii) | 3.2.0 | 安装成功，测试页或扩展页超时 | 依赖桌面宿主和调试接口 |
| 8 | [Flightpoints – Google Flights 里程票扩展](https://chromewebstore.google.com/detail/flightpoints-%E2%80%93-google-fli/pgolmdmpglojmgejmnailgndobbooaha) | 3.2.1 | 安装成功，测试页或扩展页超时 | 功能待验收 |
| 9 | [opencode-chromium](https://chromewebstore.google.com/detail/opencode-chromium/hdljmmpfnhojebplbbgdgejoobmjcbml) | 2.0.5 | 安装成功，界面有内容 | 依赖桌面宿主和调试接口 |
| 10 | [Smart IPTV Stream](https://chromewebstore.google.com/detail/smart-iptv-stream/egffbdknbfmebgbhifbobbjjckbfpekb) | 1.1.1 | 安装成功 | 功能待验收 |
| 11 | [Privacy Shield for WhatsApp Web](https://chromewebstore.google.com/detail/privacy-shield-for-whatsa/dcgjfoimckkmcjclikpjmjampfpffnob) | 1.3 | 安装成功，界面有内容 | 模拟页面中的联系人和消息成功模糊，普通内容保留。登录后的站点界面待验收 |
| 12 | [Colored HubSpot — Dark Mode & Custom Colors](https://chromewebstore.google.com/detail/colored-hubspot-%E2%80%94-dark-mo/jgoemhaadjlhennipdccamggdllmpjkk) | 2.2.9 | 安装成功，工具栏弹窗可操作 | 从原包弹窗选择深色和自定义色后，模拟页面应用实际样式。登录后的工作台待验收 |
| 13 | [Qwen TTS Reader: Free AI Text to Speech](https://chromewebstore.google.com/detail/qwen-tts-reader-free-ai-t/bdbgodefpempnenofmppdmpdhegnioam) | 1.3.4 | 安装成功，界面有内容 | 功能待验收 |
| 14 | [ImageToPrompt](https://chromewebstore.google.com/detail/imagetoprompt/pgabcjhpgdcgbflabemecpficpknnpfn) | 1.3.29 | 安装成功 | 功能待验收 |
| 15 | [Rally for Onshape](https://chromewebstore.google.com/detail/rally-for-onshape/hanbmgaepnkkmmgafdpfocnjhfccckoh) | 1.2.30 | 安装成功 | 功能待验收 |
| 16 | [EZEE Automation](https://chromewebstore.google.com/detail/ezee-automation/ejabdlpcoaicgindbofphjiflnjmaemb) | 3.9.8 | 安装成功，界面有内容 | 功能待验收 |
| 17 | [Minded](https://chromewebstore.google.com/detail/minded/njelpllkicppncmcliplmdiigfgiaklf) | 3.0.0 | 安装成功，测试页或扩展页超时 | 有运行诊断，功能待验收 |
| 18 | [X Search Exporter – Scrape & Export Twitter Search Results](https://chromewebstore.google.com/detail/x-search-exporter-%E2%80%93-scrap/gjijemcjhpndenlobindkdjldmlhdhlm) | 1.1.0 | 安装成功 | 功能待验收 |
| 19 | [Pi Chrome Extension](https://chromewebstore.google.com/detail/pi-chrome-extension/gaiipemmndbniaehcbmabfmnaipkpndp) | 1.0.17 | 安装成功，界面有内容 | 功能待验收 |
| 20 | [Comparador](https://chromewebstore.google.com/detail/comparador/ocfpngpgnhjcpnolhjkpfanhgoalbbhd) | 1.5.5 | 安装成功，界面有内容 | 有运行诊断，功能待验收 |
| 21 | [Fillix - You Chill, We Apply](https://chromewebstore.google.com/detail/fillix-you-chill-we-apply/nldidalaibkmnjhkoajecahpkchpljmb) | 1.2.16 | 安装成功，界面有内容 | 功能待验收 |
| 22 | [HaloPlus](https://chromewebstore.google.com/detail/haloplus/ondioamcpkphlebmeocbhjmpdodpmklp) | 1.3.4 | 安装成功，界面有内容 | 功能待验收 |
| 23 | [JobHuntOS](https://chromewebstore.google.com/detail/jobhuntos/cmdfelnbelngbjahjeglfkaoeclcnjec) | 1.0.47 | 安装成功 | 功能待验收 |
| 24 | [Leadmate - Your AI LinkedIn Comment Assistant](https://chromewebstore.google.com/detail/leadmate-your-ai-linkedin/fanieghkdobmohionnmmdlojgacepkoc) | 1.1.0 | 安装成功，界面有内容 | 功能待验收 |
| 25 | [Rolestash: Job Application Tracker](https://chromewebstore.google.com/detail/rolestash-job-application/cncilbdakhabnocnjokbonggomndedgp) | 1.9.1 | 安装成功 | 功能待验收 |
