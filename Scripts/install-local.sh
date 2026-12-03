#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -f "$ROOT_DIR/.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    . "$ROOT_DIR/.env"
    set +a
fi
APP_NAME="PastePlus"
PROCESS_NAME="PastePlus"
LEGACY_PROCESS_NAME="ClipboardTodoMac"
BUILD_FILE="$ROOT_DIR/BUILD_NUMBER"
APP_DIR="$ROOT_DIR/dist/$APP_NAME.app"
APPLICATIONS_APP="/Applications/$APP_NAME.app"
OPEN_AFTER_INSTALL=1

usage() {
    cat <<USAGE
Usage: Scripts/install-local.sh [--no-open]

Build and replace the local /Applications/PastePlus.app installation.
The build number increments once only after a successful replacement.
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-open)
            OPEN_AFTER_INSTALL=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

current_build="$(tr -d '[:space:]' < "$BUILD_FILE")"
if [[ ! "$current_build" =~ ^[0-9]+$ ]]; then
    echo "Invalid build number: $current_build" >&2
    exit 1
fi
# 避免跨 worktree 或还原 BUILD_NUMBER 后重复使用本机已安装过的 Build 号。
base_build="$((10#$current_build))"
if [[ -f "$APPLICATIONS_APP/Contents/Info.plist" ]]; then
    installed_bundle_id="$(plutil -extract CFBundleIdentifier raw "$APPLICATIONS_APP/Contents/Info.plist" 2>/dev/null || true)"
    installed_build="$(plutil -extract CFBundleVersion raw "$APPLICATIONS_APP/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "$installed_bundle_id" == "local.pasteplus" && "$installed_build" =~ ^[0-9]+$ ]] && (( 10#$installed_build > base_build )); then
        echo "Installed $APPLICATIONS_APP build ($installed_build) is ahead of BUILD_NUMBER ($current_build); bumping from $installed_build"
        base_build="$((10#$installed_build))"
    fi
fi
next_build="$((base_build + 1))"

# 先写入候选编号，让 App 包和源码元数据保持一致；失败时恢复原值。
printf '%s\n' "$next_build" > "$BUILD_FILE"
restore_build() {
    local exit_code=$?
    if [[ "$exit_code" -ne 0 ]]; then
        printf '%s\n' "$current_build" > "$BUILD_FILE"
    fi
    exit "$exit_code"
}
trap restore_build EXIT

"$ROOT_DIR/Scripts/build-app.sh"
[[ -d "$APP_DIR" ]] || { echo "Missing $APP_DIR" >&2; exit 1; }

stage_dir="$(mktemp -d "/Applications/.${APP_NAME}-install.XXXXXX")"
candidate="$stage_dir/$APP_NAME.app"
backup="$ROOT_DIR/dist/local-app-backups/$(date +%Y%m%d-%H%M%S)/$APP_NAME.app"
cleanup_stage() {
    rm -rf "$stage_dir"
}
restore_install() {
    local exit_code=$?
    if [[ "$exit_code" -ne 0 ]]; then
        if [[ -d "$backup" ]]; then
            rm -rf "$APPLICATIONS_APP"
            mv "$backup" "$APPLICATIONS_APP"
        fi
        printf '%s\n' "$current_build" > "$BUILD_FILE"
    fi
    cleanup_stage
    exit "$exit_code"
}
trap restore_install EXIT

ditto "$APP_DIR" "$candidate"

for name in "$PROCESS_NAME" "$LEGACY_PROCESS_NAME"; do
    if pgrep -x "$name" >/dev/null; then
        pkill -x "$name" || true
    fi
done
sleep 1

if [[ -d "$APPLICATIONS_APP" ]]; then
    mkdir -p "$(dirname "$backup")"
    mv "$APPLICATIONS_APP" "$backup"
fi
if ! mv "$candidate" "$APPLICATIONS_APP"; then
    if [[ -d "$backup" ]]; then
        mv "$backup" "$APPLICATIONS_APP"
    fi
    exit 1
fi

codesign --verify --deep --strict \
    --test-requirement="=anchor apple generic and certificate leaf[subject.CN] = \"${PASTEPLUS_SIGNING_IDENTITY:?PASTEPLUS_SIGNING_IDENTITY is not set in .env}\"" \
    "$APPLICATIONS_APP"

trap - EXIT
cleanup_stage
if [[ "$OPEN_AFTER_INSTALL" -eq 1 ]]; then
    open "$APPLICATIONS_APP"
fi
echo "Installed $APPLICATIONS_APP (build $next_build)"
