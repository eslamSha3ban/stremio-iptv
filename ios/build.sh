#!/bin/bash
# Builds the web UI and the built-in server. Usage: ios/build.sh web|server
set -euo pipefail
cd "$(dirname "$0")"
STREMIO_REF=e5a556f9b4b08bdcc61583029b44ae2835f7e5dd
case "$1" in
web)
  rm -rf build/stremio-web server/web
  git init -q build/stremio-web
  git -C build/stremio-web fetch -q --depth 1 https://github.com/Stremio/stremio-web.git "$STREMIO_REF"
  git -C build/stremio-web checkout -q FETCH_HEAD
  python3 patch/apply.py build/stremio-web
  cd build/stremio-web
  npx -y pnpm@11.8.0 install --frozen-lockfile
  SERVICE_WORKER_DISABLED=true npx -y pnpm@11.8.0 build
  cp -R build ../../server/web
  rm -rf ../../server/web/screenshots
  find ../../server/web -name '*.map' -delete
  ;;
server)
  cp ../main.go server/main.go
  cd server
  SDK=$(xcrun --sdk iphoneos --show-sdk-path)
  CGO_ENABLED=1 GOOS=ios GOARCH=arm64 CC="$(xcrun --sdk iphoneos -f clang) -arch arm64 -isysroot $SDK -miphoneos-version-min=17.0" \
    go build -trimpath -buildmode=c-archive -o ../build/libmadar.a main.go ios.go
  ;;
esac
