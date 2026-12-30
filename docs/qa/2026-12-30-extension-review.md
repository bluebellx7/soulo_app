# Soulo 扩展复核 · 2026-12-30

在 Soulo 1.2.40 本地测试构建、已有 iOS 27.2 模拟器上复核[雨见目录](2026-12-29-rainsee-catalog.csv)。此前专项结果见[商店原包复核](2026-12-29-extension-store-review.md)。本轮补齐 174 个 Firefox 原包，未改动第三方分发包和线上扩展目录。

| 阶段 | 数量 | 依据 |
| --- | ---: | --- |
| 取得原包并预检 | 1,221 | 逐项解包、准备兼容副本、读取 WebKit 验证结果 |
| 通过预检 | 481 | 469 项无警告，12 项带警告。原先 415 项仍通过，15 项由失败变为通过，新增原包中 51 项通过 |
| 常驻后台受限 | 736 | 需要逐个确认唤醒方式、定时任务和跨页面状态，保留原有拦截 |
| 清单解析失败 | 4 | JSON 含注释，包内另有 MV2 后台 |
| 未取得可检包 | 479 | 470 项来源未唯一确认，3 项返回 HTTP 451，1 项超过大小限制，另有 5 项未拿到可验证版本 |

## 已操作的功能

最终构建再次预检 1,221 项，逐项结果与警告数一致。仅在隔离环境启用下表前六行的 12 个扩展，三轮操作均通过。804 单独验证了适配脚本。兼容改动随下次 App 构建生效。安装预检不覆盖登录、第三方服务、完整快捷键和实际网页上的全部功能。

| 目录编号 | 操作与边界 |
| --- | --- |
| 967、1182 | 工具栏连续三次重载。未检查缓存命中率和修饰键 |
| 1397、1462 | 导出当前测试标签地址，打开记事本并输入文字、检查格式控件 |
| 1547、283、911 | 分别打开 Gmail、Keep、联系人目标地址，未登录 |
| 349、1079、1003 | 打开元素选择浮层，识别非 Notebook 页面，显示性能分析浮层。未连接真实 Notebook |
| 1441 | 移除无关跳转，限定当前标签授权。验证反向量取 81 × 69、取消和再次打开 |
| 521 | 连续两轮窗口内视频放大与恢复 |
| 804 | 另用本地 WebKit 页面验证桌面和移动菜单、六档倍速、重复切页与播放器移除，未播放真实 YouTube 视频 |

645、804、1587 的 MV2 清单只有空脚本数组。遇到真实后台页或其他后台入口时仍保留检查。456 的 MV3 包提供了 Firefox 事件脚本，回退仅适用于确认缺少对应 worker 的情况。尚未测试 Salesforce 登录和业务操作。

## 复测

1. 将编号原包放在本地测试目录。使用隔离模拟器，在 SouloTests 测试进程设置 SOULO_STORE_PREFLIGHT 为该目录，运行 ExtensionAuditTests/testOptInStoreCatalogPreflight。核对 preflight.jsonl 的每条结果，该流程不启用扩展。
2. 使用下方命令校验[12 个已审样本](fixtures/firefox-toolbar-actions.json)的 SHA-256 并生成新目录。输出目录必须尚不存在。

```sh
python3 scripts/tests/prepare_firefox_toolbar_fixtures.py /path/to/numbered-xpi /tmp/soulo-toolbar-qa
```

3. 设置测试进程的 SOULO_STORE_MATRIX_FIXTURES 为新目录，运行 ExtensionAuditTests/testOptInStorePackageCompatibilityMatrix。核对 results.jsonl 中 12 个编号均唯一，installed、enabled、actionDispatched、featurePassed 均成立，runtimeErrors 为空。
4. 对 804 单独设置 SOULO_SPEED_CONTROL_XPI 为原包路径，运行 ExtensionAuditTests/testOptInVideoSpeedControlsHandleRepeatedNavigation。检查测试确实执行，版本不符时会跳过。

## 1.2.41 补测 · Infinity 新标签页

使用 [Edge 商店普通版](https://microsoftedge.microsoft.com/addons/detail/aadnmeanpbokjjahcnikajejglihibpd) 11.0.41，在 iOS 27.2 模拟器上验证。原包 SHA-256 为 `683e6de544a3b13abe1adffe4adf4d97537bb819a7770ebcae31a98fb0b0c507`。雨见目录第 19 项未提供可核对的商店 ID，本次结果单列，不改前一轮的统计，也不涵盖 Pro 版。

首次测试只渲染壁纸，扩展自己的页面调用了缺失的 `requestIdleCallback`。在扩展页面复用已有的空闲回调兼容实现，保留 WebKit 自带的实现。普通竖屏手机上调整 Infinity 搜索区，避免输入框过小和分类换行。

在独立模拟器的 SouloTests 进程中将 `SOULO_INFINITY_FIXTURE` 指向上述 CRX 的绝对路径，运行 `ExtensionAuditTests/testOptInInfinityNewTab`。测试使用临时安装目录，要求普通浏览且未配置自定义新标签页。检查安装权限预览、两次打开真实新标签、聚焦搜索框、跨标签读写并删除临时扩展存储项、停用后的回退。测试结果包内保留权限和桌面截图。未验证账号登录、云同步、外部服务和真机表现。

首次安装可以在权限页取消单项授权。选择通过商店链接快速安装时，可先关闭默认授权开关进入逐项确认。已有扩展更新保留原授权与拒绝记录。使用首页或自定义新标签页的用户保留原选择，隐私标签不使用扩展新标签页。
