<p align="center">
  <img src="docs/assets/app-icon.png" width="128" height="128" alt="MailLingo 应用图标" />
</p>

<h1 align="center">MailLingo</h1>

<p align="center">
  macOS Apple Mail 原生原位 AI 邮件翻译扩展插件
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README_zh-CN.md">简体中文</a>
</p>

---

## 核心特性

- **原位沉浸渲染与双语对照**
  - 通过纯 CSS + HTML DOM 注入直接在 Apple Mail 正文区域内展示译文（**零 JavaScript、零弹窗**）。
  - 支持 **原位替换**（顶部横幅一键切换原文/译文）与 **段落双语对照** 两种排版模式。
- **三档触发模式**
  - **自动翻译**：打开外语邮件时由 MailKit 自动进行原位翻译。
  - **手动翻译**：浏览邮件时仅在本地检测语言并查缓存（**零 Token 消耗**）；需要翻译时点击 Mail 顶部原生横幅的「翻译此邮件」按钮，正文顶部平滑弹出纯 CSS + SVG 3D 多轨道思考球加载条，完成后原地刷新为译文。
  - **完全关闭**：直接透传所有邮件，不做任何检测或横幅注入。
- **无损 MIME 引擎**
  - 未修改的邮件头区与子段逐字节原样回写（支持 boundary 前缀精准判定、无头子段、深层嵌套、Quoted-Printable、Base64 及 GBK / ISO-8859-1 / UTF-8 编码）。
  - 严格跳过 S/MIME（`pkcs7`）与 PGP（`pgp-encrypted` / `pgp-signed`）加密或签名邮件。
  - 同时支持 HTML 邮件（基于 `SwiftSoup` 过滤 `code`/`pre`/`style`/`script`、纯链接、金额与邮箱）与纯文本邮件（支持 `format=flowed`、`delsp`、多级引用及 `-- ` 签名保留）。
- **容错翻译客户端与智能缓存**
  - 内置校准后的主流 OpenAI 兼容预设：**OpenAI**、**Google Gemini**、**DeepSeek**、**通义千问（DashScope 中国大陆 / 国际）**、**OpenRouter**、**Ollama（本地）**及任意自定义接口。
  - 支持分块并发请求、`408`/`409`/`429`/`5xx` 退避重试（尊重 `Retry-After`）、单块失败降级保留与推理模型（`o1`/`o3`/`o4`/`gpt-5`）自动省略 `temperature`。
  - 采用 SHA-256 v2 段落映射表 LRU 缓存：彻底避免不同邮件正文链接串用，且切换「原位替换 / 双语对照」直接复用缓存不再重复请求 API。
- **贴合 macOS 的轻量体验**
  - 纯 CSS 弹簧入场动画与 CSS Grid 同步让位展开，完整适配「减少动态效果」（`prefers-reduced-motion`）与深色模式。
  - 宿主设置 App 在关闭窗口（`Cmd + W`）后自动退出、不在程序坞遗留黑点；MailKit 扩展独立由系统按需拉起。

---

## 环境要求

- macOS 13.0 及以上
- Apple Mail
- Xcode 15.0+ 与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（可通过 `brew install xcodegen` 安装）

---

## 快速上手

### 1. 运行核心单元测试（无需打开 Xcode）

```bash
cd Packages/MailLingoCore
swift test
```

### 2. 配置本地 Team ID 与 App Group

复制仓库提供的本地配置模板（`Config/Local.xcconfig` 已加入 `.gitignore`，不会被提交）：

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

编辑 `Config/Local.xcconfig`，填入你的 Apple Developer Team ID：

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
APP_GROUP_ID = YOUR_TEAM_ID.com.yourname.maillingo
```

> **说明**：宿主 App `MailLingo` 与扩展 `MailLingoExtension` 会在编译时自动读取 `Info.plist` 中的 `MLAppGroupID`（`$(APP_GROUP_ID)`），并与两份 `.entitlements` 中的 App Group 保持一致，避免沙盒访问被系统拦截。

### 3. 编译、签名与安装

**方式 A — 一键命令行编译、签名并安装到 `/Applications`：**

```bash
./scripts/build-and-install.sh
```

（可选传入环境变量 `CODESIGN_IDENTITY="..."` 或 `APP_GROUP_ID="..."` 覆盖默认值。）

**方式 B — 在 Xcode 中打开工程：**

```bash
xcodegen generate
open MailLingo.xcodeproj
```

1. 分别为 `MailLingo` 和 `MailLingoExtension` 两个 Target 在 **Signing & Capabilities** 中选择你的开发团队。
2. 确认两个 Target 均勾选了 `App Sandbox`、`Outgoing Connections (Client)` 与 `App Groups`。
3. 选中 `MailLingo` Scheme 按 `Cmd + R` 运行一次设置界面，填入 Base URL / API Key / Model 并点击「测试连接」，随后按 `Cmd + W` 关闭窗口即可。

### 4. 在 Apple Mail 中启用

1. 打开 **Apple Mail** → **设置**（`Cmd + ,`）→ **扩展**。
2. 勾选 **MailLingo**。

---

## 常见问题排查

```bash
# 检查系统是否已识别并启用 MailKit 扩展（前缀为 + 表示已启用）
pluginkit -m -v -p com.apple.email.extension

# 实时查看扩展运行日志
log stream --predicate 'subsystem == "com.yourname.maillingo"' --level debug
```

---

## 目录结构

```text
MailLingo/
├── Config/
│   ├── Base.xcconfig                 # 默认 $(TeamIdentifierPrefix) App Group 配置
│   └── Local.xcconfig.example        # 本地 Team ID 覆盖模板（复制为 Local.xcconfig 使用）
├── MailLingo/                        # 宿主 macOS SwiftUI 设置 App（含自定义 AppIcon）
├── MailLingoExtension/               # Apple MailKit MEMessageSecurityHandler 扩展 (.appex)
├── Packages/MailLingoCore/           # 核心共享 Swift Package（MIME / HTML / Cache / Pipeline / Client / Tests）
├── scripts/
│   └── build-and-install.sh          # Release 编译、由内向外签名及安装脚本
├── .github/workflows/ci.yml          # macos-14 自动运行 swift test 的 CI 配置
└── project.yml                       # XcodeGen 工程生成配置
```

---

## 隐私与安全说明

- API Key 与偏好设置仅保存在本机沙盒 App Group 容器内（`UserDefaults(suiteName: AppGroupConfig.appGroupID)`），后续发布版计划迁移至共享 Keychain 访问组。
- **手动模式**下浏览邮件不会发起任何外网请求或消耗 Token，仅在你点击邮件顶部「翻译此邮件」后才调用所配置的模型接口。
- S/MIME 与 PGP 加密/签名邮件全程原样透传，不做任何解析改写。

---

## 致谢

- HTML 解析与 DOM 过滤基于 [SwiftSoup](https://github.com/scinfu/SwiftSoup)。
- 应用图标几何分层参考 [icons.kubai.design](https://icons.kubai.design)。
- 横幅弹簧入场与同步让位动效参考 [`@Kubai087`（《999 Design Tips · 027》）](https://x.com/Kubai087/status/2127553264422129781)。
- 翻译中加载横幅的 3D 多轨道思考球以纯 CSS + SVG 复刻自 [`libraries.dev/orbs`](https://libraries.dev/orbs)（`ThinkingOrb state="working"`）。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。你可以自由使用、修改与分发本项目代码（包括商业用途），但必须在软件的所有副本或主要部分中**保留原作者版权声明与许可声明（署名）**。
