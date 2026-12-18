#!/usr/bin/env bash
set -euo pipefail

model="${1:?usage: whisper-install.sh <ggml model file, e.g. ggml-small.bin>}"
version="v1.9.6"
prefix="/opt/whisper.cpp"
src="$prefix/src-$version"

[[ "$(id -u)" == "0" ]] || { echo "run as root" >&2; exit 1; }
command -v cmake >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cmake >/dev/null

if [[ ! -x "$prefix/bin/whisper-cli" ]] || [[ "$(cat "$prefix/VERSION" 2>/dev/null)" != "$version" ]]; then
    rm -rf "$src"
    git clone --quiet --depth 1 --branch "$version" https://github.com/ggml-org/whisper.cpp "$src"
    nice -n 19 cmake -S "$src" -B "$src/build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_TESTS=OFF >/dev/null
    nice -n 19 cmake --build "$src/build" --target whisper-cli -j "$(nproc)" >/dev/null
    install -D -m 0755 "$src/build/bin/whisper-cli" "$prefix/bin/whisper-cli"
    printf '%s\n' "$version" > "$prefix/VERSION"
    rm -rf "$src"
fi

if [[ ! -s "$prefix/models/$model" ]]; then
    mkdir -p "$prefix/models"
    curl -fsSL -o "$prefix/models/$model.part" "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$model"
    mv "$prefix/models/$model.part" "$prefix/models/$model"
fi
chmod -R a+rX "$prefix"
"$prefix/bin/whisper-cli" --help >/dev/null 2>&1
printf 'whisper-cli %s, model %s\n' "$version" "$model"
