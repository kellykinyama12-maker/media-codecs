#!/bin/bash
# Probe the WSL toolchain for Android codec cross-compilation.
echo "=== tools ==="
for t in make gcc clang nasm cmake unzip curl wget python3; do
  if command -v "$t" >/dev/null 2>&1; then
    echo "$t: $(command -v "$t")"
  else
    echo "$t: MISSING"
  fi
done
echo "=== sudo (non-interactive) ==="
if sudo -n true 2>/dev/null; then
  echo "sudo: passwordless OK"
else
  echo "sudo: needs password"
fi
echo "=== ndk ==="
ls -d "$HOME"/android-ndk-* /opt/android-ndk-* 2>/dev/null || echo "no ndk"
echo "=== disk (home) ==="
df -h "$HOME" | tail -1
