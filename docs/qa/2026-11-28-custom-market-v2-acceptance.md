# 自定义市场与 App 自定义完整实施本地验收（2026-11-28）

范围：对照 [AI_CUSTOMIZATION_PLAN.md](../../AI_CUSTOMIZATION_PLAN.md) 完成全部 6 类市场作品（首页、新标签页、小组件、搜索平台、用户脚本、浏览器扩展）、独立市场展示开关、独立 App 图标设置（移除图片导入）、编辑器直投/自动预览/内嵌 Apple 登录保表单/原作品重投、官网市场浏览与管理后台增强、Universal Links 接入与治理安全能力（可读源码审计、SHA-256 校验、覆盖前自动备份、举报、屏蔽作者、分级、已安装版本停用）。

全程仅使用本机临时 Postgres 与 Redis，未连接或修改任何生产库与生产服务，未公开网站导航入口（`CUSTOM_MARKET_PUBLIC = False`）。

## 校验命令与结果

| 范围 | 命令 | 结果 |
| --- | --- | --- |
| 后端类型检查与构建 | `yarn check:api`、`yarn build`（`dkluge-website-api`） | 通过 |
| 后端全量单测与接口测试 | `SOULO_TEST_DATABASE_URL=<scratch> yarn test --maxWorkers=2` | 61 个套件、581 个用例全部通过（含 6 类校验、代码审计、预览图校验、独立开关、举报、屏蔽作者、停用 410、完整性校验） |
| 后端真实 HTTP E2E | `SOULO_E2E_DB=<scratch> SOULO_E2E_API=http://127.0.0.1:8813/api node test/soulo-market-e2e.cjs` | 通过（覆盖全 6 类投稿/审批、开关隐藏不影响已装、下架 vs 停用区分、举报处理、作者屏蔽、混淆/远程加载拦截） |
| 官网生成、校验与本地化 | `python3 scripts/build_website.py --check`、`python3 scripts/check_website.py`、`python3 scripts/check_localization.py --strict` | 全部通过（50 语言 strict 检查通过，市场页保持隐藏不入导航/sitemap/`llms.txt`） |
| 官网与审核后台无头 Chrome 验收 | Headless Google Chrome CDP 驱动 `custom-market.html` 与 `market-admin.html` | 全部通过（6 分类、预览图加载、`含脚本` 徽章、筛选/排序/搜索、详情弹窗 SHA-256/权限/举报/本地屏蔽作者、中英切换、错误重试；后台登录、脚本/扩展独立开关实时联动、隔离 `<iframe sandbox="">` + CSP HTML 预览、鉴权预览图、退回/通过/停用、举报处理、零 JS 异常） |
| Xcode 工程重新生成 | `xcodegen generate` | 通过（注册 5 个内置替换图标与 Associated Domains） |
| App 单元测试 | `xcodebuild test ... -only-testing:SouloTests/{CustomMarket*Tests,CustomizationTests,SouloURLRouteTests}` | 30 个用例全部通过（含 Universal Link 路由、Canonical SHA-256、本地代码审计、6 套内置图标预览资源、覆盖前自动备份与停用自动恢复默认） |
| App 模拟器端到端验收（iOS 17.4） | `xcodebuild test ... -only-testing:SouloUITests/CustomMarketUITests` 及 `CustomizationUITests` | `CustomMarketUITests` 2/2 通过（编辑器直投 + 填表后内嵌 Apple 测试登录保留表单 + 退回看原因原作品重投 + Soulo 内置浏览器浏览并触发原生安装确认页 + 停用后 410 并自动恢复默认首页 + Safari 外部拉起安装）；`CustomizationUITests` 6/6 适用用例通过（含独立「应用图标」多样式即时切换与恢复默认） |
| App 浏览器扩展安装与图标验收（iOS 18.6 QA） | `xcodebuild test-without-building ... -destination 'id=031C4EB1-09EC-425F-A1DA-BD725E1AF644' -only-testing:SouloUITests/CustomizationUITests/{testInstallationOpensScriptDetailsAndExtensionPopup,testBuiltInIconChangesTheInstalledAppIcon}` | 2/2 通过（用户脚本详情页、WebExtension 权限审查页与弹窗、内置图标切换全部通过） |

## 需在真机 / 生产环境完成的项目

1. **生产数据库增量迁移**：正式发布 API 前，在生产 `dkluge_website` 中以事务执行 `dkluge-website-api/prisma/sql/2026-11-soulo-custom-market-v2.sql`（纯增量：扩展 `SouloMarketVersion` 列并新增 `SouloMarketSetting`、`SouloMarketReport`、`SouloMarketBlockedAuthor` 3 张表）。
2. **真机 Sign in with Apple**：生产环境禁用 `SOULO_APPLE_TEST_VERIFIER`，需在真机使用真实 Apple ID 验证编辑器内嵌登录与表单保留、投稿与撤回。
3. **真机 Universal Links 与 Nginx 路由**：
   - 将 `website/.well-known/apple-app-site-association` 发布至 `https://soulo.dkluge.com/.well-known/apple-app-site-association`，并确保 Nginx 返回 `Content-Type: application/json`（无重定向）。
   - 配置 Nginx 将 `/custom-market/work/<uuid>` 重写到 `/custom-market.html`（无 App 时平滑回退到网页作品详情与下载引导）。
   - 在真机 Safari / 微信 / 备忘录点击 `https://soulo.dkluge.com/custom-market/work/<uuid>` 验证直达 Soulo 原生安装确认页。
4. **账号注销撤销 Apple 令牌（TN3194）**：需配置 Sign in with Apple 私钥后再在生产验证 token revocation。
5. **公开官网入口时机**：当前保持 `CUSTOM_MARKET_PUBLIC = False`（市场页和审核页均为 `noindex`）；待真机验收通过并准备对外公开时再开启。
