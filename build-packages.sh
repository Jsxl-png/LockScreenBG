#!/bin/sh
# Build only rootless/roothide; install the appropriate Theos trees first.
# Usage:
#   THEOS=/path/to/theos ./build-packages.sh rootless
#   THEOS=/path/to/roothide-theos ./build-packages.sh roothide
#   THEOS_ROOTLESS=/path/to/theos THEOS_ROOTHIDE=/path/to/roothide-theos \
#     ./build-packages.sh
# A scheme-specific variable takes precedence over THEOS. No arguments builds
# rootless, then roothide. Each tree must provide the requested scheme and SDK 16.5.
set -eu

usage() {
    printf '%s\n' \
        'Usage: build-packages.sh [rootless|roothide ...]' \
        'No arguments: build rootless, then roothide.' \
        'Set THEOS, or use THEOS_ROOTLESS and THEOS_ROOTHIDE for separate trees.'
}

if [ "$#" -eq 1 ] && { [ "$1" = '--help' ] || [ "$1" = '-h' ]; }; then
    usage
    exit 0
fi
if [ "$#" -eq 0 ]; then
    set -- rootless roothide
fi
for scheme do
    case "$scheme" in
        rootless|roothide) ;;
        *)
            printf 'Unsupported package scheme: %s\n' "$scheme" >&2
            usage >&2
            exit 2
            ;;
    esac
done

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
cd "$project_dir"

select_theos() {
    case "$1" in
        rootless) selected_theos=${THEOS_ROOTLESS:-${THEOS:-}} ;;
        roothide) selected_theos=${THEOS_ROOTHIDE:-${THEOS:-}} ;;
    esac
    if [ -z "$selected_theos" ]; then
        printf 'No Theos configured for %s; set THEOS or the matching THEOS_ROOTLESS/THEOS_ROOTHIDE.\n' "$1" >&2
        exit 2
    fi
    if [ ! -f "$selected_theos/makefiles/common.mk" ]; then
        printf 'Invalid Theos directory for %s: %s\n' "$1" "$selected_theos" >&2
        exit 2
    fi
    if [ ! -d "$selected_theos/vendor/mod/$1" ] && [ ! -d "$selected_theos/mod/$1" ]; then
        printf 'Theos at %s does not support %s; use the matching Theos fork (no scheme fallback).\n' "$selected_theos" "$1" >&2
        exit 2
    fi
    if [ ! -f "$selected_theos/sdks/iPhoneOS16.5.sdk/SDKSettings.plist" ]; then
        printf 'SDK 16.5 missing from %s/sdks; run its bin/install-sdk iPhoneOS16.5 first.\n' "$selected_theos" >&2
        exit 2
    fi
}

# Validate all paths before starting; do not auto-install or switch Theos forks.
for scheme do
    select_theos "$scheme"
done
for scheme do
    select_theos "$scheme"
    printf '\n==> Building %s with THEOS=%s\n' "$scheme" "$selected_theos"
    # Separate invocations prevent clean/package races even with MAKEFLAGS=-j.
    # Pin SDK 16.5 and minimum iOS/iPadOS 15.0 for every subproject.
    THEOS="$selected_theos" make clean FINALPACKAGE=1 \
        THEOS_PACKAGE_SCHEME="$scheme" TARGET=iphone:clang:16.5:15.0
    THEOS="$selected_theos" make package FINALPACKAGE=1 \
        THEOS_PACKAGE_SCHEME="$scheme" TARGET=iphone:clang:16.5:15.0
done
printf '\nPackages are in %s/packages/\n' "$project_dir"
