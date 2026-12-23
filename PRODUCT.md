# Product

<!-- impeccable:product-schema 1 -->

## Users

公司内部员工，计划先让 10–30 人试用；不限制截图内容的使用场景。

## Product Purpose

让员工在任意应用的截图旁提问或翻译，直接复制结果。多张截图与各自的回答一起置顶，方便对照不同来源的内容。

## Operating Context

最终产品须同时支持 Mac 与 Windows，公司统一配置模型。当前 0.4 版供 macOS 14+ 本机试用，先复用用户已登录的 Codex 账号。

## Capabilities and Constraints

ScreenAsk 默认在菜单栏运行。按 F2 框选并提问，或者从菜单栏进入截图翻译。第一张正在处理时，可以继续截图和提交问题。请求依次生成，结果分别留在对应贴图旁。菜单栏可定位或隐藏贴图，主窗口可导入图片和回看对应对话。有待处理请求或已有结果的贴图关闭后，可以短时间撤销。

截图功能需要 macOS 屏幕录制权限。框选和置顶在本机完成。发送问题或使用截图翻译时，选中的区域随任务交给当前 Codex 账号的模型。截图翻译首次使用时在贴图旁确认。已提交的截图、问答、译文和收藏保存在本机，可按日期检索并重新贴图。Windows 客户端、公司统一模型与团队管理尚未实现，团队历史保存策略尚未确定。

## Evidence on Hand

outputs/codex-vision-test.png 为明确标注的模拟报价；outputs/codex-vision-test.json 为实际模型测试结果。

## Product Principles

- 先完成可用的截图问答闭环。
- 员工主动选择截图和发送问题。
- 如实区分试用能力与正式团队功能。
