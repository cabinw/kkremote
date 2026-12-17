#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

bash scripts/build-virtual-mic.sh debug

mkdir -p .build
clang -arch arm64 -std=c11 -g -O0 -Wall -Wextra -Werror \
  -framework CoreFoundation \
  -framework CoreAudio \
  Tests/VirtualMicrophoneTests.c \
  -o .build/virtual-mic-tests

.build/virtual-mic-tests
