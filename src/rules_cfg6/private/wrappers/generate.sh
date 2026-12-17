#!/usr/bin/env bash
# Runs DaVinci Configurator generation on a writable copy of the project.
#
# Fixed parameters are passed via environment:
#   CFG6_DVCFG_EXE     path to the dvcfg cli executable
#   CFG6_PROJECT_DIR   project root directory
#   CFG6_BSW_PKG_DIR   bsw package root directory
#   CFG6_COMMAND       dvcfg command (e.g. "project generate")
#   CFG6_OUTPUT_DIR    output directory
# All positional arguments are forwarded to dvcfg.
set -eo pipefail

dvcfg_exe="$(realpath "$CFG6_DVCFG_EXE")"
project_dir="$CFG6_PROJECT_DIR"
bsw_pkg_dir="$CFG6_BSW_PKG_DIR"
command="$CFG6_COMMAND"
output_dir="$CFG6_OUTPUT_DIR"

tmp_dir=$(mktemp -d || mktemp -d -t bazel-tmp)
# Copy project and sip to writable location in tmp_dir
tmp_project_dir="$tmp_dir/project/deep/ly/nest/ed"
mkdir -p "$tmp_project_dir"
cp -LRTf "$project_dir/" "$tmp_project_dir"
chmod -R +w "$tmp_project_dir"

tmp_bsw_pkg_dir="$tmp_dir/sip"
cp -LRTf "$bsw_pkg_dir/" "$tmp_bsw_pkg_dir"

if [[ -n "$DVCFG_CACHE_CONFIG_LOCATION" ]]; then
    # copy to tmp location as cfg6 is not able to dereference symlinks
    cp -LRTf "$DVCFG_CACHE_CONFIG_LOCATION" "$tmp_dir/cache"
    export DVCFG_CACHE_CONFIG_LOCATION="$tmp_dir/cache"
fi

# Create fake home/appdata directory
fakehome="$tmp_dir/fakehome"
mkdir "$fakehome"
export USER=nobody
export HOME="$fakehome"
export LOCALAPPDATA="$fakehome"
export APPDATA="$fakehome"
export DVCFG_JVM_ARGS="-Duser.home=$fakehome $EXTRA_JVM_ARGS"
export JAVA_OPTS="-Duser.home=$fakehome $EXTRA_JVM_ARGS"

trap '"$dvcfg_exe" stop -p "$tmp_project_dir" --force; rm -rf "$tmp_dir" || true' EXIT
# shellcheck disable=SC2086 # command is intentionally word-split
"$dvcfg_exe" $command -p "$tmp_project_dir" -b "$tmp_bsw_pkg_dir" -o "$output_dir" --no-save "$@"

# Redact generation date
find "$output_dir" -type f \( -name "*.c" -o -name "*.h" -o -name "*.lsl" \) -exec \
    sed -i -e "s/*\s*Generation Time:.*/*   Generation Time: REDACTED/" -e "s/**  DATE, TIME\s*:.*/**  DATE, TIME: REDACTED/" {} \;
