#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked --offline -- -D warnings
cargo test --workspace --all-targets --locked --offline
if [ "$(head -c 4 Sources/TypingAssistantCore/Resources/layout-english.lm)" = TALM ] && \
   [ "$(head -c 4 Sources/TypingAssistantCore/Resources/layout-thai.lm)" = TALM ]; then
  cargo test --test core shipped_model_parity --locked --offline -- --ignored
elif [ "${TA_REQUIRE_MODELS:-0}" = 1 ]; then
  echo 'error: the layout models are missing or damaged; restore Sources/TypingAssistantCore/Resources/*.lm from Git' >&2
  exit 1
fi
sh scripts/build-rust.sh
case "$(uname -s)" in
  Darwin) native_libraries='-lSystem -lc -lm' ;;
  Linux) native_libraries='-ldl -lpthread -lm' ;;
  *) echo 'error: C ABI smoke supports macOS and Linux' >&2; exit 1 ;;
esac
# This compiles the real C header against the exported Rust symbols, including struct returns.
cc -std=c11 -Wall -Wextra -Werror -I Sources/CTypingAssistantRust/include \
  rust/tests/abi-smoke.c .build/rust/lib/libtyping_assistant_core.a \
  $native_libraries -o .build/rust/abi-smoke
.build/rust/abi-smoke Sources/TypingAssistantCore/Resources/LayoutEngine/engine.bin
