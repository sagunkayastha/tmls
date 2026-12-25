#!/bin/bash
# Writes the Swift bindings of Astra’s core. Run it after a change to the crate's public
# functions and types; the workflow checks that the result is committed. Any system with Rust.
set -euo pipefail
cd "$(dirname "$0")/../.."
target=${CARGO_TARGET_DIR:-target}
cargo build --target-dir "$target" --manifest-path apps/astra/core/Cargo.toml --locked -p mobile-core
lib=$target/debug/libmobile_core.so
[ -e "$lib" ] || lib=$target/debug/libmobile_core.dylib
out="$target/swift-bindings"
cargo run --target-dir "$target" --manifest-path apps/astra/core/Cargo.toml --locked -q -p mobile-core --features bindgen --bin uniffi-bindgen -- generate "$lib" --language swift --no-format --out-dir "$out"
# UniFFI omits the last newline. Print each line with one terminator on both Linux and macOS.
awk '{ sub(/[[:blank:]]+$/, ""); print }' "$out/mobile_core.swift" > apps/astra/tmls/Generated/mobile_core.swift
sed 's/[[:blank:]]*$//' "$out/mobile_coreFFI.h" | sed '${/^$/d;}' > apps/astra/MobileCoreFFI/mobile_coreFFI.h
cp "$out/mobile_coreFFI.modulemap" apps/astra/MobileCoreFFI/module.modulemap
