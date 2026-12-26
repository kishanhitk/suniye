#!/bin/bash
# Gets the model server of the released app and the model files of Magic Format and of the speech model.
set -e
sw_vers
system_profiler SPDisplaysDataType | grep -E "Chipset|Metal" || true
gh release download v0.0.107 -R "$GITHUB_REPOSITORY" -p Suniye.dmg
hdiutil attach -quiet -nobrowse -mountpoint "$PWD/disk" Suniye.dmg
mkdir -p released model
cp disk/Suniye.app/Contents/Helpers/llama-server released/
hdiutil detach -quiet "$PWD/disk"
get() { curl -sSfL --retry 5 --retry-all-errors -o "model/$1" "https://huggingface.co/$2"; echo "$3  model/$1" | shasum -a 256 -c; }
get gemma.gguf dahus/gemma-4-e2b-it-Q4_K_M-GGUF/resolve/4f3551c3ccd2cb0c06bd09ac57ad0539392a0d5c/gemma-4-e2b-Q4_K_M.gguf d075ddeea9b056b6488af98e4c3776604c7c3196f1e55155c88a085027ab6d31 & first=$!
get drafter.gguf ggml-org/gemma-4-E2B-it-GGUF/resolve/2a8538c2e2d4687953a86c422c7c623cfd022880/mtp-gemma-4-E2B-it-Q4_0.gguf 718d3a44057924d5840c65a0aeedf7929366adeeda92a2006955ccabaf645ef4 & second=$!
get qwen.gguf ggml-org/Qwen3-ASR-1.7B-GGUF/resolve/36a678687ba7d07a74ca70ccb0e36902e005fb80/Qwen3-ASR-1.7B-Q8_0.gguf 58e22d0532d4eacaf034cfac17a6fed159f37c41390c710186783be439d1fc57 & third=$!
get qwen-audio.gguf ggml-org/Qwen3-ASR-1.7B-GGUF/resolve/36a678687ba7d07a74ca70ccb0e36902e005fb80/mmproj-Qwen3-ASR-1.7B-Q8_0.gguf 46c1d533af3f354ceb37ce855dbceff7da7fa7cf1e6a523df3b13440bd164c0d & fourth=$!
wait $first && wait $second && wait $third && wait $fourth
