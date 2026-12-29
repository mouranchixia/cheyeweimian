# 学习通自动作答助手 · iOS 版

iOS 14 及以上、arm64、无第三方依赖（UIKit + WebKit）的侧载 App。它在 App 内嵌的学习通网页版里识别题目页，优先使用自测参考答案，其余题调用 OpenAI 兼容接口生成答案并填入，**不会自动交卷**。

## 识别对象

- 本工程识别的是 **App 内嵌的网页版学习通题目页**（WKWebView 默认 iPhone 手机 UA，`helper.js` 在独立 `WKContentWorld` 中注入；设置里可切换桌面版网页作为回退）。
- 手机上的原生学习通 App 是另一个进程。iOS 没有跨 App 读取界面、模拟点击的公开接口，因此“识别原生 App 界面”需要另一套方案：在 Mac 上用 XCUITest 驱动模拟器/真机。本工程不含这一部分。
- 需要登录时，请在本 App 的网页里登录学习通；会话 Cookie 保存在 App 自己的 WebView 数据仓库中。

## 功能

- **监听中**：每 1.5 秒检查一次当前页面。一旦进入学习通考试/自测题目页（`chaoxing.com` 下、URL 含 `exam/test`，排除答案查看页、超时页、验证码页），就自动开始一轮作答，并记住这次考试，防止重复触发。
- **自动答完**：手动开始一轮作答；再点一次“停止”可中断。
- **读取**：弹窗显示当前题型、题号和题干/选项。
- **设置**：接口地址（默认 `https://api.deepseek.com/chat/completions`）、API Key、模型名（默认 `deepseek-chat`）、主观题是否口语化、速度档位（考试节奏 / 稳定 / 快速 / 极速）、手机版/桌面版网页切换（默认手机版）。
- **日志**：查看本次运行记录。
- **自测模式**：先请求网页参考答案（`answeredView=1`）。有参考答案就直接用，没有才调用 AI；普通考试调用 AI。
- **客观题**：单选点选项、多选点选项、判断题点“对/错”。
- **填空/主观题**：写入输入框或 UEditor；多空/多小问按 `---` 分隔成多段，分别填入。
- **考试节奏**：按总题量估算用时，主观题按区间随机延迟逐字录入；“快速/极速/稳定”只调整轮询、跳题间隔等。
- **拼图滑块验证**：在验证码 iframe 内用纯 JS 做图像匹配并自动拖动；验证成功后自动重试刚才的保存或“下一题”操作（最多重试 4 次）。其他验证码仍需手动处理。
- 设置页的 API Key 保存在本机 App 沙盒的 `UserDefaults` 中。

## 使用

1. 安装并打开 App，先点底部 **设置**，填写 API Key（普通考试必须有；仅做自测时可以留空）、接口地址和模型，保存。
2. 在 App 内置网页里打开学习通并登录（首页 `https://i.chaoxing.com/base`）。
3. 进入要做的考试/自测题目页。保持“监听中”，助手会自动开始；也可以手动点“自动答完”。
4. 拼图滑块会自动尝试完成；其他验证码或异常需手动处理后再点“自动答完”继续。
5. 做到最后一题会停住，请自己在页面上检查并交卷。

## 源码结构

```text
ChaoxingHelper/
├── main.swift                  # UIKit 外壳、设置/日志页、监听与自动作答逻辑、AI 调用
├── helper.js                   # 在独立 WKContentWorld 运行的 DOM 适配层（读取题目/填答案/跳题/保存/自测接口）
├── Info.plist                  # 显示名“学习通助手”、包名 com.yg.chaoxinghelper、iOS 14、权限说明
├── AppIcon/                    # 7 个尺寸的图标
├── build-ipa.sh                # macOS 下 swiftc 编译 + 组包 + ad-hoc 签名 + 出 unsigned IPA
├── scripts/make_icons.py       # 重新生成图标（需要 Pillow）
├── .github/workflows/build-ipa.yml  # GitHub Actions 免费 macOS runner 编译并上传 IPA
└── .gitignore
```

`main.swift` 通过 `WKUserScript` 在文档结束时向所有 frame（含验证码 iframe）注入 `helper.js`，再用 `callAsyncJavaScript` 只在该内容世界调用 `window.__cx` 的 `stateJson / readJson / fill / type / editorIds / lastSave / next`。页面主世界看不到 `window.__cx` 或 helper 的辅助函数。

需要操作页面自身的 `submitForm / getTheNextQuestion / UE / editors / synFormAnswer` 时，helper 世界通过只注册在该内容世界的 `WKScriptMessageHandlerWithReply` 页面桥（`cxPage`）请求原生在对应 frame 的页面主世界执行；helper 侧返回 Promise 等待结果。无原生桥（如 Playwright 测试）时，helper 才回退到同世界直接调用。滑块校验请求的 jQuery.ajax 包装只在拖动前临时安装，捕获到 `captchaId` 请求后 200ms 内恢复。

局限：页面脚本仍能观察 DOM 变化、由页面函数发起的保存请求和 `isTrusted=false` 的合成事件；这些改动只隔离 helper 自身与原生桥，不能消除所有行为埋点或服务端风控信号。

## 构建

本机是 Windows，没有 iOS SDK，IPA 需要由 macOS 编译。两种方式：

- **GitHub Actions**：把 `ChaoxingHelper` 目录作为仓库根推到 GitHub，工作流会在 `macos-15-intel` 上执行 `build-ipa.sh`，产物是 artifact `ChaoxingHelper-ipa`（解压后得到 `ChaoxingHelper.ipa`）。目录上一层的 `打包成ipa-看这里.md` 给了从建仓库到安装的完整步骤。
- **本地 Mac**：`cd ChaoxingHelper && chmod +x build-ipa.sh && ./build-ipa.sh`，产物在 `build/ChaoxingHelper.ipa`。

`build-ipa.sh` 需要 Xcode 命令行工具；默认构建 arm64、iOS 14 部署目标，ad-hoc 签名，安装时由 Sideloadly 用你的 Apple ID 重签。

## 验证情况

- `helper.js` 的逻辑测试共 15 项，覆盖桌面单选/多选/判断/简答/填空/自测 fetch/过期题号拦截，手机版单选/多选/编辑器、鼠标和触摸滑块求解、滑块校验 `t` 字段修正、验证码 iframe 自动重试，以及原生页面桥的保存/跳题/编辑器隔离路径，全部通过（Playwright + Edge）。
- `main.swift` 经过语法解析，无语法错误。
- 已在 GitHub Actions 的 `macos-15-intel` runner 上成功编译并打包（run `52506718425`），生成 arm64 IPA；手机版与拼图滑块自动化的最终效果仍需在真机考试页验证。
