#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="Emerald"
APP_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${ROOT_DIR}"

echo "==> Building ${APP_NAME} (${CONFIG})..."
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/emerald-clang-cache}"
export SWIFT_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-/tmp/emerald-swift-cache}"

# CommandLineTools ships MacOSX27.sdk without Xcode's SwiftUIMacros plugin; fall back to MacOSX26.sdk when needed.
if [[ -z "${SDKROOT:-}" && ! -d "/Applications/Xcode.app" && -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk" ]]; then
  export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"
  echo "==> Using SDK: ${SDKROOT}"
fi

swift build -c "${CONFIG}" \
  --disable-sandbox \
  --disable-index-store \
  --cache-path /tmp/emerald-spm-cache \
  --scratch-path "${ROOT_DIR}/.build" \
  --product "${APP_NAME}"

echo "==> Building StarlingMCPServer (${CONFIG})..."
swift build -c "${CONFIG}" \
  --disable-sandbox \
  --disable-index-store \
  --cache-path /tmp/emerald-spm-cache \
  --scratch-path "${ROOT_DIR}/.build" \
  --product "StarlingMCPServer"

echo "==> Building GmailMCPServer (${CONFIG})..."
swift build -c "${CONFIG}" \
  --disable-sandbox \
  --disable-index-store \
  --cache-path /tmp/emerald-spm-cache \
  --scratch-path "${ROOT_DIR}/.build" \
  --product "GmailMCPServer"

BIN_PATH="${ROOT_DIR}/.build/${CONFIG}/${APP_NAME}"
MCP_BIN_PATH="${ROOT_DIR}/.build/${CONFIG}/StarlingMCPServer"
GMAIL_MCP_BIN_PATH="${ROOT_DIR}/.build/${CONFIG}/GmailMCPServer"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: compiled binary not found at ${BIN_PATH}" >&2
  exit 1
fi
if [[ ! -f "${MCP_BIN_PATH}" ]]; then
  echo "Error: compiled StarlingMCPServer binary not found at ${MCP_BIN_PATH}" >&2
  exit 1
fi
if [[ ! -f "${GMAIL_MCP_BIN_PATH}" ]]; then
  echo "Error: compiled GmailMCPServer binary not found at ${GMAIL_MCP_BIN_PATH}" >&2
  exit 1
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cp "${MCP_BIN_PATH}" "${MACOS_DIR}/StarlingMCPServer"
chmod +x "${MACOS_DIR}/StarlingMCPServer"

cp "${GMAIL_MCP_BIN_PATH}" "${MACOS_DIR}/GmailMCPServer"
chmod +x "${MACOS_DIR}/GmailMCPServer"

# Generate a crisp emerald macOS app icon (.icns) directly using Python 3 stdlib
if command -v python3 >/dev/null 2>&1; then
  python3 - "${RESOURCES_DIR}/AppIcon.icns" <<'PY_ICON'
import math, struct, sys, zlib

out_path = sys.argv[1]
icns_entries = [
    (b"icp4", 16),
    (b"icp5", 32),
    (b"icp6", 64),
    (b"ic07", 128),
    (b"ic08", 256),
    (b"ic09", 512),
    (b"ic10", 1024),
]

def png_chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

def encode_png(w, h, rgba):
    raw = bytearray()
    stride = w * 4
    for y in range(h):
        raw.append(0)
        raw.extend(rgba[y * stride : (y + 1) * stride])
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) + png_chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + png_chunk(b"IEND", b"")

def render(size):
    buf = bytearray(size * size * 4)
    inset = size * 0.08
    half = size * 0.5 - inset
    rad = size * 0.22
    cx = cy = size * 0.5
    dr = size * 0.27
    dx_scale = 0.78
    for y in range(size):
        dy_c = abs(y + 0.5 - cy)
        for x in range(size):
            dx_c = abs(x + 0.5 - cx)
            qx = dx_c - (half - rad)
            qy = dy_c - (half - rad)
            sd = math.hypot(max(qx, 0.0), max(qy, 0.0)) + min(max(qx, qy), 0.0) - rad
            alpha = max(0.0, min(1.0, 0.5 - sd))
            if alpha <= 0.0:
                continue
            t = max(0.0, min(1.0, ((x / size) + (1.0 - y / size)) * 0.5))
            r = int(10 + t * (18 - 10))
            g = int(108 + t * (199 - 108))
            b = int(80 + t * (138 - 80))
            diamond_d = (dx_c / (dr * dx_scale)) + (dy_c / dr)
            if diamond_d < 1.0:
                blend = max(0.0, min(1.0, (1.0 - diamond_d) * (size * 0.14)))
                if diamond_d < 0.54:
                    tr, tg, tb = 198, 245, 228
                else:
                    tr, tg, tb = 255, 255, 255
                r = int(r * (1.0 - blend) + tr * blend)
                g = int(g * (1.0 - blend) + tg * blend)
                b = int(b * (1.0 - blend) + tb * blend)
            idx = (y * size + x) * 4
            buf[idx] = r
            buf[idx + 1] = g
            buf[idx + 2] = b
            buf[idx + 3] = int(alpha * 255)
    return buf

chunks = bytearray()
for tag, px in icns_entries:
    png_bytes = encode_png(px, px, render(px))
    chunks.extend(tag)
    chunks.extend(struct.pack(">I", len(png_bytes) + 8))
    chunks.extend(png_bytes)

with open(out_path, "wb") as f:
    f.write(b"icns")
    f.write(struct.pack(">I", len(chunks) + 8))
    f.write(chunks)
PY_ICON
fi

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Emerald</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.emerald.chat</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Emerald</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Emerald connects to local LLM servers (such as minillm) and local MCP servers on your network.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
  echo "==> Signing ${APP_BUNDLE} (ad-hoc, binding Info.plist)..."
  codesign --force --deep --sign - "${APP_BUNDLE}"
fi

echo "==> Built ${APP_BUNDLE}"
