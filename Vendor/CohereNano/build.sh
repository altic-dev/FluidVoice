#!/bin/sh
# Builds nanoattention's Cohere library into this folder. Needs Zig 0.17 or newer.
# Without it, FluidVoice builds as before and leaves the nanoattention engine out.
# Usage: Vendor/CohereNano/build.sh /path/to/nanoattention-checkout
set -eu
source_dir="${1:?path to a nanoattention checkout}"
destination="$(cd "$(dirname "$0")" && pwd)"
library="$source_dir/zig-out/lib/libcohere.a"
rm -f "$library" "$destination/libcohere.a" "$destination/module.modulemap"
# The app's oldest macOS, not this Mac's. Some unrelated targets in that repository need extra Python
# packages and fail, so check for the library itself.
(cd "$source_dir" && { "${ZIG:-zig}" build -Doptimize=ReleaseFast -Dtarget=aarch64-macos.15.0 || true; })
test -f "$library"
cp "$library" "$source_dir/include/cohere_asr.h" "$destination/"
cp "$source_dir/LICENSE" "$destination/LICENSE"
git -C "$source_dir" rev-parse HEAD > "$destination/REVISION"
cat > "$destination/module.modulemap" <<MAP
module CCohereNano {
    header "cohere_asr.h"
    link "cohere"
    link framework "Accelerate"
    link framework "CoreGraphics"
    link framework "Foundation"
    link framework "ImageIO"
    link framework "Metal"
    export *
}
MAP
