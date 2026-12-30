# Soulo 模板

[自定义市场](https://soulo.dkluge.com/custom-market.html) 中的模板在此维护，包括 12 个首页（含 yv9zpmkbvn 投稿的 Soulo）、8 个新标签页和 11 个小组件。`catalog.json` 记录源文件、模块、名称、正式作品 ID 和已上架版本。更新已上架模板时使用原作品 ID，以便设备上的安装记录能识别新版本。

- 首页和新标签页为可编辑的单文件 HTML。搜索与快捷入口调用 Soulo，便笺、计时和待办使用本机存储。
- 小组件为 WidgetKit 使用的 JSON。配置沿用现有市场协议，图标、主入口和中号快捷入口由 Soulo 渲染。
- 发布前使用市场校验器及 Soulo 渲染测试检查源文件、预览与交互。预览不使用个人书签和搜索记录。

布局参考了极简新标签页的主次分配、内容型工作台的快捷入口和壁纸上的对比度处理。[Bonjourr 项目](https://bonjourr.fr/) · [Jason Pepping 的新标签页设计](https://dribbble.com/shots/3568037-Browser-new-tab-dashboard) · [Manganum 设计案例](https://www.jdavydko.com/case-studies/manganum.html)

## 打开播放历史

在首页和新标签页的点击事件中调用 `Soulo.perform("playbackHistory")`，也可以用链接 `<a href="soulo-custom://action/playbackHistory">播放历史</a>`。入口会直接打开资料库的「播放历史」。

小组件的主入口和快捷入口均可使用 `"destination": "playbackHistory"`。快捷指令等外部入口可打开 `soulo://playback-history`。

## 继续播放与平台搜索

首页和新标签页可以在用户点击时调用 `Soulo.perform("playLast")`。如果要兼容旧版本，先用 `Soulo.getContext().actions.includes("playLast")` 判断，未支持时可打开 `playbackHistory`。模板只能发起播放，无法读取上次的标题、进度或媒体地址。

已使用 `data-soulo-search-controls` 的模板，可在点击事件中调用 `Soulo.searchOnPlatform("天气", "baidu")`。传入空字符串会打开该平台的搜索框，例如 `Soulo.searchOnPlatform("", "wechat")`。只接受当前分组里已显示的平台。自定义平台请使用 `Soulo.getContext().searchControls.platforms` 返回的 `id`，避免写死本机 UUID。

## 新增的桌面小组件

从 Soulo 1.2.39 起可安装这三款。继续播放打开上次播放的视频。灵感收集以收藏为主入口。浏览起点在中号和大号中提供八个独立入口，小号点按统一打开搜索。三款都不请求外部数据。

## 快捷入口小组件

默认卡片沿用原有配置。选择 `"layout": "shortcuts"` 后，小、中、大号分别显示前 4、8、16 项，按数组顺序排列。每项从 `destination`、`platform`、`url` 中选择一个。可用 `icon` 覆盖默认 SF Symbol。市场模板优先使用可跨设备识别的内置平台短名。

```json
{
  "version": 1,
  "title": "常用入口",
  "palette": "ink",
  "destination": "search",
  "layout": "shortcuts",
  "shortcuts": [
    { "title": "继续播放", "destination": "playLast" },
    { "title": "播放历史", "destination": "playbackHistory" },
    { "title": "百度", "platform": "baidu" },
    { "title": "微信搜索", "platform": "wechat", "icon": "bubble.left" }
  ]
}
```

## 市场预览与搜索框

- 「壁纸首页」「留白桌面」「晨昏时钟」「应用桌面」和「Soulo」使用当前壁纸。市场截图由 WebKit 加载 `preview/` 中的原创插画和立体场景，安装时不会替换用户的壁纸。
- 「今日清单」和「磁贴桌面」内嵌压缩的场景图，可以离线显示。切换自定义配色时降低场景图的不透明度。
- 「指令页」截图开启最近搜索，展示六个示例关键词。新安装时默认隐藏这一区域。
- 统一搜索框样式维护在 `shared/search.css`，执行 `python3 scripts/sync_template_search.py` 更新独立文件，再用 `--check` 验证。Soulo 保留原生搜索与旧版网页搜索的兼容路径。

## 快速链接与设置

首页和新标签页可以读取 `Soulo.getContext().quickLinks`。最多返回 10 个已固定的网页，包括从收藏夹选取和在管理页手动添加的链接，顺序与管理页一致。手动添加的链接不进入收藏夹，也不会写入书签导出文件。每项包含 `title`、`url` 和可选的 `favicon`。普通收藏仍可通过 `bookmarks` 读取。无痕浏览和模板预览不提供个人链接。

首页用 `wrapQuickLinks` 判断是否换行。开启时可使用等宽网格，关闭时保留横向滚动。监听 `soulo:contextchange` 以响应排序和显示偏好变化。

**模板内的快捷方式**由模板负责绘制、编辑和拖拽。Soulo 首页示例把这些交互直接写入导出的 HTML。点「＋」在弹窗中输入标题和网址，长按「＋」可直接管理首页图标。长按图标后拖动可以调整顺序。收藏区域已隐藏时，从布局设置进入管理会临时显示图标，点「完成」后恢复原状。模板用 `Soulo.getTemplateState()` 读取独立数据，用 `Soulo.setTemplateState(value)` 保存不超过 128 KiB 的 JSON。两者按模块和模板源码隔离，修改源码会切换到独立的数据文件。预览、无痕模式和不支持此接口的旧版不会提供这两个方法，调用前要检查它们是否存在。不要把自定义网址写入模块共享的 `localStorage`。

「应用桌面」「指令页」「每日索引」「阅览台」「潮汐桌面」「磁贴桌面」在 1.2.37 中首次打开时默认收起最近搜索。模板只调整当前页面的初始布局，已有的显示选择由 App 读取。新版由 App 统一处理默认值。

[Soulo](https://soulo.dkluge.com/custom-market/work/4b97c7e0-3112-4902-bcbf-038d1b915c16) 沿用原作品 ID 和署名，升级时保留原有的布局选择，默认仅在搜索时展示最近搜索。1.2.37 只有首页共用的本机存储，模板分别用 `com.dkluge.soulo.classic.layout.v1` 和 `com.dkluge.soulo.classic.links.v1` 保存布局与快捷链接，保留已有的布局设置和其他模板的数据。旧版中的存储键无法隔离其他首页模板，请勿保存含登录凭证的网址。支持独立存储的新版会读取旧链接，在首次修改时写入模板独立存储，重新打开确认保存成功后再移除旧链接副本。

示例只保存自定义链接和混排顺序。首页收藏通过 ID 引用，用户取消收藏后会从模板中消失。下面的 `Soulo.perform("quickLinks")` 打开全局快速链接管理页，适合希望直接管理首页收藏的模板。

```js
function renderLinks() {
  const context = Soulo.getContext()
  const list = document.querySelector('#links')
  list.classList.toggle('wrap', context.wrapQuickLinks === true)
  list.replaceChildren(...(context.quickLinks ?? context.bookmarks ?? []).map(item => {
    const link = document.createElement('a')
    link.textContent = item.title
    link.href = item.url
    return link
  }))
}
document.addEventListener('soulo:contextchange', renderLinks)
renderLinks()
document.querySelector('#manage').addEventListener('click', () => {
  const actions = Soulo.getContext().actions
  Soulo.perform(actions.includes('quickLinks') ? 'quickLinks' : 'bookmarks')
})
```

| 原生入口 | 动作 | 旧版回退 |
| --- | --- | --- |
| 管理快速链接 | `quickLinks` | `bookmarks` |
| 翻译偏好 | `translationPreferences` | `settings` |
| iCloud 同步与备份 | `backups` | `settings` |
| 备份列表 | `backupList` | `backups` |
| 扩展与脚本 | `extensions` | `settings` |
| 浏览工具栏与网页画中画配置 | `browserToolbar` | `settings` |

以上动作由用户点击触发。网页画中画需要在实际网页上选择区域。模板无法直接采集页面、读取备份、安装扩展或修改同步配置。


## 星屿桌面

[星屿桌面](home/orbit.html) 参考 [iTab 在线版](https://go.itab.link/) 的侧边分组、搜索和桌面卡片。可在[自定义市场](https://soulo.dkluge.com/custom-market/work/888e8d93-0f83-4bb8-8b7a-6e901a481ec0)安装，也可下载 HTML 后从 Soulo 的自定义首页编辑器导入文件。

- 可选落日、夜色或当前壁纸。默认收起侧栏。点左上角展开或收起，切换分组时保持展开。也可在桌面设置中切换「显示侧栏」。侧栏开关、卡片顺序和备忘录保存在本机。
- 长按图标或卡片弹出菜单，松手后仍可编辑、移动或隐藏。按住拖动可直接排序，松手保存。网站支持改名、换网址、自定文字图标和底色。预置网站可恢复默认，修改只在星屿内生效。系统入口保留原功能，媒体工具和影音可逐项改名和换网址。点「添加」建立网站、文件夹和分组。点齿轮进入「编辑与排序」也可以调整顺序。
- 天气支持手动选择城市、按网络估算城市，或授权粗略定位后查询附近观测站。前两项使用中央气象台，选定城市后自动更新。普通模式下应用首页后，点击「定位获取附近天气」才申请权限。预览和无痕模式不申请权限。附近观测将经纬度按四分之一度取整后向 Aviation Weather Center 查询。
- 上下滑动浏览整个桌面。热榜内左右滑动或点「换一批」翻页，每页 4 条。百度、微博、抖音热榜按需联网，前台显示时约每 5 分钟刷新，点榜单时间可手动刷新。微博使用热搜时光机公开的当前榜单，读取失败时尝试微博公开接口。抖音使用公开热榜。临时失败时可点「重试」，「全部」打开对应网站。
- 展开侧栏可进入 Soulo 多标签管理。点击搜索框使用原生搜索，放大镜打开分组菜单，麦克风调用语音搜索。桌面设置中的平台管理、快捷链接、脚本与扩展、壁纸和设置打开 App 对应界面。仅在支持相应操作的版本显示入口。


### 更新星屿桌面

修改脚本请编辑 [orbit.js](home/orbit.js)，样式和标记在 [orbit.html](home/orbit.html)。在 Node 能解析 terser 5.39.0 的环境运行 `node scripts/build_orbit.cjs` 生成 64 KiB 以内的独立 HTML。运行 `node scripts/build_orbit.cjs --check` 确认源码与内联脚本一致。使用 Playwright 的 Chromium 分别运行 `scripts/tests/test_orbit_scrolling.cjs` 和 `scripts/tests/test_orbit_interactions.cjs`，覆盖滚动、热榜、侧栏、定位、图标编辑和恢复。
