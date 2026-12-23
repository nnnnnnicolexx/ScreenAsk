#!/bin/zsh
set -euo pipefail
output_dir=${SCREENASK_BUILD_DIR:-${0:A:h}}
output_dir=${output_dir:A}
cd "${0:A:h}"
target="$output_dir/ScreenAsk.app"
signing_preference="$HOME/Library/Application Support/ScreenAsk/signing-identity"
if [[ -v SCREENASK_SIGNING_IDENTITY ]]; then
    identity=$SCREENASK_SIGNING_IDENTITY
elif [[ -f "$signing_preference" ]]; then
    identity=$(<"$signing_preference")
else
    identity=-
fi
sources=(ScreenAsk.swift Capture.swift CaptureHotKey.swift FloatingQuestionPanel.swift FloatingTranslationPanel.swift PinnedImage.swift StatusPinsPopover.swift PinUndoToast.swift Workbench.swift HistoryStore.swift HistoryWindow.swift)
architecture=$(uname -m)
sdk=$(xcrun --sdk macosx --show-sdk-path)
compiler=$(xcrun --sdk macosx --find swiftc)

if [[ "$identity" != "-" ]]; then
    # Pin the exact certificate so a missing or ambiguous identity cannot change the signing mode.
    if ! identity=$(security find-identity -v -p codesigning | awk -v wanted="$identity" '
        $1 ~ /^[0-9]+\)$/ {
            name = $0; sub(/^[^"]*"/, "", name); sub(/"$/, "", name)
            if (wanted == name || toupper(wanted) == $2) { hash = $2; count++ }
        }
        END { if (count != 1) exit 1; print hash }
    '); then
        print -u2 "没有找到固定签名身份。请检查钥匙串、SCREENASK_SIGNING_IDENTITY 或本机签名设置。现有应用未修改。"
        exit 1
    fi
fi

check_target() {
    if [[ -e "$target" || -L "$target" ]]; then
        if [[ -L "$target" || "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist" 2>/dev/null)" != local.screenask.trial ]]; then
            print -u2 "目标不是预期的 ScreenAsk 应用：$target"
            return 1
        fi
    fi
    local running executable
    running=$(ps -axww -o comm=)
    for executable in "${(@f)running}"; do
        if [[ "$executable" == */ScreenAsk && "${executable:A}" == "$target/Contents/MacOS/ScreenAsk" ]]; then
            print -u2 "ScreenAsk 正从此位置运行。请先退出，或设置 SCREENASK_BUILD_DIR 在其他目录试编。"
            return 1
        fi
    done
}

fingerprint=$({
    shasum -a 256 build.sh "${sources[@]}" backend.py ../codex-vision-test.png
    "$compiler" --version 2>&1
    xcrun --sdk macosx --show-sdk-build-version
    print -r -- "$architecture" "$identity"
} | shasum -a 256 | awk '{print $1}')
stamp=Contents/Resources/build-inputs.sha256
if [[ -f "$target/$stamp" && "$(<"$target/$stamp")" == "$fingerprint" ]] && codesign --verify --deep --strict "$target"; then
    print -r -- "已是当前构建：$target"
    exit 0
fi

check_target
mkdir -p "$output_dir"
stage=$(mktemp -d "$output_dir/.ScreenAsk-build.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/ScreenAsk.app"
app="$bundle/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
"$compiler" -sdk "$sdk" -target "$architecture-apple-macos14.0" -module-cache-path "$stage/module-cache" "${sources[@]}" -framework AppKit -framework Carbon -framework UniformTypeIdentifiers -framework ScreenCaptureKit -framework Vision -lsqlite3 -o "$app/MacOS/ScreenAsk"
cp backend.py "$app/Resources/backend.py"
cp ../codex-vision-test.png "$app/Resources/example.png"
print -r -- "$fingerprint" > "$bundle/$stamp"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ScreenAsk</string>
<key>CFBundleIdentifier</key><string>local.screenask.trial</string>
<key>CFBundleName</key><string>ScreenAsk</string>
<key>CFBundleDisplayName</key><string>ScreenAsk</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.4</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign "$identity" "$bundle"
codesign --verify --deep --strict "$bundle"
check_target
# On macOS renamex_np can atomically exchange two complete app directories.
/usr/bin/python3 - "$bundle" "$target" <<'PY'
import ctypes
import os
import sys

source, destination = sys.argv[1:]
rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
flags = 0x2 if os.path.exists(destination) else 0x4  # RENAME_SWAP or RENAME_EXCL
if rename(os.fsencode(source), os.fsencode(destination), flags):
    error = ctypes.get_errno()
    raise OSError(error, os.strerror(error), destination)
PY
print -r -- "Built $target"
