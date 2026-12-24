#!/usr/bin/env bash
# From a Linux Swift container with apps mounted read-only, run bash astra/check-linux.sh.
# No signing, SSH connection, SwiftUI SDK or Keychain access.
set -euo pipefail
cd "$(dirname "$0")/.."
swiftc --version
flags=(-swift-version 5 -enable-bare-slash-regex)
models=ipad/tmls/Model
views=ipad/tmls/Views
bindings=astra/tmls/Generated/mobile_core.swift
swiftc -parse "${flags[@]}" astra/tmls/*.swift "$bindings" "$models"/*.swift \
  "$views"/{HostsView,MarkdownView,StatusMark,StillList,TerminalPane}.swift
swiftc -parse "${flags[@]}" astra/tmlsUITests/*.swift
echo "Parsed app and simulator tests"

# Use actual generated types and C headers. Keychain declarations are for type checking only.
{ echo 'import Foundation'
sed -n '/^struct StoredKey:/,/^}/p' ipad/tmls/Model/KeyStore.swift
echo 'enum KeyStore {
 static func load() throws -> StoredKey? { fatalError() }
 static func save(_ key: StoredKey) throws { fatalError() }
}'
sed -n '/^private enum AstraLayout:/,/^}/p' astra/tmls/AstraWorkspace.swift
sed -n '/^extension SessionModel {/,/^}/p' astra/tmls/AstraHome.swift
sed -n '/^extension SessionState {/,/^}/p' ipad/tmls/Views/StatusMark.swift
sed -n '/^enum MarkdownBlock:/,$p' ipad/tmls/Views/MarkdownView.swift
} | swiftc -whole-module-optimization -typecheck "${flags[@]}" -I astra/MobileCoreFFI \
      "$bindings" "$models"/{AppModel,HostModel,SessionModel}.swift astra/tmls/ReviewSnapshot.swift astra/tmls/Overview.swift -
echo "Checked models, bindings, layout enum, session labels, review logic and Markdown parser"

# The interpreter needs only the value types, without the Rust link symbols.
{
  sed -n '/^public struct Choice:/,/^}/p; /^public struct Dialog:/,/^}/p; /^public enum Asking:/,/^}/p' "$bindings"
  sed '/^extension ReviewSnapshot/,/^}/d' astra/tmls/ReviewSnapshot.swift
  cat astra/checks/ReviewChecks.swift
} | swift -swift-version 5 -

# Exercise the actual queue and touch hold against an in-memory transport.
{
  echo 'import Foundation'
  echo 'import Observation'
  sed -nE '/^public (enum|struct) (Choice|Dialog|Asking|Answer|Answered|ChatItem|ChatKind|CloseReason|HostState|Look|SessionRow|SessionState|Home|HomeItem|HomeBlock|Login|Target):/,/^}/p; /^enum ActError:/,/^}/p' "$bindings"
  cat "$models/SessionModel.swift" astra/tmls/{Overview,ReviewSnapshot}.swift
  sed -n '/^@MainActor @Observable/,/^}/p' "$views/StillList.swift"
  sed -n '/^extension SessionState {/,/^}/p' "$views/StatusMark.swift"
  sed -n '/^extension SessionModel {/,/^}/p' astra/tmls/AstraHome.swift
  cat astra/checks/InteractionChecks.swift
} | swift -swift-version 5 -
