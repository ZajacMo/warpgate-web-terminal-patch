# 本地对照测试

目的：**不需要麦克风**就能复现"语音输入同一句话出现两遍"的问题，并验证补丁是否有效。

```powershell
pwsh -File .\run.ps1
```

脚本做三件事：

1. 用 `xterm-upstream.js`（上游原始 bundle）和 `wg-patch.js` 生成两份 bundle：
   `xterm-orig.js`（原版）与 `xterm-patched.js`（打补丁）；
2. 起一个本地静态服务器（默认 8899 之外的 8898，用完自动关掉）；
3. 用无头 Edge 打开 `test.html` / `test2.html`，对两份 bundle 跑同一串模拟事件，
   把结果打印出来，同时写到 `dump_*.txt`。

## 模拟的是什么

真实的语音输入是：合成开始 → 预编辑文字增长 → 说话过程中输入法发出一个虚拟按键
（`keyCode 252` / `key "Unidentified"`）→ 输入法把整句重新整理 → 合成结束。

`test.html` 只测语音这一条路径；`test2.html` 额外测三个回归用例：
普通打字、正常拼音提交、合成中按了普通键；`test3.html` 测"合成中按退格删拼音，
已提交的字符不能被退掉"。

## 期望结果

| 文件夹 | 上游原版 | 打补丁后 |
|---|---|---|
| `test.html` | 发 2 次（`pass: false`） | 发 1 次（`pass: true`） |
| `test2.html` | 语音用例 `pass: false`；合成中按普通键会漏出拼音原文 | 语音用例 `pass: true`；不再漏出 |
| `test3.html` | 合成中按退格：拼音漏出去 + 多一个退格（`ok: false`） | 已提交字符完好（`ok: true`） |

`plainTyping` 和 `imeCommit` 两项在两份 bundle 上必须一致（说明补丁没有破坏正常输入）。

> 注意：脚本用 `?bundle=...&cb=<时间戳>` 加载 bundle，`cb` 是缓存击穿参数——
> 少了它，浏览器可能复用上一次的缓存 bundle，测出来的结果会是假的。
