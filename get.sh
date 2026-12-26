#!/bin/bash
# Gets the model server of the released app and the two model files.
set -e
sw_vers
system_profiler SPDisplaysDataType | grep -E "Chipset|Metal" || true
gh release download v0.0.107 -R "$GITHUB_REPOSITORY" -p Suniye.dmg
hdiutil attach -quiet -nobrowse -mountpoint "$PWD/disk" Suniye.dmg
mkdir released model
cp disk/Suniye.app/Contents/Helpers/llama-server released/
hdiutil detach -quiet "$PWD/disk"
curl -sSfL --retry 5 --retry-all-errors -o model/gemma.gguf "$MODEL" &
curl -sSfL --retry 5 --retry-all-errors -o model/drafter.gguf "$DRAFTER"
wait
echo "d075ddeea9b056b6488af98e4c3776604c7c3196f1e55155c88a085027ab6d31  model/gemma.gguf" | shasum -a 256 -c
echo "718d3a44057924d5840c65a0aeedf7929366adeeda92a2006955ccabaf645ef4  model/drafter.gguf" | shasum -a 256 -c
