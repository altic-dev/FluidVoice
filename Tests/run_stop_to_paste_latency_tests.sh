#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
task_developer_dir="${DEVELOPER_DIR:-$(xcode-select -p)}"
test -d "$task_developer_dir/Platforms/MacOSX.platform"
export DEVELOPER_DIR="$task_developer_dir"
task_test_dir=$(mktemp -d /tmp/fluidvoice-stop-to-paste-tests.XXXXXX)
trap 'rm -rf "$task_test_dir"' EXIT
xcrun swiftc -O -parse-as-library \
    Sources/Fluid/Services/CATransactionCompletion.swift \
    Sources/Fluid/Services/DictationAIStreamPreviewBuffer.swift \
    Sources/Fluid/Services/CohereV2SpeechModelCatalog.swift \
    Tests/StopToPasteLatencyOptTests.swift \
    -o "$task_test_dir/tests"
"$task_test_dir/tests"
