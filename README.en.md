# ScreenAsk

[简体中文](README.md) · **English**

**Pin several screenshots, ask AI about each one, and compare the answers side by side.**

Type a question beside a screenshot without opening a separate AI chat. While the first answer is coming in, capture another part of your screen and write your next question. Both answers stay beside their screenshots.

## Ask about several screenshots and compare the answers

![Two pinned screenshots with their own answer panels visible on the desktop](docs/images/screenask-multiple-pins.png)

The images show the current macOS interface with sample content.

**Keep several sources in view.** Capture regions from different pages, documents, or apps. Each selection becomes a pin that stays above your other windows. Capturing another region keeps the earlier pins in place. Drag or resize them to arrange the material you want to check.

**Ask beside the image.** Type a question beside a pin and press Return. The answer appears as the AI writes. The panel looks for space around nearby pins and answers. Hover over an answer to see an outline around its screenshot.

**Capture while you wait.** Press F2 to pin another region, type a question, and press Return. If the AI is busy, the question waits its turn and starts automatically. Click **取消等待** (cancel queued question) to withdraw it. Drag the pins to read their answers side by side.

**Follow up on any screenshot.** Longer answers display paragraphs, lists, and bold text. Scroll up to reread a passage while new text arrives below. Click **追问** (follow up) to ask again, or choose **… → 查看此图完整对话** to read that pin’s full conversation.

**Make room when you need it.** Press **Esc** in an answer panel, then use the badge on the pin to reopen it. Double-click a screenshot to close it. If it has an answer or a pending request, you have 3.5 seconds to undo the close.

**Manage your pins.** Hold **Space** while releasing a selection to pin the image on its own. Use the menu bar panel to find pins, or press **Option–Command–H** to hide or show them together.

## Screenshot translation

Choose **截图翻译** (capture and translate) from the menu bar and select a region. Confirm with **开始翻译** the first time. After that, releasing the selection submits it. For an existing pin, right-click and choose **翻译此图** (translate this image). Each translation stays next to its source so you can compare several at once.

After choosing capture and translate, use **F2** to keep translating. Each capture renews the mode. After five minutes of inactivity, F2 returns to capture and ask. Choose **截图提问** from the menu bar to switch back immediately.

![Two source screenshots displayed next to their individual translations](docs/images/screenask-translation.png)

The default target is Simplified Chinese. Use the language menu above a translation to retranslate that pin. Copy the text with **复制译文**, or click **追问** to ask about the screenshot and its translation.

## Review a full conversation

Choose **打开主窗口** (open main window) from the menu bar. Select a pin in the sidebar to see its preview, full conversation, and follow-up field. To bring in an existing image, select, drop, or paste it in the main window, then click **置顶当前** (pin current image).

![The workbench with a list of pins, an image preview, and a multi-turn conversation](docs/images/screenask-workbench.png)

## Daily history and favorites

Choose **每日记录** (daily history) from the menu bar to browse submitted screenshot questions and translations by date. Follow-up questions about the same screenshot stay in one record with its original image and full conversation. Search questions, answers, or text recognized on your Mac, and filter by question or translation.

![Daily history showing records grouped by date, screenshot thumbnails, and a multi-turn conversation](docs/images/screenask-history.png)

Star a record to save it to **收藏** (favorites), where you can sort by recently starred or type. Use **贴图** (pin) to bring a historical screenshot back to the desktop and continue its conversation. Records and favorites remain available after closing pins, restarting the app, or changing Codex accounts.

![Favorites showing starred records, the original screenshot, and its translation](docs/images/screenask-favorites.png)

Both screenshots show the current macOS interface populated with sample records.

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

<details>
<summary>Shortcuts, privacy, and setup</summary>

- **Capture from any app.** Press **F2**, or **Fn + F2** if the key changes the display brightness.
- **Keep the pin and hide the answer.** Press **Esc** in the question panel. Use its **…** menu to copy an answer.
- **Your images.** Capturing and pinning happen on your Mac. When you submit a first question or use screenshot translation, the selected region goes to the model through your Codex account once the task reaches the front of the queue. Submitted screenshots, conversations, translations, and favorites are saved on your Mac in `~/Library/Application Support/ScreenAsk/History`. OCR runs locally. When you continue a restored conversation, prior turns about that screenshot are provided to the model as context.
- **Requirements and plans.** The app uses `/usr/bin/python3`. A Windows app and company-managed model settings are planned.

The build script targets the architecture of the Mac running it.

Quit ScreenAsk before rebuilding it in place. Set `SCREENASK_SIGNING_IDENTITY` to the full name or SHA-1 hash of a code-signing certificate. For a persistent local choice, save its SHA-1 hash to `~/Library/Application Support/ScreenAsk/signing-identity`. When no certificate is configured, the ad hoc signature can cause macOS to ask for screen recording access again after an update.

[Source code](outputs/ScreenAsk/) · [Full usage notes (Chinese)](outputs/ScreenAsk/使用说明.txt)

</details>
