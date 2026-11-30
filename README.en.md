# ScreenAsk

[简体中文](README.md) · **English**

**Keep several screenshots on screen, ask AI about each one, and switch between their answers to compare the results.**

Pin the screenshots side by side over the app you’re using. Type a question beside one and watch the answer appear as the AI writes. Each pin keeps its own conversation. After one answer finishes, you can ask about another pin, then return to the first to check a detail or follow up.

[![ScreenAsk lets you keep several screenshots pinned, ask about each in turn, and revisit their answers.](docs/images/screenask-multiple-en.png)](docs/images/screenask-multiple-en.png)

## Ask about several screenshots and compare the answers

**Keep several sources in view.** Capture regions from different pages, documents, or apps. Each selection becomes a pin that stays above your other windows. Capturing another region keeps the earlier pins in place. Drag or resize them to arrange the material you want to check.

**Ask beside the image.** Each pin has its own question field at the lower right. Type a question and press Return. The field becomes an answer that appears as the AI writes, with the original still visible beside it.

**Use the same question across the screenshots.** Ask about the first image, wait for the answer, then move to the next. Using the same question and requested format makes it easier to compare the answers. Switch between pins to check where the results agree and where they differ.

**Pick up each conversation where you left it.** Returning to a pin restores its last answer and any question you had started typing. Click **追问** (follow up) to keep discussing that image.

**Use the results in your work.** Copy an answer from the **…** menu, or hide the question panel and leave the images above the app you're using while you write. The current version generates one answer at a time. Switch pins to view their respective results.

## What it looks like

The question field opens beside the selected screenshot. Here the reader asks “What does this mean?”

![A question typed next to a pinned screenshot.](docs/images/ask-about-headline.png)

Press **Return** and the answer appears in the same spot. The original stays visible beside it.

![The question field now shows the answer and a follow-up button beside the same screenshot.](docs/images/answer-beside-headline.png)

## Try it on a Mac

ScreenAsk 0.4 runs on **macOS 14 or later** and has been built on Apple Silicon. Install the Xcode Command Line Tools, then download the source and build the app.

```sh
git clone https://github.com/nnnnnnicolexx/ScreenAsk.git
cd ScreenAsk
zsh outputs/ScreenAsk/build.sh
open outputs/ScreenAsk/ScreenAsk.app
```

To ask questions, you need an internet connection and a local Codex login with access to a model that accepts images.

1. Open `outputs/ScreenAsk/ScreenAsk.app` and wait for **已连接当前 Codex 账号** (Codex account connected).
2. Choose **截图提问** (capture and ask) from the menu bar. Drag to select a region and release to pin it. Repeat to pin another. On first capture, allow ScreenAsk in **System Settings → Privacy & Security → Screen & System Audio Recording**, then quit and reopen it.
3. Hover over the pin you want and click **提问** (ask) to open its conversation. Press **Return** to send, or click **追问** (follow up) to continue.

Already have an image? Drop it into the main window or click **粘贴截图** (paste screenshot), then choose **贴图置顶** (pin image).

<details>
<summary>Shortcuts, privacy, and setup</summary>

- **Capture from any app.** Press **F2**, or **Fn + F2** if the key changes the display brightness.
- **Keep the pin and hide the answer.** Press **Esc** in the question panel. Use its **…** menu to copy an answer.
- **Your images.** Capturing and pinning happen on your Mac. Sending the first question sends the selected image and question to the model through your Codex account. The trial keeps no local chat history between sessions.
- **Requirements and plans.** The app uses `/usr/bin/python3`. A Windows app and company-managed model settings are planned.

The build script targets the architecture of the Mac running it.

[Source code](outputs/ScreenAsk/) · [Full usage notes (Chinese)](outputs/ScreenAsk/使用说明.txt)

</details>
