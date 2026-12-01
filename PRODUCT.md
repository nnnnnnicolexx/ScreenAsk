# Product

<!-- impeccable:product-schema 1 -->

## Users

公司内部员工，计划先让 10–30 人试用；不限制截图内容的使用场景。

## Product Purpose

复刻 Squint 的快捷截图问答流程：解释、翻译、提取内容、生成文案，员工自行复制使用；增加类似 Snipaste 的贴图置顶，便于对照截图工作。

## Operating Context

最终产品须同时支持 Mac 与 Windows，公司统一配置模型。当前 0.4 版供 macOS 14+ 本机试用，先复用用户已登录的 Codex 账号。

## Capabilities and Constraints

ScreenAsk 默认在菜单栏运行。需要导入已有图片时，用户可手动打开主窗口。在任意应用按 F2 框选，松开后截图自动置顶。用户直接在贴图右下角输入问题，发送后在同一位置阅读回答、继续追问。一次问一张，每份回答默认留在对应的贴图旁，用户可以同时对照多份回答，也可以单独收起其中一份。多张贴图可同时保留，支持拖动、滚轮缩放、复制和保存。菜单栏也可进入截图，ScreenAsk 位于前台时还可按 Shift + Command + 2。

截图功能需要用户在 macOS 设置中允许屏幕录制。进入截图模式时仅在本机临时冻结屏幕供框选，不持续记录屏幕；只有用户发送问题时才提交所选图片，贴图操作不调用模型。接入复用已有登录，不读取、复制或展示访问令牌。试用版不保存聊天历史。使用系统原生控件，不开展新品牌视觉设计。Windows 客户端、公司统一模型与团队管理尚未实现，正式接入与历史保存策略尚未确定。

## Evidence on Hand

outputs/codex-vision-test.png 为明确标注的模拟报价；outputs/codex-vision-test.json 为实际模型测试结果。

## Product Principles

- 先完成可用的截图问答闭环。
- 员工主动选择截图和发送问题。
- 如实区分试用能力与正式团队功能。
