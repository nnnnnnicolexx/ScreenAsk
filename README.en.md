# ScreenAsk

[简体中文](README.md) · **English**

**Pin several screenshots, ask AI about each one, and compare the answers side by side.**

Type a question beside a screenshot without opening a separate AI chat. While the first answer is coming in, capture another part of your screen and write your next question. Both answers stay beside their screenshots.

## Ask about several screenshots and compare the answers

**Keep several sources in view.** Capture regions from different pages, documents, or apps. Each selection becomes a pin that stays above your other windows. Capturing another region keeps the earlier pins in place. Drag or resize them to arrange the material you want to check.

**Ask beside the image.** Type a question beside a pin and press Return. The answer appears as the AI writes. The panel looks for space around nearby pins and answers. Hover over an answer to see an outline around its screenshot.

**Capture while you wait.** Press F2 to pin another region, type a question, and press Return. If the AI is busy, the question waits its turn and starts automatically. Click **取消等待** (cancel queued question) to withdraw it. Drag the pins to read their answers side by side.

**Follow up on any screenshot.** Longer answers display paragraphs, lists, and bold text. Scroll up to reread a passage while new text arrives below. Click **追问** (follow up) to ask again, or choose **… → 查看此图完整对话** to read that pin’s full conversation.

**Make room when you need it.** Press **Esc** in an answer panel to hide it and keep the screenshot pinned. Click **提问** (ask) on the pin to reopen it. Double-click the screenshot to close it along with its answer and cancel any question still waiting or generating for that pin.

## What it looks like

The question field opens beside the selected screenshot. Here the reader asks “What does this mean?”

![A question typed next to a pinned screenshot.](docs/images/ask-about-headline.png)

Press **Return** and the answer appears in the same spot. The original stays visible beside it.

![The question field now shows the answer and a follow-up button beside the same screenshot.](docs/images/answer-beside-headline.png)

<details>
<summary>Earlier multi-pin workflow</summary>

![An earlier version switched between pins to show each answer.](docs/images/screenask-multiple-en.png)

</details>

## Try it on a Mac

ScreenAsk 0.4 runs on **macOS 14 or later** and has been built on Apple Silicon. Install the Xcode Command Line Tools, then download the source and build the app.

```sh
git clone https://github.com/nnnnnnicolexx/ScreenAsk.git
cd ScreenAsk
zsh outputs/ScreenAsk/build.sh
open outputs/ScreenAsk/ScreenAsk.app
```

To ask questions, you need an internet connection and a local Codex login with access to a model that accepts images.

1. Open `outputs/ScreenAsk/ScreenAsk.app`. Its icon appears in the Mac menu bar.
2. Choose **截图提问** (capture and ask) from the menu bar. Drag to select a region and release to pin it. If a permission alert appears, click **打开录屏设置** to open the system’s screen recording settings, allow ScreenAsk, and try again. If macOS asks you to restart the app, save any pins or answers you want to keep first.
3. Type in the field beside the screenshot and press **Return**. Click **追问** (follow up) to continue.

To use an existing image, choose **打开主窗口** (open main window) from the menu bar. Select, drop, or paste an image into the main window, then click **贴图置顶** (pin image).

<details>
<summary>Shortcuts, privacy, and setup</summary>

- **Capture from any app.** Press **F2**, or **Fn + F2** if the key changes the display brightness.
- **Keep the pin and hide the answer.** Press **Esc** in the question panel. Use its **…** menu to copy an answer.
- **Your images.** Capturing and pinning happen on your Mac. When you submit the first question about a pin, the selected image goes to the model through your Codex account once that question reaches the front of the queue. The trial keeps no local chat history between sessions.
- **Requirements and plans.** The app uses `/usr/bin/python3`. A Windows app and company-managed model settings are planned.

The build script targets the architecture of the Mac running it.

Quit ScreenAsk before installing an update. To build a separate copy during a session, set `SCREENASK_BUILD_DIR` to another output directory. The default ad hoc signature can cause macOS to ask for screen recording access again after a code change. If you have an Apple code-signing certificate, set `SCREENASK_SIGNING_IDENTITY` to its full name or SHA-1 hash and use the same identity for subsequent builds.

[Source code](outputs/ScreenAsk/) · [Full usage notes (Chinese)](outputs/ScreenAsk/使用说明.txt)

</details>
