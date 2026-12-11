#!/bin/bash
# Embed the speech model (Cohere Transcribe 2 Nano, 8-bit MLX, ~0.56 GB) in an app bundle.
#
#   scripts/embed-model.sh <App.app/Contents/Resources>
#
# Copies into <Resources>/Models/cohere-transcribe-2.0-nano-8bit, which is where CohereModel looks
# first at runtime. Source, in order: $COHERE_MODEL_DIR, the oMLX models folder, ~/models/llm; if none
# has it, downloads mlx-community/cohere-transcribe-2.0-nano-8bit (hf CLI, else curl) into the oMLX
# folder. Uses APFS clones (cp -c), so re-running on every build costs nothing. MUST run before
# codesign: the outer signature seals the model files like any other resource.
set -euo pipefail

RESOURCES="${1:?usage: embed-model.sh <App.app/Contents/Resources>}"
NAME="cohere-transcribe-2.0-nano-8bit"
REPO="mlx-community/$NAME"
FILES=(config.json generation_config.json processor_config.json special_tokens_map.json
       tokenizer.json tokenizer_config.json chat_template.jinja model.safetensors
       model.safetensors.index.json README.md)

loadable() { [ -f "$1/config.json" ] && [ -f "$1/model.safetensors" ] && [ -f "$1/tokenizer.json" ]; }

SRC=""
for candidate in "${COHERE_MODEL_DIR:-}" "$HOME/.omlx/models/$REPO" "$HOME/models/llm/$REPO"; do
    if [ -n "$candidate" ] && loadable "$candidate"; then SRC="$candidate"; break; fi
done
if [ -z "$SRC" ]; then
    SRC="$HOME/.omlx/models/$REPO"
    echo "Speech model not found locally; downloading $REPO to $SRC"
    mkdir -p "$SRC/alignment_tokenizer"
    if command -v hf >/dev/null; then
        hf download "$REPO" --local-dir "$SRC"
    else
        for f in "${FILES[@]}" alignment_tokenizer/tokenizer.json alignment_tokenizer/tokenizer_config.json; do
            curl -fL --retry 3 -o "$SRC/$f" "https://huggingface.co/$REPO/resolve/main/$f"
        done
    fi
fi
loadable "$SRC" || { echo "ERROR: $SRC is not a complete model folder"; exit 1; }

DEST="$RESOURCES/Models/$NAME"
rm -rf "$DEST"
mkdir -p "$DEST"
for f in "${FILES[@]}"; do
    [ -e "$SRC/$f" ] && cp -c "$SRC/$f" "$DEST/$f" 2>/dev/null || { [ -e "$SRC/$f" ] && cp "$SRC/$f" "$DEST/$f"; } || true
done
if [ -d "$SRC/alignment_tokenizer" ]; then
    cp -cR "$SRC/alignment_tokenizer" "$DEST/" 2>/dev/null || cp -R "$SRC/alignment_tokenizer" "$DEST/"
fi
cat > "$DEST/LICENSE.txt" <<'EOF'
Cohere Transcribe 2 Nano (CohereLabs/cohere-transcribe-2.0-nano), 8-bit MLX conversion
(mlx-community/cohere-transcribe-2.0-nano-8bit). Licensed under the Apache License, Version 2.0:
https://www.apache.org/licenses/LICENSE-2.0
EOF
loadable "$DEST" || { echo "ERROR: embedding the speech model failed"; exit 1; }
echo "Embedded speech model from $SRC ($(du -sh "$DEST" | cut -f1))"
