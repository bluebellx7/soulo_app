# 自定义市场本地验收（2026-11-27）

范围：搜索平台。只使用本机一次性的 Postgres 和 Redis，不连接生产库，不部署，不推送。

## 准备

```sh
# 一次性数据库和缓存（端口自选）
initdb -D /tmp/soulo_pg -U soulo --auth=trust && pg_ctl -D /tmp/soulo_pg -o "-p 54329 -k /tmp" -l /tmp/soulo_pg.log start
createdb -h 127.0.0.1 -p 54329 -U soulo soulo_market_test
redis-server --port 16380 --save "" --appendonly no --daemonize yes

# 后端（dkluge-website-api）：建表用 prisma db push，只对这个临时库
export U=postgresql://soulo@127.0.0.1:54329/soulo_market_test
WEBSITE_DATABASE_URL=$U npx prisma db push
psql -h 127.0.0.1 -p 54329 -U soulo -d soulo_market_test -c 'CREATE UNIQUE INDEX "SouloMarketVersion_one_pending_per_work" ON "SouloMarketVersion"("work_id") WHERE "status" = '"'"'pending'"'"';'
WEBSITE_DATABASE_URL=$U REDIS_URL=redis://127.0.0.1:16380 SOULO_APPLE_TEST_VERIFIER=1 NODE_ENV=development PORT=8811 \
  npx ts-node -r tsconfig-paths/register test/soulo-local-server.ts

# 静态官网
(cd website && python3 -m http.server 8812 --bind 127.0.0.1)

# 管理员账号和测试数据（脚本只接受本机数据库）
SOULO_E2E_DB=$U node test/soulo-market-seed.cjs approved=0 pending=0   # 打印一次性管理员账号
```

## 命令与结果

| 范围 | 命令 | 结果 |
| --- | --- | --- |
| 后端单元与接口测试 | `SOULO_TEST_DATABASE_URL=$U yarn test --maxWorkers=2` | 61 个套件、598 个用例通过 |
| 后端类型检查与构建 | `yarn check:api`、`yarn build` | 通过 |
| 后端真实 HTTP 流程 | `SOULO_E2E_DB=$U node test/soulo-market-e2e.cjs` | Apple 测试登录、投稿、退回、重投、通过、公开、下架全部通过 |
| 官网生成与检查 | `python3 scripts/build_website.py --check`、`python3 scripts/check_website.py` | 通过 |
| 官网浏览器检查 | Chrome 无头，覆盖列表、搜索、中英文、接口失败、忽略恶意 `?api=`、审核页登录、退回、通过、下架、手机宽度 | 通过 |
| App 单元测试 | `-only-testing:SouloTests/CustomMarket*Tests` 等 | 37 个用例通过（含 URL 路由和自定义原有测试） |
| App 端到端 | `TEST_RUNNER_SOULO_MARKET_ADMIN_USER=… TEST_RUNNER_SOULO_MARKET_ADMIN_PASSWORD=… TEST_RUNNER_SOULO_MARKET_API=http://127.0.0.1:8811/api xcodebuild test … -only-testing:SouloUITests/CustomMarketUITests` | 2 个用例通过 |

`CustomMarketUITests` 覆盖：App 内用 Apple 测试登录投稿，管理员退回，作者在「我的投稿」看到退回原因，提交新版本，管理员通过；另一份平台列表里打开 `soulo://custom-market/work/<id>?version=2`，预览、安装，再次打开显示已安装，平台列表里只有一个条目；用安装的平台搜索，请求地址正确；管理员下架后再次打开显示「已下架」，已装平台保留。第二个用例从 Safari 打开官网市场页，点「在 Soulo 中安装」，确认系统的「在 Soulo 中打开」提示，Soulo 显示作品详情。

## 未验证

- 真实 Sign in with Apple：本机只有后端的测试验证器（生产环境启动即报错），没有用真实 Apple 账号、Bundle ID 和 Services ID 验证过。
- 真实生产库：新表的建表脚本 `prisma/sql/2026-11-soulo-custom-market.sql` 只在本机临时库验证，没有也不会自动在生产库执行。
- 搜索结果页：模拟器访问 zh.wikipedia.org 超时，测试确认的是安装后的平台发出了正确的搜索地址 `https://zh.wikipedia.org/w/index.php?search=Soulo`，页面渲染本身依赖网络。
- 真机：Sign in with Apple 弹窗、Universal Links 不在范围内；官网到 App 的跳转只在模拟器的 Safari 里验证。
- 账号注销时撤销 Apple 授权（需要 Sign in with Apple 私钥）。
- `SouloTests` 全量运行中，`IncrementalFeatureTests` 和 `PlaybackSleepIntegrationTests` 的视频播放用例失败（播放时钟为 0）。它们不涉及本次改动的文件，工作区里这些播放文件还有未提交的修改，没有在干净基线上对比。

## 生产部署记录（2026-11-27）

| 项目 | 内容 |
| --- | --- |
| 数据库 | 在 `dkluge_website` 里一个事务新增 4 张表（`UserAppleIdentity`、`SouloMarketWork`、`SouloMarketVersion`、`SouloMarketReview`），表数从 26 变为 30，`User`、`Feedback`、`Template`、`UserFile` 行数前后一致，「每个作品一个待审版本」的部分唯一索引已建。没有删除或修改现有表。 |
| API | 镜像 `dkdraw-website-api:soulo-market-20261127164039`，基于上一版镜像 `6df683d`，叠加了新编译的 `dist` 和 Prisma 客户端。用 `deploy/release.sh --use-loaded-image` 发布。回滚容器：`dkdraw-website-api-rollback-soulo-market-20261127164039`（上一版）。 |
| 服务器配置 | `runtime.json` 新增 `APPLE_SIGNIN_CLIENT_IDS=com.dkluge.Soulo`，原文件备份为同目录的 `runtime.json.pre-soulo-market-20261127171749`。 |
| 官网 | 发布版本 `20261127T092646Z-KCjuV4`。新增 `custom-market.html/css/js` 和 `market-admin.html/css/js`。入口隐藏：导航、站点地图、`llms.txt` 里都没有，两个页面都是 `noindex`。 |

部署后的检查（只读，没有写入生产数据）：

- 市场列表返回空列表；未登录访问投稿和审核接口返回 401；Apple 登录接口对格式错误的令牌返回 `APPLE_TOKEN_INVALID`；官网域名的跨域预检通过；原有的 `common/sitemap` 接口正常。
- 线上官网：两个新页面 200，导航、站点地图、`llms.txt` 都没有市场入口；市场页在 Chrome 里请求生产接口，显示「还没有上架的作品」，没有页面错误；审核页显示登录表单。
- App：`testBrowsingTheProductionMarketNeedsNoLocalServer`（`TEST_RUNNER_SOULO_MARKET_PRODUCTION_SMOKE=1`）在模拟器里用生产地址浏览市场，显示空列表。

### 回滚

- API：`docker stop dkdraw-website-api && docker rename dkdraw-website-api dkdraw-website-api-failed && docker rename dkdraw-website-api-rollback-soulo-market-20261127164039 dkdraw-website-api && docker start dkdraw-website-api`。回滚后新增的 4 张表可以保留，旧版本不会用到它们。
- 官网：把 `/srv/www/soulo/current` 指回上一个版本 `releases/20261126T042345Z-fz1YTV`。

### 需要真机完成的验证

- 真实的 Sign in with Apple 登录和投稿（生产环境没有也不会开启测试验证器）。
- 管理员审核页登录和通过：需要一个 `role = ADMIN` 的现有账号。
