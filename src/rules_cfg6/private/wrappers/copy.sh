#!/usr/bin/env bash
# copy.sh <src_dir> <dst_dir>: copies the contents of src_dir into dst_dir.
# Failures are ignored; missing declared outputs are reported by Bazel.
cp -TR "$1/" "$2" || true
