# Soulo 扩展逐项复核 · 2026-12-29

使用 Soulo 1.2.40 本地构建、已有的 iOS 27.2 模拟器和隔离测试数据。优先下载 Edge 商店原包。在没有对应 Edge 包或需要交叉验证时才检查 Firefox 等版本。下表记录实际测试的版本，短指纹为原始下载包 SHA-256 的前 12 位，仅供识别。

## 网站

官网提交 `a47fac4f` 和 `51274827` 已发布。[浏览器扩展市场](https://soulo.dkluge.com/custom-market.html?module=webExtension) 保留投稿、作者、原始安装源和二维码。[扩展目录](https://soulo.dkluge.com/extensions.html#tampermonkey) 中的篡改猴改用通过脚本生命周期检查的 Edge 包。[Dark Reader](https://soulo.dkluge.com/extensions.html#dark-reader) 切换为 Edge 4.9.138，保留 Chrome 原入口作为备选。floccus 沿用 Edge。随后官网提交 `f7e391b9` 增加 24 个扩展入口（13 个 Edge、11 个 Firefox），官网共 36 项。已核对线上中英文页面、安装地址与素材。每项只覆盖所列测试，未验收所有功能，也未在旧版本上逐一验证。截图中 16 个名称对应官网 14 项（其中 2 项为候选），沉浸式翻译及缺少商店标识的 AI for Google、Baidu、Sogou 暂缓收录。

## 实测结果

| 扩展与商店 | 版本与指纹 | 已验证 | 限制和待测项 |
| --- | --- | --- | --- |
| [篡改猴](https://microsoftedge.microsoft.com/addons/detail/iikmkjmpaadaobahmlepeloendndfphd) · Edge | 5.5.1 · `2762ea83acca` | 弹窗、保存测试脚本、运行、刷新后持久化、站点授权、停用和重新启用。 | 重新启用时有过找不到标签的运行日志，最终功能断言通过。未覆盖任意第三方脚本和所有 GM 接口。 |
| [Circle 阅读助手](https://microsoftedge.microsoft.com/addons/detail/hjkjecmcifblnghjpcjaofpakjpgfjio) · Edge | 3.4.7 · `df91195fc3cf` | 网页识别、从工具栏进入阅读模式并查找测试正文，修复设置页空白。 | 未验收朗读、导出和账户功能。旧版 2.7.0 的常驻后台不兼容。 |
| [floccus](https://microsoftedge.microsoft.com/addons/detail/gjkddcofhiifldbllobcamllmanombji) · Edge | 5.14.0 · `0012ba788cb5` | 书签和文件夹读写、撤销权限、配置向导滚动、本地带认证 WebDAV 的 HTML 和 XBEL 双向同步。两份配置互不串写。 | Google Drive 和 Dropbox 在向导中提示授权不可用。未使用真实云账户。 |
| [AdGuard 广告拦截器](https://microsoftedge.microsoft.com/addons/detail/pdffkfellgipmhklpdmokmckkkfcopbh) · Edge | 5.6.4.25 · `1784ef4c4c8d` | 设置与规则更新测试通过。禁用内置拦截后，独立安装的原包在第 9、15、20 秒阻止 /ads/cbr.js，服务器未收到请求。对照脚本 6 次均能加载。 | 首次安装时第 0、2、5 秒仍放行目标脚本。规则列表先于拦截生效，不能保证首次打开网页就拦截。日志里仍有扩展自身的错误。 |
| [沉浸式翻译](https://microsoftedge.microsoft.com/addons/detail/amkbmndfnliijdhojkpoglbnaaahippg) · Edge | 1.36.7 · `34d65258b7a0` | 未登录弹窗、语言选择和翻译服务入口。隔离测试副本的本地模拟译文可通过全文事件显示和还原，工具栏触发的默认模式未通过。 | 未调用付费翻译，未验收登录、PDF、图片和视频字幕。 |
| [翻译网页 · TWP](https://microsoftedge.microsoft.com/addons/detail/eealjdikakfcjlaomfahhagikclhdhag) · Edge | 10.2.5.0 · `e069a65859ba` | 修复后台初始化和菜单注册，检查设置页和翻译面板的语言与网站选项。测试副本用合成译文验证回填，未验证在线服务。 | 在仅点按显示模式下，已确认点击工具栏前网页上没有面板，点击后原包插入移动翻译面板。未请求外部译文。 |
| AI for Google、Baidu、Sogou | 未确认 | 在雨见第 418 项找到标题和作者 ChatGPT。 | 未取得原始商店 ID，暂缓安装及发布。 |
| [Certainly Something](https://addons.mozilla.org/firefox/addon/certainly-something/) · Firefox | 1.2.3 · `a17728337f63` | 通过工具栏在获准访问的 Soulo 官网读取并展示四张证书，HTTP 和撤销标签权限时不返回证书。 | 接入当前页面的 WebKit 证书链。没有实现按请求 ID 查询、跨标签查询或 Firefox 全部连接信息。 |
| [SingleFile](https://microsoftedge.microsoft.com/addons/detail/efnbkdcfmcmnhlkaijjjmhjjgladedno) · Edge | 1.51.0 · `332a0c5846a8` | 修复侧栏吞掉保存动作和页面控制器异常。点击工具栏保存 HTML，断网重开后有全部 12 段正文和内嵌图片。侧栏内容可单独加载，Firefox 包也导出了 HTML。 | 检测标签组和离屏文档能力时有兼容性日志。未验收批量保存、自动保存、云盘和所有编辑选项。本地修复需随 App 发布。 |
| [Download All Images](https://microsoftedge.microsoft.com/addons/detail/focinmnfmbmhknhdaamhppgdhahnbgif) · Edge | 1.1.6 · `ecd0a9fd8281` | 修复空快捷键、嵌入面板消息和文件保存。测试缩小筛选阈值，采集内嵌和本地 HTTP 两张 PNG。打开保存的 ZIP 逐字节比对 3,375 和 1,042,356 字节的原图。 | 分块传输每条最多 256 KiB，后台仍需组装完整 ZIP。未覆盖独立图库、跨域大批量图片和所有保存模式，目录选择器依赖系统能力。 |
| [User Agent Switcher（候选）](https://addons.mozilla.org/firefox/addon/uaswitcher/) · Firefox | 1.4.121 · `3ae655a14dd3` | 改用扩展自己的会话规则。全局和含端口单站设置均经本地 HTTP 服务器核实主文档请求头。 | 商店署名 ntninja，源码署名 Schlarb，图标与截图一致。缺少雨见内部 ID。未验证全部子资源、跨域请求或浏览器指纹表现。 |
| [xcookie](https://addons.mozilla.org/firefox/addon/xcookie/) · Firefox | 1.3resigned1 · `89263505b38e` | 修复空列表引用错误，验证无 Cookie 时禁用操作、合成测试值按纯文本显示。 | 未使用个人会话。仅核验查看功能。 |
| [Ruffle](https://microsoftedge.microsoft.com/addons/detail/pipjjbgofgieknlpefmcckdmgaaegban) · Edge | 0.8.0.65535 · `dea29bfdaaf7` | 本地生成的 SWF 在 embed、object 和文件播放器中成功加载。验证尺寸、暂停恢复、音量、重载、11 项配置持久化、重置、停用与重新启用。 | WebKit 环境中扩展报告不支持按响应头匹配，隐藏了 SWF 直链接管。未覆盖所有 Flash 内容。 |
| [Search by Image](https://microsoftedge.microsoft.com/addons/detail/hckehkfhdkpmdlonmjaagiodlpjbonmc) · Edge | 8.5.4 · `0a4df0bc4f9f` | 修复工具栏关闭原网页、选图浮层进程退出及结果过渡页不跳转。使用官网公开图标验证选择图片、保留原网页、百度 5 张、必应 33 张、Google 8 张结果图。重编译后复测三项均通过。 | 搜狗停在首页，Yandex 返回临时停服页。未覆盖全部引擎及上传方式。 |
| [简悦](https://microsoftedge.microsoft.com/addons/detail/clgdhlhfiocphghdkdbgdlmfaafccfmc) · Edge | 2.3.0.810 · `d3bd180ac46a` | 修复含端口的网址查询。打开阅读模式，检查标题和正文。回归检查端口、标签页及其他筛选条件。 | 未验收高级功能和账户同步。 |
| [MobiDevTools（候选）](https://addons.mozilla.org/firefox/addon/mobidevtools/) · Firefox | 4.5.2 · `b7779057a19a` | 核对原作条目与标识 @mobidevtools，适配非持久后台，打开工具面板，识别 13 个标签，切换元素、控制台、网络与存储。 | 截图未提供作者，无法确认雨见条目是否采用此包。WebKit 缺少 Firefox 响应流接口，未验收全部网络工具。 |

## 雨见扩展目录

真机查看雨见「拓展管理 → 商城 → 全部」当时加载的 1,700 项，记录公开名称和作者。127 个标题显示为编码串，未凭编码猜测功能。未在真机安装第三方扩展。[逐项核对表](2026-12-29-rainsee-catalog.csv) 每一行使用雨见显示的顺序。没有可核验 ID 时，公开商店版本只代表候选安装包。

- 对照 [Firefox 附加组件](https://addons.mozilla.org/) 的公开条目和 [Edge 外接程序](https://microsoftedge.microsoft.com/addons/) 的重点条目。归一化大小写、标点等后，1,222 项名称和作者相符，6 项经人工核对仍有署名或名称差异，222 项仅有候选，250 项没有可靠对应。名称相符不能证明雨见分发的包完全相同。
- 共 1,047 项有版本、包指纹与清单。用 `testOptInStoreCatalogPreflight` 分四批执行安装预检，406 项通过且无警告，另 9 项通过但有 WebKit 警告，632 项因常驻后台要求被拒绝。该项测试未授予或运行未审查的扩展代码，不能代替功能验证。其余 653 项没有可用的包级结论。重点截图里部分扩展未出现在本次手机目录中，以上表单独记录。
- 637 个已检查包采用 MV2 常驻后台，包含清单省略 persistent 时的默认值。只有经过验证的特定版本才适配为事件页。需要持续运行的代理、同步或会话隔离功能不能靠改一个标志保证可用。权限列仅筛查部分差异大的 API，空白不代表兼容。在名称和作者匹配的记录里，199 项声明 webRequestBlocking，49 项声明 nativeMessaging，27 项声明 contextualIdentities，18 项声明 proxy。这些项目可能重合。
- 如遇通知授权请求，在模拟器中拒绝后重新测工具栏弹窗。没有将系统遮挡导致的弹窗超时记为扩展自身的功能结论。

### 其他重点项目

| 公开来源 | 已验证范围 | 剩余限制 |
| --- | --- | --- |
| [Dark Reader](https://microsoftedge.microsoft.com/addons/detail/ifoakfbpdcdoeenechcleahebpibofpc) 4.9.138 | 深色应用、站点关闭、重新开启、弹窗与设置 | 未覆盖所有站点和自定义样式 |
| [视频调速](https://addons.mozilla.org/firefox/addon/video-speed-control/) 0.1.6 | 删除无内容的操作快捷键声明，保留有效键位。实测播放中改为 1.5 和 1.75 倍 | 未覆盖全部嵌套播放器 |
| [侧边翻译](https://addons.mozilla.org/firefox/addon/edge_translate/) 2.4.1 | 设置语言，交换英法两种语言并回读 | 未调用外部翻译服务 |
| [Intelligent Speaker](https://addons.mozilla.org/firefox/addon/intelligent-speaker-tts/) | 登录入口可见 | 雨见标题是编码串，仅按作者和用途推定。未调用朗读服务 |
| [Maps Assist](https://addons.mozilla.org/firefox/addon/mapsassistcustomwebsearch/) | 用户同意页可打开 | 未代为同意或修改搜索引擎 |
| [SwitchyOmega](https://addons.mozilla.org/firefox/addon/switchyomega/) | 测试非持久后台 | 仍依赖代理控制与跨扩展消息，不能承诺代理生效 |
| [Firefox Multi-Account Containers](https://addons.mozilla.org/firefox/addon/multi-account-containers/) | 测试非持久后台 | 缺少代理控制和独立身份容器，不能用共享会话模拟隔离 |
| [uBlock Origin](https://addons.mozilla.org/firefox/addon/ublock-origin/) | 校对作者发布包和商店摘要，测试非持久后台 | 存在初始化错误，未通过实际阻断验证 |
| [Video Downloader professional](https://addons.mozilla.org/firefox/addon/video-downloader-profession/) | 列表入口可见 | 加载存在错误，待验收文件落盘 |
| [ScriptCat](https://microsoftedge.microsoft.com/addons/detail/liilgpjgabokdklappibcjfablkpcekh) | 弹窗与设置、在原包编辑器新建并保存脚本、在本地模拟的 HTTPS 页面验证脚本执行 | 未验证后台脚本、云端同步和全部 GM API |
| VaSaham | 核对波斯语名称、英文名与署名 | 未取得可信安装包，暂缓 |

## 追加适配与验证

同一轮用 Edge 商店核对作者和包。只有名称相似的结果不作为同款安装。weAutoPagerize、Default Zoom 和 Pesticide 的事件页适配，以及 NoFollow 和 Dark Reader 的修复，都只对核对过的原包版本及文件指纹生效。未增加扩展授权。验证使用原包新装，未核验旧安装目录的升级迁移。

| 雨见序号与来源 | 通过的检查 | 使用边界 |
| --- | --- | --- |
| 77 · [weAutoPagerize](https://addons.mozilla.org/firefox/addon/weautopagerize/) 2.1.0 | 从本地第一页按原包内置规则追加第二、第三页，顺序和数量正确。另测面板暂停与恢复、全局停用后保持一页。 | 临时状态按标签隔离，关闭后清理。仅覆盖匹配规则的分页，不代表所有搜索网站。 |
| 35 · [Default Zoom](https://addons.mozilla.org/firefox/addon/default-zoom/) 1.1.3 | 通过设置页保存并在新标签读回 30%、100%、135%、165%、200%。验证越界、空值和步长校验，回读七组旧值。扩展缩放与网站手动偏好隔离。 | 按 Soulo 的范围设置为 30% 到 200%，每档 5%。旧设置页允许的 201% 至 300% 在此版本中按 200% 显示和应用。 |
| 84 · [Pesticide](https://addons.mozilla.org/firefox/addon/pesticide-for-firefox/) 1.2 | 从工具栏连续切换六次。每次都核对页面实际轮廓与 CSS 数量。 | 按网页分别控制，未覆盖特殊框架和受限页面。 |
| 87 · [NoFollow](https://addons.mozilla.org/firefox/addon/nofollow-advanced/) 6.1.0 | 标记 nofollow、sponsored、ugc 和图片链接，普通链接保持原样。核对 robots、站点停用、临时停用和修改 CSS。修复保存时误读空标签。实测配置导出和导回、单独导入站点例外列表、更新同域条目、拒绝空值和错误 JSON，保存后回读网页的自定义样式。 | 系统不支持自定义扩展快捷键时不显示该入口。 |
| 85 · [Reading List](https://addons.mozilla.org/firefox/addon/reading_list/) 3.7 | 保存页面、编辑标题、检索命中和空结果、删除。 | 未验收独立侧栏与跨设备同步。 |
| 41 · [Find & Replace for Text Editing](https://addons.mozilla.org/firefox/addon/find-replace-for-text-editing/) 1.3.18resigned1 | 实际聚焦网页文本框，从工具栏打开，批量替换三个包含大小写差异的词，回读网页值。 | 未覆盖富文本与高级匹配。 |
| 108 · [Calculator](https://microsoftedge.microsoft.com/addons/detail/calculator/mjcpfkbdeflfachbkjdjeeliikeonnbl) 1.8.2 | 原包按键验证 12 组计算，检查键盘输入、模拟粘贴数字与忽略非数字、历史回填、清空、放大和还原。 | 部分批次首次快速重开会丢失结果和历史，暂不上架。 |

## 回归记录

- 本地测试构建成功。最新一轮 41 项定向 XCTest 全部通过，含标签页隔离、无效快捷键、UA 作用域与旧规则清除。另用本地数据检查 ZIP 分块上限、逐字节一致、取消、中断、偏移错误和下载权限拒绝。
- 首次混测时系统通知弹窗遮住了后续页面。在模拟器中点「不允许」，分开重测后证书、调速、朗读登录入口、侧边翻译、地图同意页均可打开。拒绝通知时图片 ZIP 也能完整保存。未修改真机的通知设置。
- 连续安装卸载压力测试出现过地图同意页超时、图片已经采集但没有保存 ZIP、Dark Reader 操作超时。换序后 10 项断言有 9 项通过，地图、图片 ZIP、两种 UA 和其他面板通过。Dark Reader 同轮重装后一次操作超过 4 秒。单独运行站点开关两项均通过。另一次单次安装中连续关闭、开启三轮，6 次状态检查全部通过。
- 后续确认 Dark Reader 4.9.138 有两种面板，原检测只识别其中一种。另修复后台唤醒期间弹窗读取空响应的异常，只重试读取，不重复发送修改。两种面板分别连续切换 6 次和 3 次，均通过，核对活动网页样式。未覆盖所有网站。
- Calculator 的独立复测曾连续四次恢复成功。换序后，部分批次首次重开会显示 0，随后再测又能通过。用 Soulo 实际面板关闭流程复测，仍出现一次失败和三次成功。失败前已在扩展本地回读 42 和大尺寸，重开时同源、同一持久化数据存储下已读不到记录。独立的 IndexedDB 测试标记也曾丢失，延长等待仍能复现。根因待定位，未在 App 另存计算记录。
- 测试程序会记录扩展运行日志和独立的功能断言。XCTest 执行完毕或扩展窗口出现均不等于通过。新版本或新来源需要重新验证，尤其是按包指纹适配的入口。

## 复核方式

- 使用项目的 `ExtensionAuditTests.testOptInStorePackageCompatibilityMatrix`。逐项读取 `results.jsonl` 的功能断言、运行错误、实际请求和文件签名。收集器运行成功只说明报告已生成。
- 验证自动翻页时，将三份本地页面按零起始序号放在测试清单前三项。第一、二页的下一页分别指向 `/audit-1.html` 和 `/audit-2.html`，最后一页不放下一页链接。滚动到底部，核对正文标识按顺序为 `p1,p2,p3` 且没有重复。换序混测时曾把下一页错指向选项测试页，修正测试链接后重跑，三个正文标识和顺序正确，面板开关依次为开、关、开，全局停用时仅显示第一页。
- 设置 `reopenAfterInteraction` 后，测试通过 Soulo 面板关闭回调重新触发工具栏操作。除恢复值外，核对 `popupSameOrigin`、`popupSameDataStore` 和 `popupPersistentStores`。只使用合成测试数据。
- 用 `testTampermonkeyScriptLifecycleWithLocalPackage` 验证脚本生命周期。用 `testFloccusEdgePackageReadsAndUpdatesSouloBookmarks` 的回环 WebDAV 分支验证两组格式、上传、修改、回读和权限撤销。
- 用 `scripts/tests/website_browser_checks.cjs` 检查中英文页面、安装地址、二维码、原投稿与备选商店版本。线上再检查窄屏与桌面宽度、图标加载和 Edge 跳转。网站静态资源与本地构建逐文件比对。
- 真机只核对了雨见目录。功能验证使用 iOS 27.2 模拟器，未操作用户真实账户或调用收费服务。App 改动仅在工作区，官网发布不会更新已安装的客户端。
