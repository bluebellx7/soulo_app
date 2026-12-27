# Cookie-Editor 1.13.0 兼容性复测

本次使用 [Chrome 商店](https://chromewebstore.google.com/detail/cookie-editor/hlkenndednhfkekhgcdicdfddnkalmdm) 和 [Edge 商店](https://microsoftedge.microsoft.com/addons/detail/cookie-editor/neaplmfkghagebokkhpjpoebhdledlfi) 发布的 CRX。两个包共用面板代码，Chrome 版将网站访问列为可选权限。Soulo 按扩展名称、版本、面板入口及各脚本的 SHA-256 匹配，在安装和重新加载时适配本地副本。

## 复测结果

| 环境 | 结果 |
| --- | --- |
| iPhone 模拟器，iOS 18.6 | 最终 8 个原包用例通过，包括下方的无痕示例。早期连续安装时有两次后台启动超时，重跑通过 |
| iPhone 模拟器，iOS 27.2 | 9 个原包用例通过。改为原生系统版本判断后，12 项扩展回归测试通过。最后一次原包复测因其他应用切到前台而无效，备用机未完成启动 |
| iPad 模拟器，iPadOS 27.2 | 最终构建验证 11 个原包用例。前 9 项通过后，连续安装测试停滞，中止后单独复测剩余两项，选项保存和拒绝网站访问均通过 |

各组包含重叠场景，未将重复执行计为新增覆盖。连续重装停滞的原因尚未确定。未在真实使用中确认其复现条件。

## 原包问题与复测方法

用 `ExtensionAuditTests.testOptInStorePackageCompatibilityMatrix` 在隔离模拟器上安装原包。测试只用回环 HTTP 站点和短期合成数据。每次检查 `results.jsonl` 的安装、工具栏动作、功能断言及运行错误，单看 XCTest 总结果会遗漏功能失败。

| 场景 | 原包问题 | 验收方法 |
| --- | --- | --- |
| 无痕 | 标签未带存储区 ID，面板会读取普通会话 | 先在普通标签写入标记，再在无痕标签写入同名不同值。确认面板只显示无痕值，编辑后由网页读回，再回普通标签核对原值 |
| 权限 | Chrome 版已获当前主机授权仍要求上级域名的通配权限，禁用 Cookie 权限时脚本报错 | 单独授权当前主机，检查面板能打开。分别拒绝网站及 Cookie 权限，确认看不到记录且脚本无异常 |
| 新建与编辑 | 空域名写入看似成功，实际读不到。只改值可能附带开启 Secure | 从工具栏面板新建、编辑、删除，并核对网址作用范围、路径、Secure 和网页实际可见性 |
| 变更通知 | 27.2 通知缺少详情，18.6 在测试窗口内没有回调 | 面板保持打开，在另一条记录中保留草稿，新增、修改、删除测试记录并核对搜索结果。18.6 可见面板每 1.5 秒补查一次，27.2 合并事件后按当前网址和存储区读取 |
| 同名记录 | 不同路径共用一个列表标识，操作根路径记录可能误删子路径记录 | 分别在根路径和当前文档路径写入同名记录。列表和 JSON 应有两条，删除或改名根路径记录后子路径值应不变 |
| 导入导出 | Header 值包含等号时丢失记录，Netscape 过期时间丢失 | 检查 JSON 的 HttpOnly、SameSite、有效期，检查 Header 多条记录和等号，检查 Netscape 的 HttpOnly、有效期与含等号的值。拦截测试页面的复制命令，在内存核对三种格式，不写系统剪贴板 |

将测试用 CRX 和 `input.json` 放在临时目录，令 `SOULO_STORE_MATRIX_FIXTURES` 指向该目录。无痕条目示例如下，需与同一站点的普通会话前后对照一同运行。批量清除只在已确认站点内全部记录均为本轮合成数据的无痕标签执行。

```json
[
  {
    "id": "cookie-editor-private",
    "filename": "edge.crx",
    "expected": "Cookie-Editor",
    "privateBrowsing": true,
    "useToolbarPopup": true,
    "browserSetup": "document.cookie='soulo_qa=private; Path=/; Max-Age=120'; return document.cookie.includes('soulo_qa=private')",
    "assertion": "const wait=ms=>new Promise(r=>setTimeout(r,ms)); await wait(700); const row=document.querySelector('li[data-name=soulo_qa]'); const value=row?.querySelector('textarea'); if(value?.value!=='private') return false; row.querySelector('.header').click(); await wait(400); value.value='edited'; row.querySelector('button.save').click(); await wait(700); return true",
    "browserVerification": "const ok=document.cookie.includes('soulo_qa=edited'); document.cookie='soulo_qa=; Path=/; Max-Age=0'; return ok"
  }
]
```

## 验收边界

设置页验证了选项保存。未操作真实账号、浏览器全部站点的导出和清除，也未验证系统剪贴板、分区 Cookie、生产 HTTPS 登录流程、桌面开发者工具或真机。此次结果只覆盖上述两个发行包和具体场景。
