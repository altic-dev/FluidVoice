#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
task_developer_dir="${DEVELOPER_DIR:-$(xcode-select -p)}"
test -d "$task_developer_dir/Platforms/MacOSX.platform"
export DEVELOPER_DIR="$task_developer_dir"
task_test_dir=$(mktemp -d /tmp/fluidvoice-e2e-paste-tests.XXXXXX)
trap 'rm -rf "$task_test_dir"' EXIT
xcrun swiftc -O -parse-as-library \
    Sources/Fluid/Services/PasteDeliveryCoordinator.swift \
    Sources/Fluid/Services/PasteVerifier.swift \
    Sources/Fluid/Services/DictationTargetPolicy.swift \
    Tests/Support/ClipboardBackupStandaloneSupport.swift \
    Tests/EndToEndPastePipelineTests.swift \
    -o "$task_test_dir/tests"
"$task_test_dir/tests"
