# ScreenAsk

[简体中文](README.md) · **English**

**Pin several screenshots, ask AI about each one, and compare the answers side by side.**

Type a question beside a screenshot without opening a separate AI chat. Once the first answer is ready, capture another part of your screen or ask about another pin. The first answer stays beside its screenshot.

## Ask about several screenshots and compare the answers

**Keep several sources in view.** Capture regions from different pages, documents, or apps. Each selection becomes a pin that stays above your other windows. Capturing another region keeps the earlier pins in place. Drag or resize them to arrange the material you want to check.

**Ask beside the image.** Each pin has its own question field at the lower right. Type a question and press Return. The field becomes an answer that appears as the AI writes, with the original still visible beside it.

**Read the answers side by side.** Ask about one pin at a time. As the second answer appears, the first stays in view beside its own screenshot. Drag the pins to arrange the images and their answers where you can compare them.

**Follow up on any screenshot.** Click **追问** (follow up) beside an answer to keep discussing that image. The answers on your other pins stay visible.

**Make room when you need it.** Press **Esc** in an answer panel to hide it and keep the screenshot pinned. Click **提问** (ask) on the pin to reopen the panel, or use the panel’s **…** menu to copy the answer. Double-click a screenshot to close that pin and its answer together.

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
2. Choose **截图提问** (capture and ask) from the menu bar. Drag to select a region and release to pin it. Repeat to pin another. On first capture, allow ScreenAsk in **System Settings → Privacy & Security → Screen & System Audio Recording**, then quit and reopen it.
3. Type in the field beside the screenshot and press **Return**. Click **追问** (follow up) to continue.

To use an existing image, choose **… → 打开主窗口** (open main window) in a pin’s question panel. If you have no pins, choose **打开主窗口** from the menu bar. Select, drop, or paste an image into the main window, then click **贴图置顶** (pin image).

<details>
<summary>Shortcuts, privacy, and setup</summary>

- **Capture from any app.** Press **F2**, or **Fn + F2** if the key changes the display brightness.
- **Keep the pin and hide the answer.** Press **Esc** in the question panel. Use its **…** menu to copy an answer.
- **Your images.** Capturing and pinning happen on your Mac. Sending the first question sends the selected image and question to the model through your Codex account. The trial keeps no local chat history between sessions.
- **Requirements and plans.** The app uses `/usr/bin/python3`. A Windows app and company-managed model settings are planned.

The build script targets the architecture of the Mac running it.

Quit ScreenAsk before installing an update. To build a separate copy during a session, set `SCREENASK_BUILD_DIR` to another output directory. The default ad hoc signature can cause macOS to ask for screen recording access again after a code change. If you have an Apple code-signing certificate, set `SCREENASK_SIGNING_IDENTITY` to its full name or SHA-1 hash and use the same identity for subsequent builds.

[Source code](outputs/ScreenAsk/) · [Full usage notes (Chinese)](outputs/ScreenAsk/使用说明.txt)

</details>
