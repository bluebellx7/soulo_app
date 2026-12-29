# Soulo 静态网站

生产地址为 https://soulo.dkluge.com/ 。日常发布在项目目录运行 `bash website/upload.sh`。Git push 与网站部署是两个独立步骤。

上传脚本通过 SSH 密钥以 `soulo-deploy` 登录 `8.136.248.180`，把 Git 已跟踪的页面和静态资源上传到 `/srv/www/soulo/releases`。服务端核对 SHA-256 后原子切换 `current`，通过 HTTPS 检查首页和常用文件类型。校验失败时恢复上一个版本。首次从其他电脑发布前，需要为同一个部署用户配置公钥并核对服务器主机密钥。域名、证书与旧机回退见 [HTTPS 维护说明](DOMAIN_TLS.md)。

## 页面与设计

- `index.html`：产品首页。固定页头直接显示「自定义市场」和「导航」，「导航」直接打开网站导航页。支持中英文切换。
- `directory.html` 汇总 176 个不同网址，按工具、AI、科技、新闻、影视、阅读、音乐、股票、网盘和资源类展示。手机端每行三个站点，桌面端同时显示域名。仅在总导航显示的网站由 `scripts/templates/directory.json` 的 `links` 提供。
- 站外网页链接默认带 `nofollow`，`niupanpan.com`、`dkluge.com` 及其子域名除外。构建时由 `outbound_rel` 处理，市场动态链接使用 `market-links.js`。
- `sources.html`：85 个搜索模板、9 个分类，支持分类筛选、搜索及单项 / 分类 / 当前结果复制。
- `movies.html`：56 个影视网站、9 个分类，支持筛选、搜索和浏览器本地收藏。
- `resources.html`：合并磁力与网盘搜索，包含 46 个去重入口与 8 个分类。原 `magnets.html`、`pans.html` 会转到新导航的「资源类」。
- `stocks.html`：牛盘盘、行情图表与公共数据，共 19 个入口，支持分类、搜索与本地收藏。
- `reading.html`：20 个漫画、电子书、找书搜索和阅读工具入口；支持搜索、分类和本地收藏。
- `music.html`：歌曲搜索、无损资源、数字专辑与配乐音效，共 11 个入口；支持搜索、分类和本地收藏。
- `privacy.html`：App 隐私政策。

配色使用冷白 `#f6f7fb`、雾灰、墨色 `#242532` 与紫色 `#6957bc`；深色页面使用中性黑 `#111217`、灰紫表面与浅紫文字。正文使用 Avenir Next / 苹方，目录保留明确的文字层级和紧凑的网站卡片。站点图标以本地 PNG 提供，图标后方叠加同源图片的模糊背景，悬停或键盘聚焦时轻微展开，效果限制在卡片内部；缺少图标时显示文字标记；目录页没有外部字体、前端框架或运行时目录数据请求。

首页底部的下载引导、阅读目录及五个资源目录的空收藏状态复用 App 内手绘插画。原始 PNG 保存在 App 的资产目录；网页使用保留透明背景的 720×480 WebP，每张约 60–74 KB，显式保留宽高并使用原生延迟加载。两种外观均保留插画的淡紫、奶油色与 Logo 金色。

更新原始插画后，先运行 `python3 scripts/optimize_website_images.py`，再运行网站生成器；可用 `python3 scripts/optimize_website_images.py --check` 检查网页图片是否同步。原 App 图片不修改。

`favicon.svg` 内嵌原 App 图标的缩小版本，通过 SVG clipPath 形成透明圆角。公开页面均加载百度统计代码。

## 自定义市场与审核页

- `custom-market.html` 由 `scripts/templates/custom-market.html` 生成，复用扩展目录的导航、卡片和中英文切换。它是目前唯一在浏览器里读取接口的页面：`custom-market.js` 请求 `https://api2.dkluge.com/api/soulo/custom-market/v1/works`，只展示已审核上架的作品。接口失败时显示重试，禁用 JavaScript 时显示说明。作品文字一律用 `textContent` 写入；「在 Soulo 中安装」只会为 UUID 和正整数版本号生成 `soulo://custom-market/work/<id>?version=<n>`。
- 页面只在从 `localhost` 或 `127.0.0.1` 打开时才接受 `?api=http://127.0.0.1:<port>/api/soulo/custom-market/v1` 覆盖接口地址，线上页面忽略这个参数。
- `market-admin.html` 是管理员审核页，带 `noindex`，不在导航、站点地图和 `check_website.py` 的页面列表中。它用现有的 `/api/auth/login` 登录。访问令牌保存在当前标签页的会话存储，刷新时通过服务端验证，退出或失效时清理。可以查看待审、已上架、已退回和已下架版本，打开试搜，对比已上架版本，通过、退回和下架。
- 自定义市场是官网主导航的首项。市场中的「搜索平台」和「浏览器扩展」提供分类入口，原目录地址可继续用于旧链接。市场页列在站点地图和站点摘要中。
- 扫码使用作品的 HTTPS 通用链接。站点的 HTTPS Nginx 配置需要加载 `scripts/nginx/custom-market-work.conf`，为浏览器提供作品详情的网页入口。
- `upload.sh` 会检查审核页、扫码代码等市场静态资源。

## 更新目录

总览页由 `scripts/templates/directory.html` 和 `scripts/templates/directory.json` 生成，复用各专题原始 JSON，按完整网址去重。`categories` 使用“源文件名.分类 ID”，`sites` 使用“源文件名.站点 ID”，单个站点的配置优先。新增分类时应同步配置总览页分组。混合分组中的 `international` 列出该组要排在后面的海外站点 ID。国内与海外站点各自保留原有顺序，专题页不受影响。

第三方聚合、文件检索及下载入口集中在 `resources` 分组。将该组的 `enabled` 改为 `false` 后重新生成，即可在总览页同时移除分类入口、网站列表和对应结构化数据。原专题页及 JSON 仍可访问。如需全站撤下站点，还要清理相应专题源文件中的条目及重复网址。

影视、磁力与网盘目录源数据分别在 `website/movies.json`、`website/magnets.json` 与 `website/pans.json`，股票导航源数据在 `website/stocks.json`，所有条目均使用 `images/stock-icons/` 下的网站真实图标。影视使用 `scripts/templates/movies.html`，资源与股票导航共用 `scripts/templates/search-directory.html`。新增网站时维护唯一 ID、名称、HTTPS 地址、分类、用途简介、标签与图标文字；可选的 `icon` 指向 `images/movie-icons/` 或 `images/stock-icons/` 下的本地 PNG。`updated` 是整理日期，不能解释为全部站点的可用性保证。

搜索源数据在 `website/sources.json`，页面模板在 `scripts/templates/sources.html`，样式和交互分别在 `sources.css` 与 `sources.js`。生成器将目录及客户端数据直接写入 HTML；页面 JavaScript 只负责筛选和复制，不发起数据或图标字体请求。复制成功后保留浏览位置，配置预览按需展开；剪贴板不可用时展开预览供手动复制。

所有页面的顶部导航统一使用 `scripts/templates/navigation.html` 和 `website/navigation.css`。由生成器填入当前页面状态，品牌、菜单、语言与主题控件以及响应式尺寸与首页一致。全站支持中英文切换。修改公共导航后运行生成器，将受影响的页面一并提交。

```sh
python3 scripts/build_website.py
python3 scripts/build_website.py --check
python3 scripts/check_website.py
```

生成文件 `directory.html`、`movies.html`、`resources.html`、`stocks.html`、`magnets.html`、`pans.html`、`reading.html`、`music.html` 和 `sources.html` 随源文件一并提交。分类、名称、简介、链接和结构化数据在原始 HTML 中存在，不依赖 JavaScript 执行。禁用 JavaScript 时隐藏收藏和筛选控件，目录链接仍可使用。

## SEO 与 AI 搜索

公开页面具有独立标题、描述、canonical、Open Graph、Twitter 元数据、图标和 JSON-LD。首页描述 WebSite、Organization 与 SoftwareApplication；目录采用 CollectionPage、ItemList 和 BreadcrumbList；隐私页采用 WebPage 与 BreadcrumbList。结构化数据与实际页面内容对应，不添加虚构评分、价格或视频条目。

`sitemap.xml` 包含公开页面与真实编辑日期，`robots.txt` 提供站点地图入口并允许既有搜索和 AI 爬虫。`llms.txt` 与 `llms-full.txt` 提供页面链接、产品事实、目录用途与边界；它们是便于读取的补充资料，不是搜索收录所需的特殊协议。摘要区分 App 隐私政策和官网百度统计，避免沿用旧摘要中“官网无分析服务”等不准确表述。

首页中英文共用一个 canonical URL，因此没有伪造相同 URL 的语言替代页面。新增独立英文 URL 后再维护双向 hreflang 与站点地图。

实施依据：

- [Google：AI features and your website](https://developers.google.com/search/docs/appearance/ai-features)：AI 搜索继续遵循可抓取、可索引、实用内容等 SEO 基础。
- [Google：Sitemap overview](https://developers.google.com/search/docs/crawling-indexing/sitemaps/overview)。
- [Google：Introduction to structured data](https://developers.google.com/search/docs/appearance/structured-data/intro-structured-data)。

部署脚本会检查新页面、CSS、JS、SVG、站点地图和摘要的公网 MIME 类型。部署后可在已有 Google Search Console、Bing Webmaster Tools、百度搜索资源平台账户提交站点地图并观察抓取；本次代码改动不包含账户验证或第三方站长平台提交，也不承诺排名与 AI 引用。

## 浏览器验证

使用已安装的 Playwright 和 Chromium/Chrome，先启动本地静态服务：

```sh
python3 -m http.server 8765 --directory website
SOULO_PLAYWRIGHT_MODULE=/path/to/playwright \
SOULO_CHROME_PATH='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' \
node scripts/tests/website_browser_checks.cjs
```

也可让 `SOULO_PLAYWRIGHT_MODULE` 留空并使用环境中安装的 `playwright`；不设置 `SOULO_CHROME_PATH` 时使用 Playwright 默认 Chromium。测试会阻止百度统计请求，覆盖大小写与多关键词搜索、空结果、分类、收藏持久化、主题、中英文导航、复制配置、320/360/390/768/1280px 的页面布局、关闭 JavaScript 和禁止本地存储。桌面与手机的浅色、深色画面另做截图检查。

目录收录的站点入口需经过浏览器连通性检查，保留能进入实际内容页的入口，移出错误、证书异常、超时、劫持、用途变更或持续停留验证页的地址。目录不展示未经确认的“无广告”“永久免费”等标识，后续维护应按同样标准复查。

## 阅读、音乐与移动导航

阅读和音乐数据分别位于 `reading.json`、`music.json`，共用 `scripts/templates/content-directory.html`，配色及移动布局位于 `content-directories.css`。条目包含中英文名称、简介和标签；分类与页面文案随生成文件一起嵌入，不在运行时请求目录数据。两页各自使用独立的收藏键。

2026-11-02 的链接检查、修正地址与暂缓收录的原始条目保存在 `docs/website-link-audit-2026-11-02.json`。访问限制不等同于网站永久失效；重新加入前应复核实际内容，不把验证码或未完成加载的页面算作通过。

顶部菜单直接链接自定义市场和网站导航。站内入口、站点地图和摘要统一指向 `directory.html`。原有五个专题页保留旧网址和本地收藏功能。总览页的 `navigation.js` 负责分类筛选。禁用 JavaScript 时，分类链接可跳转至对应分组。
