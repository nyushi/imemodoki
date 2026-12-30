#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
checkout=.build/checkouts
dict="$checkout/AzooKeyKanaKanjiConverter/Sources/KanaKanjiConverterModuleWithDefaultDictionary"
for f in "$checkout"/{AzooKeyKanaKanjiConverter,Jinja,swift-tokenizers}/LICENSE \
    "$checkout"/{swift-algorithms,swift-collections,swift-numerics}/LICENSE.txt \
    "$dict/azooKey_dictionary_storage/LICENSE" ThirdParty/{EmojiSources.md,Mozc.txt,Unicode.txt}; do
    test -s "$f"
    printf '\n===== %s =====\n\n' "${f#"$checkout/"}"
    cat "$f"
done
