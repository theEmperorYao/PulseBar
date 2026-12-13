#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
APP_PATH="$PROJECT_DIR/dist/PulseBar.app"
BUILD_DEBUG=0
REBUILD=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --debug) BUILD_DEBUG=1; REBUILD=1; shift ;;
    --rebuild) REBUILD=1; shift ;;
    --help|-h)
      echo "Usage: $0 [--rebuild] [--debug] [-- app-arguments...]"
      echo "Build if necessary, then open the local dist/PulseBar.app."
      exit 0
      ;;
    --) shift; break ;;
    *) break ;;
  esac
done

if [ "$REBUILD" -eq 1 ] || [ ! -x "$APP_PATH/Contents/MacOS/PulseBar" ]; then
  if [ "$BUILD_DEBUG" -eq 1 ]; then
    "$SCRIPT_DIR/build-app.sh" --debug
  else
    "$SCRIPT_DIR/build-app.sh"
  fi
fi

if [ "$#" -gt 0 ]; then
  open "$APP_PATH" --args "$@"
else
  open "$APP_PATH"
fi
