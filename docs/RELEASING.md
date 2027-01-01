# nyushi/imemodoki の公開手順

Apple Silicon、Xcode、Git、GitHub CLI、Python 3.9 以降、Ruby、Homebrew を使用します。両リポジトリへの書き込み権限が必要です。

## リリース署名

本人が選択した有効な Apple Development または Developer ID Application 証明書の40桁のフィンガープリントを `.local/signing-identity` に保存してから実行します。このファイルは Git 管理外で、秘密鍵はキーチェーンから持ち出しません。複数の証明書が存在する場合も自動選択せず、設定した証明書だけを使います。

公開用ビルドと公開スクリプトの両方で証明書を検査し、再展開した ZIP の署名と選択した証明書の一致も確認します。欠落・不一致・無効な証明書・アドホック署名の場合は停止します。署名後の公開 ZIP には証明書の公開情報（署名者情報）が含まれます。コード署名は公証とは別で、この手順は公証を行いません。

## 公開手順

1. Info.plist の CFBundleShortVersionString と CFBundleVersion、docs/releases/vX.Y.Z.md を更新します。MCP のバージョンは Info.plist から取得します。
2. 変更をコミットして main に push します。作業ツリーがクリーンなことを確認し、`git tag vX.Y.Z` と `git push origin vX.Y.Z` で対象コミットにタグを付けます。
3. `./scripts/prepare-release.sh` で生成した ZIP と Cask を確認します。
4. `./scripts/publish-release.sh vX.Y.Z` は GitHub Release を公開し、再取得した ZIP と手元の ZIP が一致した後に nyushi/homebrew-tap の Casks/imemodoki.rb を更新します。公開後に tap の更新だけ失敗した場合、公開済みの ZIP を再ビルドせず、SHA-256 を確認して同じ Cask のみを反映します。
5. `brew update` 後に `brew info --cask nyushi/tap/imemodoki` と `brew fetch --cask nyushi/tap/imemodoki` でバージョンと配布ファイルを検証します。

Cask の sandbox 内ではロックファイルへの書き込みを許可しても Launch Services を利用できません。`postflight_steps` に `--setup` を追加しないでください。更新と再登録をまとめるコマンドは nyushi/homebrew-tap の `cmd/brew-imemodoki-update` にあります。リリース時は Cask のみを差し替え、コマンドも引き続き動作することを確認してください。
