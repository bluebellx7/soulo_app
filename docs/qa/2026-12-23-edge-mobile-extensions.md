# Edge 移动扩展兼容性核对 · 2026-12-23

按截图对应到 17 个 Edge 商店原包。使用商店更新信息校验包摘要，通过 Soulo 的安装、授权和运行流程测试。未定位到 Ning Sun 的 Video Upload Compatibility 原包，按要求跳过。

主要环境为 iPadOS 27.2 模拟器，部分用例在 iOS 18.6 模拟器复测。测试使用本地或模拟网页，未使用个人账号。表中仅记录实际覆盖的操作。

| 扩展 | 版本 | 验证结果与范围 |
| --- | --- | --- |
| [Buyhatke](https://microsoftedge.microsoft.com/addons/detail/gdgnlfdenkmjcfgjpnookbglpndleahm) | 5.1.181 | 模拟商品页面打开价格提醒与登录面板，未登录或订阅提醒。 |
| [Trancy 手机版](https://microsoftedge.microsoft.com/addons/detail/oomajmgkhamjhobdlibpaoljemjamffa) | 4.3.1 | 测试文章加载浮动按钮，iPad 另见侧边栏。未调用翻译服务。 |
| [五彩](https://microsoftedge.microsoft.com/addons/detail/gomphpadgmilcnpnelambpopcbkfkgdo) | 26.11.4 | 点击工具栏后页面挂载划线组件。未验证账号保存和同步。 |
| [Blue Marble](https://microsoftedge.microsoft.com/addons/detail/kdmbopkfflgpmjhkcokgnnmkegaaamef) | 0.82.0 | 模拟目标站点的画布页面显示状态和模板入口。未验证在线地图。 |
| [Cluing](https://microsoftedge.microsoft.com/addons/detail/oaaidbemenheminahjaojcafppklekjd) | 3.58.3.1 | 划线组件加载。iPad 的工作区初始化出现未处理的对象错误，缺少可归因的信息。未确认登录后的划线保存。 |
| [Stay 移动版](https://microsoftedge.microsoft.com/addons/detail/pibdgdkfbmlggmbmmgmjblmdigmdgbdb) | 1.0.8 | 打开脚本列表和管理入口。修复文件解析脚本变量重名和后台依赖 window 导致的初始化失败。未验证第三方脚本全集。 |
| [Ghostery](https://microsoftedge.microsoft.com/addons/detail/fclbdkbhjlgkbpfldjodgjncejkkjcme) | 10.6.17 | 面板显示拦截统计。修复标签没有可读框架时的异常。仍有扩展自带 Sentry 的初始化警告。 |
| [SponsorBlock](https://microsoftedge.microsoft.com/addons/detail/mbmgnelfcpoecdepckhlhegpcehmpmji) | 6.1.6 | 工具栏显示启用状态，选项页加载。未在线验证跳过片段。 |
| [Cookie-Editor](https://microsoftedge.microsoft.com/addons/detail/neaplmfkghagebokkhpjpoebhdledlfi) | 1.13.0 | 本地测试站点添加、编辑、删除通过。详见[专项记录](2026-12-23-cookie-editor.md)。 |
| [I don't care about cookies](https://microsoftedge.microsoft.com/addons/detail/oholpbloipjbbhlhohaebmieiiieioal) | 3.7.1 | 测试页 3 个横幅被隐藏。动态规则和白名单更新已按顺序执行。 |
| [Unhook](https://microsoftedge.microsoft.com/addons/detail/hebpjnnclppdnfghdnmhgdljmjpfhggk) | 1.6.9 | 弹窗显示信息流和相关推荐开关。未验证真实 YouTube 页面布局。 |
| [Raindrop.io](https://microsoftedge.microsoft.com/addons/detail/lpngnnjemnkjmgpoolldhiejhkmmgfge) | 6.8.7 | 测试环境授予可选站点和标签权限后显示登录入口。移除空的快捷键声明。未登录，未验证云收藏。 |
| [Global Speed](https://microsoftedge.microsoft.com/addons/detail/mjhlabbcmjflkpjknnicihkfnmbdfced) | 3.4.125 | 面板显示速率选项。此次只核对面板。 |
| [沉浸式翻译](https://microsoftedge.microsoft.com/addons/detail/amkbmndfnliijdhojkpoglbnaaahippg) | 1.36.5 | 面板显示源语言、目标语言和服务选项。适配此 Edge 构建的菜单注册。未调用翻译服务。 |
| [Dark Reader](https://microsoftedge.microsoft.com/addons/detail/ifoakfbpdcdoeenechcleahebpibofpc) | 4.9.138 | 面板可打开。本地网页注入样式，背景由白色变为深色。 |
| [Coupert For Mobile](https://microsoftedge.microsoft.com/addons/detail/fmpfpenogeehkhmffbjhhigdelkclhcl) | 6.5.4 | 安装和派发工具栏点击成功。模拟商品页未取得有效的商家券列表，后台出现请求错误，未验证浮窗或结算。 |
| [Keepa](https://microsoftedge.microsoft.com/addons/detail/ejefaeioamebhekmfaclajddbpnnobje) | 5.81 | 选项页正常显示。修复 Cookie 变更未携带详情时的访问异常。未验证登录后的价格追踪。 |

## 复测方法

运行 `ExtensionAuditTests.testOptInStorePackageCompatibilityMatrix`，使用对应原包和独立测试目录。逐项检查安装、点击派发、断言和运行时错误。弹窗关闭或测试等待超时需单独复测。商店包、登录数据及测试沙盒均不随代码提交。

兼容改写仅作用于匹配版本和脚本摘要的安装副本。重新发布的同版本脚本需要重新核对。测试时为 Raindrop.io 打开的可选权限没有改动用户的授权默认值。
