---
name: ScreenAsk · 本机试用
description: macOS 14+ 原生截图、选区旁问答与置顶贴图的本机试用入口。
typography:
  section-title:
    fontFamily: system-ui
    fontSize: 15pt
    fontWeight: 600
  input-label:
    fontFamily: system-ui
    fontSize: 14pt
    fontWeight: 500
  body:
    fontFamily: system-ui
    fontSize: 15pt
    fontWeight: 400
  placeholder:
    fontFamily: system-ui
    fontSize: 14pt
    fontWeight: 400
  instruction:
    fontFamily: system-ui
    fontSize: 13pt
    fontWeight: 400
  metadata:
    fontFamily: system-ui
    fontSize: 12pt
    fontWeight: 400
spacing:
  transcript-line: 5pt
  inline: 8pt
  composer-inset: 10pt
  sidebar: 12pt
  root: 16pt
  bottom: 18pt
  column: 20pt
  window-horizontal: 22pt
components:
  screenshot-preview:
    width: 250pt
    height: 238pt
  composer:
    height: 76pt
    padding: 10pt
    typography: "{typography.body}"
  transcript:
    padding: 16pt
    typography: "{typography.body}"
---

# Design System: ScreenAsk · 本机试用

## Overview

当前 0.4 版供用户在 macOS 14+ 本机试用。主窗口使用 AppKit 标准控件，截图贴图与右下角的问答框均使用无边框浮窗。

本文记录 `outputs/ScreenAsk/` 下原生 Swift 界面的实际实现；`PRODUCT.md` 中的跨平台、公司统一模型与团队试用是产品背景，不代表当前界面已经具备相应功能。`work/screenask/surface.txt` 的 960×700 是早期表面描述，最终窗口尺寸以源码及本文为准。

**Key Characteristics:**

- 主窗口支持导入和预览。框选后截图自动置顶，贴图右下角直接进入提问，发送后在原位显示回答。
- 使用 macOS 语义颜色及系统控件，随系统外观适配浅色和深色。
- 布局以截图、对话与底部问题输入区形成直接的操作顺序。
- 答案保留模型返回的文本及 Markdown 原文，不进行 Markdown 排版。

## Colors

颜色的规范来源是 AppKit 语义 API，而非固定 HEX 色板。不同系统外观、辅助功能设置及 macOS 版本可能改变最终颜色；不为这些动态颜色编造静态值。前置 token 因此不包含 `colors`，原生映射记录于 `.impeccable/design.json` 的 `extensions.nativeAppKit`。

| 原生颜色来源 | 实际用途 |
| --- | --- |
| `NSColor.labelColor` | 常规标签、问答正文和角色标题 |
| `NSColor.secondaryLabelColor` | 截图占位提示、文件信息、截图快捷键说明、提交说明、底部状态及辅助文案 |
| `NSColor.textBackgroundColor` | 问答文本视图背景 |
| `NSColor.systemRed` | 追加到问答区的失败提示 |
| 黑色与白色 | 截图覆盖层使用 35% 黑色遮罩、白色选区边线和文字；提示背景为 80% 黑色 |
| AppKit 控件默认外观 | 窗口背景、输入区背景、按钮、边框、选择区域和焦点反馈；代码未覆盖为自定义颜色 |

没有自定义品牌主色或按钮强调色。按钮可用、禁用、按下和焦点外观由系统绘制。

## Typography

全部显式文本字体使用 `NSFont.systemFont(ofSize:weight:)`，未指定字重时为常规字重。前置 token 的 `system-ui` 表示系统字体角色；原生实现仍以 `NSFont.systemFont` 为准，中文及其他字形回退交由系统处理。

| 角色 | 尺寸与字重 | 用途 |
| --- | --- | --- |
| `section-title` | 15 pt，semibold | 「本次截图」「问答」；追加的「你」「回答」角色标题也使用此尺寸字重 |
| `input-label` | 14 pt，medium | 「你的问题」 |
| `body` | 15 pt，regular | 问题输入、欢迎说明及问答正文 |
| `placeholder` | 14 pt，regular | 截图预览空状态 |
| `instruction` | 13 pt，regular | 左侧截图快捷键说明 |
| `metadata` | 12 pt，regular | 图片名称与尺寸、提交说明、状态、追问提示及发送快捷键 |

通过 `append` 追加的问答段落使用 5 pt 附加行间距；欢迎文字直接赋给文本视图，不设置这一段落属性。没有自定义字距、等宽代码字体或固定字符行宽。按钮和菜单保留系统默认字体。

## Layout

所有尺寸为 macOS 逻辑点（pt），不是截图的物理像素。源码的初始窗口 `contentRect` 为 980×720；`NSWindow.minSize` 为 800×610，后者约束窗口整体尺寸，不能当作最小内容区尺寸。

| 区域 | 实际约束 |
| --- | --- |
| 根垂直栈 | 左右各 22 pt、顶部 20 pt、底部 18 pt；各直接子项间距 16 pt |
| 顶部操作行 | 水平排列，间距 8 pt，尾部弹性空白 |
| 主体左右栏 | 间距 20 pt；主体随可用窗口空间伸展 |
| 截图栏 | 固定宽 250 pt；垂直间距 12 pt |
| 图片预览 | 250×238 pt；图片等比缩放并居中；占位文字左右内缩 12 pt |
| 对话栏 | 宽度为主体宽度减 270 pt；高度跟随主体；内部间距 10 pt |
| 对话文本 | 文本容器内缩 16×16 pt；按视图宽度换行，垂直滚动 |
| 复制操作行 | 水平间距 8 pt |
| 问题输入区 | 固定高 76 pt，填满根栈宽度；文本内缩 10×10 pt，垂直滚动 |
| 底部状态与操作行 | 水平间距 8 pt；状态在左、弹性空白居中、操作在右；较长状态尾部省略 |

窗口可调整大小；截图栏保持固定宽度，对话区吸收宽度和主体高度变化。没有移动端断点、折叠侧栏、分页或导航栏。不要把当前窗口的几何参数推导为尚未实现的 Windows 界面规范。

## Elevation & Depth

应用没有自定义阴影、毛玻璃或渐变。层次来自标准窗口、原生 bezel 边框、系统文本背景和字号字重。问答浮窗与贴图使用浮动窗口层级，切换应用时不隐藏；截图覆盖层位于其上。窗口阴影由 macOS 管理；等待状态使用原生旋转进度指示器。

## Shapes

按钮使用 `NSButton.bezelStyle = .rounded`；预览使用 `NSImageView.imageFrameStyle = .grayBezel`；问答与输入区使用 `NSScrollView.borderType = .bezelBorder`，保留系统定义。截图覆盖层另绘 1.5 pt 白色选区边线及圆角 8 pt 的提示背景。

## Components

### 原生操作按钮

顶部依次是「截图」「选择截图…」「粘贴截图」「贴图置顶」「使用示例图」「新建问答」。所有按钮均为原生圆角 bezel；发送按钮额外使用 `.large` 控件尺寸，并未指定自定义背景、内边距或尺寸。

- 发送仅在模型已连接、未忙碌、已选择截图且问题非空时可用。
- 回答进行中禁用截图、换图、新建问答和发送，并显示「停止」；已有图片仍可贴图置顶。停止按钮在请求结束后隐藏。
- 「重新连接」初始隐藏；失败处理显示它，开始连接或连接成功时隐藏。
- 「复制回答」在当前回答存在任何文本时启用，包含已经收到的部分流式文本；复制结果为纯文本。
- hover、按下、焦点及禁用样式均交由 AppKit，不另加自定义状态颜色。

### 截图预览与文件选择

空状态显示居中的「拖入截图／或点击上方『选择截图』」；有图片时隐藏提示，等比居中展示图片。预览下方显示文件名与像素尺寸。选择文件使用窗口附属的原生 `NSOpenPanel`，一次选择一张图片。拖入文件与粘贴图片均汇入同一图片加载流程；忙碌时加载函数忽略换图请求，预览没有另绘忙碌遮罩或拖拽高亮。

选择图片后显示「截图已准备好，尚未发送」，并将焦点交给问题输入区。只有发送动作才会提交所选截图；左侧常驻说明告知图片提交给当前 Codex 账号模型，且试用版不保存聊天历史。

### 框选与贴图右下角提问

ScreenAsk 运行期间，全局快捷键 F2 进入截图模式。主窗口「截图」、菜单栏入口及应用激活时的 ⇧⌘2 也可进入截图模式。首次使用需在系统设置允许屏幕录制。屏幕在本机临时冻结供框选。Esc 取消，松开鼠标则将选区直接置顶。跨屏拖动限制在起始显示器。

贴图右下角显示默认 320×46 pt 的输入框，直接获得键盘焦点。Enter 或 ⌘↵ 发送，Shift + Enter 换行。发送后同一位置显示流式回答，按内容调整高度，点「追问」切回输入。每张贴图的回答默认持续显示，切到其他贴图提问时可以同时阅读各份回答。「更多」菜单保留复制回答、重新截图、再贴一份、打开主窗口和单独收起当前问答。浮窗随对应贴图移动或缩放，在屏幕边缘调整位置，关闭贴图时随之关闭。

### 置顶贴图与窗口生命周期

每次框选创建一张独立贴图，也可在主窗口将已导入图片置顶。拖动图片移动位置，滚轮缩放，双击图片即可关闭这张贴图和它的回答。右键或悬停时的「…」菜单提供提问、复制图片、保存 PNG、恢复原始大小和关闭操作。多张贴图可同时保留，复制和保存使用原图。

启动时只显示菜单栏图标。要导入或粘贴已有图片，从贴图问答框的「… → 打开主窗口」进入主窗口。没有贴图时，可在菜单栏选择「打开主窗口」。关闭主窗口会隐藏它，贴图及菜单栏入口继续可用。菜单栏可重新截图、关闭全部贴图或退出 ScreenAsk。退出时关闭贴图。Windows 与团队管理尚未实现。

### 问答记录

问答区是可选择、不可编辑的 `NSTextView`，带自动隐藏的垂直滚动条。新文本追加后滚动到末尾。角色标题为 semibold，正文为常规字重，失败提示为系统红色。

底层文本视图启用了 attributed text 支持，用于角色标题、段落与颜色；这不代表答案支持富文本排版。模型返回的 Markdown 标记、列表符号、表格分隔符和代码围栏按原文显示，没有 Markdown 解析、表格组件或语法高亮。用户可选择正文复制，也可用「复制回答」复制最近一次回答。

### 主窗口问题输入

输入区是纯文本 `NSTextView`，支持多行、撤销和系统编辑菜单。普通回车换行，⌘↵ 发送。截图载入后、一次回答结束后焦点返回此处。发送后清空输入内容；回答期间输入区仍可编辑，发送按钮维持禁用。

### 连接、等待与失败反馈

底部使用小号 `NSProgressIndicator` 与 12 pt 次要色文字表示连接、等待和回答状态。进度指示器停止时隐藏。回答结束显示可继续追问；停止后说明再次发送将基于本图开始新问答。模型错误通过问答区红色文字提供详情，主窗口底部提供重新连接操作；截图权限与图片保存失败使用原生 `NSAlert`。

## Do's and Don'ts

### Do:

- Do 使用 AppKit 语义颜色与系统字体，保留原生焦点和键盘编辑行为。
- Do 以最终 Swift 源码为几何和状态规则的依据，区分逻辑点、图片像素、内容区与窗口尺寸。
- Do 保持截图是否已选择、是否已发送和是否正在回答可见。
- Do 如实说明答案按文本显示，Markdown 原文不会自动转为富文本。

### Don't:

- Don't 将本机试用入口描述成已经完成的跨平台团队产品。
- Don't 为原生控件编造固定 HEX、圆角、阴影、hover 动效或品牌视觉规则。
- Don't 把 HTML/CSS 控件示意当作 AppKit 原生实现的真实预览。
