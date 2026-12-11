# warpgate-web-terminal-patch

给 **Warpgate 内嵌的 xterm.js web 终端**打的行为补丁：修掉三个在真实使用中会明显影响体验的问题，
并且**不需要修改 Warpgate 的 Rust 二进制**——整套补丁只是在 nginx 上覆盖两个前端资源。

本仓库面向公开阅读：里面出现的域名、IP、端口都是占位符（`ssh.example.com`、`192.168.x.1` …），
真实部署参数只保存在使用者本机的 `desensitize.local.json` 里，不进版本库。

## 一、这套补丁解决什么

### 1. 首次打开终端，每行只显示一半、表格错位（改一下字号才恢复）

Warpgate 把终端字体设成 `monospace-fallback`，对应的 `CaskaydiaCove` 是一个 **Web 字体**（110 KB OTF）。
浏览器对 Web 字体是**懒加载**的，而 xterm.js 在 `open()` 时就用 canvas **同步**测量字符宽高并缓存下来。
字体还没下载完，xterm 就用回退字体的尺寸完成了测量；字体随后到达，**xterm 不会重新测量**，
于是"测量用的字体"和"渲染用的字体"对不上：

- 字形比单元格高 → 每行只显示上半截；
- 字形宽度 ≠ 单元格宽度 → 表格列错位；
- 改字号会触发 xterm 重新测量 → 这时才恢复正常。

**补丁做法**：终端字体改用**本机已安装的等宽字体**（Cascadia Mono / Consolas / DejaVu Sans Mono …）。
系统字体是同步可用的，测量与渲染永远一致；同时在 CSS 的 `@font-face` 里也去掉 Web 字体引用。

### 2. 复制粘贴失效

xterm.js 的按键处理把 `Ctrl+C` / `Ctrl+V` 解析成控制字符 `ETX`(0x03) / `SYN`(0x16) 并 `preventDefault()`，
**浏览器的 copy / paste 事件根本不会触发**：

```
Ctrl+C  ->  发 0x03 给远端（相当于敲了 ^C），剪贴板里什么都没有
Ctrl+V  ->  发 0x16 给远端（quoted-insert），粘贴的内容进不来
```

**补丁做法**：接管按键处理（xterm 官方提供的 `attachCustomKeyEventHandler`），把这两个组合交还浏览器：

- `Ctrl+C` 且**有选区** → 浏览器复制；
- `Ctrl+C` 且**无选区** → 仍然发 `ETX`，保留"中断正在运行的命令"的行为；
- `Ctrl+V` → 浏览器粘贴。

### 3. 语音输入：同一句话在终端里出现两遍

Windows 语音听写（Win+H）和中文输入法走的是**合成（composition）**流程：
先显示带下划线的预编辑文字，说完之后输入法再把这段话"重新整理"一次。

xterm.js 的 `CompositionHelper.keydown()` 是这样写的：

```ts
if (this._isComposing || this._isSendingComposition) {
  if (ev.keyCode === 20 || ev.keyCode === 229) { return false; }        // IME 自己的键
  if (ev.keyCode === 16 || ev.keyCode === 17 || ev.keyCode === 18) { return false; }  // 修饰键
  // 其余按键：立刻结束合成，把当前预编辑文字发给远端
  this._finalizeComposition(false);
}
```

也就是说，**合成还没结束，只要来一个"不是输入法控制键"的按键，xterm 就立刻把当前预编辑文字发给远端**。
语音输入法在说话过程中会发出虚拟按键（`keyCode 252` / `key "Unidentified"`），
于是"说到一半的那句"被发了一次；等 `compositionend`，整句（重新整理后的版本）又被发一次——
命令行上就出现了**原始文字 + 整理后文字**，前后两遍。

**补丁做法**：接管 `CompositionHelper.keydown`，**合成进行中任何按键都不提交**，
只有 `compositionend` 才把文字发给远端；另加一个看门狗——
若输入法 60 秒不发合成事件，自动解除卡住的合成状态，避免终端吞掉所有按键。

> 上游修法见下面的「上游进展」一节：本仓库用的是"合成期吞掉所有按键"的宽修法，
> 上游 PR 用的是"只忽略虚拟键"的窄修法（保持上游"按回车先提交再执行命令"的既有行为）。

**补丁自己也踩过的坑（已修）**：把 `input` 事件里的删除/替换翻译成"退格 + 新文本"的那段逻辑，
一开始没有区分"合成中"和"合成外"。合成过程中 textarea 里放的是**还没提交的预编辑文字**，
用户按退格删拼音时浏览器会发 `deleteContentBackward`，那段逻辑就把它翻译成了发给远端的退格——
结果**已经输入到终端的字符被多退掉一个**。现在合成进行中的删除不再转发给远端
（预编辑的修改只在本地生效，由输入法自己负责）。

**上游原版在这个场景下同样是坏的**：按退格时 xterm 会把预编辑文字当成正文发给远端，
再附带一个退格，命令行上会多出一段拼音（本地对照用例 `test3.html` 里有实测数据）。

## 二、原理：nginx 精确路径覆盖

Warpgate 的前端资源是编译进 Rust 二进制里的静态文件，改不了。但 nginx 可以按**精确路径**覆盖：

```nginx
location = /@warpgate/assets/xterm-DjUtgNOr.js {
    alias /path/to/patch/xterm-DjUtgNOr.js;
    add_header Cache-Control "no-cache" always;
}
location = /@warpgate/assets/wrap-0bjQAV0S.css {
    alias /path/to/patch/wrap-0bjQAV0S.css;
    add_header Cache-Control "no-cache" always;
}
```

登录、会话、多标签、zmodem 等全部沿用上游，只有终端这一小块被换掉。
被覆盖的文件名带内容哈希，**Warpgate 升级后名字会变**，此时跑一次 `reapply.sh` 重新打补丁即可。

## 三、目录结构

| 文件 | 作用 |
|---|---|
| `wg-patch.js` | **补丁本体**：追加到 xterm bundle 末尾的运行时补丁（字体 / 剪贴板 / 合成期不提前提交 / 删除替换事件） |
| `reapply.sh` | 路由器上执行：重新检测资源名 → 从 Warpgate 拉原始资源 → 拼上补丁 → 覆盖文件 → 更新 nginx 覆盖并重载 |
| `deploy.ps1` | 从本机部署：上传补丁源码 → 触发重建 → 下载线上资源做语法与内容校验 |
| `selftest.html` / `selftest.js` | 同源自检页：加载**线上那份** xterm bundle，自动跑合成流程用例，并记录事件序列 |
| `decode_trace.py` | 把自检页上报到路由器 access log 的事件片段还原成可读的事件表 |
| `local-test/` | 不需要麦克风的本地对照测试（上游原版 vs 打补丁版） |
| `sync.ps1` | 把工作副本同步到本仓库并按 `desensitize.local.json` 脱敏 |
| `desensitize.example.json` | 脱敏映射表模板 |

## 四、怎么验证补丁真的生效

### 本地对照测试（推荐，不需要麦克风）

```powershell
pwsh -File .\local-test\run.ps1
```

脚本用无头浏览器跑同一串模拟事件（合成开始 → 预编辑增长 → 收到虚拟键 → 输入法重新整理 → 合成结束），
分别喂给**上游原版**和**打补丁版**：

| 场景 | 上游原版 | 打补丁后 |
|---|---|---|
| 语音流程 | 发 2 次：`今天天气很好` + `今天天气不错啊` | 发 1 次：`今天天气不错啊` |
| 普通打字 `a` | `a` | `a`（无变化） |
| 正常拼音提交 `ni`→`你` | `你` | `你`（无变化） |
| 合成中按普通键 | `ni` + `x` + `你`（拼音原文漏出去了） | `你` |
| 合成中按退格删拼音（`test3.html`） | `abc` + `ao` + 退格（拼音漏出去，还多退一格） | `abc`（已提交的字符完好） |

后四项是回归用例：必须与上游一致或更好，说明补丁没有破坏正常输入。
（`test3.html` 测的是"合成中按退格删拼音，已提交的字符不能被退掉"这一条。）

**真机验证（2026-12-11，Windows 11 + Win+H 语音听写 + 拼音输入法）**：
语音输入的句子不再重复出现；合成中按退格删拼音，已经输入到终端的字符也不再被退掉。

### 线上自检页

把 `selftest.html` / `selftest.js` 放到站点上（见下面的 nginx 段），访问：

```
https://<你的域名>/wg-selftest.html
```

页面加载后会自动跑一次合成流程用例，页面上直接显示 `PASS` / `FAIL` 和实际发给远端的内容；
控制台里还有：

```js
__measure()        // 字符单元格宽高、当前字体、字体加载状态
__voiceCompTest()  // 模拟"说一句 -> 收到虚拟键 -> 重新整理"
__voiceTest()      // 模拟 delete/insert 型 input 事件
__armCopyProbe()   // 装上 copy 监听并选中一段文本，随后按 Ctrl+C
__trace()          // 取回本次会话记录的事件序列
```

## 五、部署

路由器上（会重新检测资源名、重建补丁、更新 nginx 覆盖并重载）：

```sh
sh /path/to/patch/reapply.sh          # 资源名没变就什么都不做
sh /path/to/patch/reapply.sh --force  # 强制重建
```

从本机部署（上传补丁源码 + 触发重建 + 校验）：

```powershell
pwsh -File .\deploy.ps1
```

自检页需要在 nginx 里额外加两段：

```nginx
location = /wg-selftest.html {
    alias /path/to/patch/selftest.html;
    add_header Cache-Control "no-store" always;
}
location = /wg-selftest.js {
    alias /path/to/patch/selftest.js;
    add_header Cache-Control "no-store" always;
}
```

### 回滚

删掉 nginx 里那两个 `location = /@warpgate/assets/...` 段，然后

```sh
nginx -t -c /etc/nginx/uci.conf && /etc/init.d/nginx reload
```

即可恢复上游原始资源。

## 六、上游进展

这三个问题里，**语音重复是 xterm.js 自身的缺陷**（另外两个是 Warpgate 侧的配置/接线问题），
所以本补丁同时向上游反馈：

**xterm.js**（语音重复）

- Issue：<https://github.com/xtermjs/xterm.js/issues/6398>
  —— `CompositionHelper.keydown()` 在合成期间收到虚拟键（`keyCode 252` / `key "Unidentified"`）
  会提前提交预编辑文字，导致语音输入的句子被发送两次。
- PR：<https://github.com/xtermjs/xterm.js/pull/6399>
  —— 合成期间忽略"物理键盘不可能产生"的按键；附两个单元测试（其中一个在修复前会失败）。

**Warpgate**（字体与剪贴板）

- Issue：<https://github.com/warp-tech/warpgate/issues/3073>
  —— 终端字体改用系统等宽字体，或使用 xterm.js 的 `addon-web-fonts`
  （该 addon 就是为了解决"Web 字体晚于首次测量到达"这个问题）。
- Issue：<https://github.com/warp-tech/warpgate/issues/3074>
  —— 终端接入 `attachCustomKeyEventHandler`，把 `Ctrl+C`（有选区时）/`Ctrl+V` 交还浏览器。

## 七、脱敏说明

本仓库是工作副本的**脱敏发布版**：

- 域名、内网 IP、端口、本机绝对路径全部替换为占位符；
- 替换规则保存在使用者本机的 `desensitize.local.json`（已 gitignore），仓库里只有
  `desensitize.example.json` 模板；
- 工作副本改动后，运行 `sync.ps1` 重新同步 + 脱敏，再提交。

## 八、许可与致谢

- 补丁代码可自由使用；`local-test/xterm-upstream.js` 是 **xterm.js**（MIT）的编译产物副本，
  许可证见 `local-test/xterm-upstream.LICENSE.txt`。
- 感谢 [xterm.js](https://github.com/xtermjs/xterm.js) 与 [Warpgate](https://github.com/warp-tech/warpgate) 项目。
- 语音输入重复这个问题在 [Tabby issue #11916](https://github.com/Eugeny/tabby/issues/11916) 里也有记录，
  其中的事件序列是本仓库定位根因的重要依据。
