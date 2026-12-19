# Publish DuckSort People models v1

Oliver, publish these two assets once, before distributing the build that offers **Download YuNet 1280 + AuraFace**. The app pins both archive hashes and sizes. Use the supplied files unchanged. Recompiling or recompressing may produce different bytes.

Use a GitHub account with release access to `Duckwithkeys/DuckSort`. In Terminal, change to the folder containing this README and both archives. Run the checks below. Both lines must say **OK**.

```sh
shasum -a 256 -c <<'SHA256'
df45e4b392f1c15b747c053a422f3bd34b0dd39046735a1db2cf08f13c130c25  YuNet1280.tar.zst
c90186c4dbf7cdce61d3a3f6139571e16679cc6de5f1e665537562e7615ec8fc  AuraFace.tar.zst
SHA256
```

## Publish without changing the latest app release

DuckSort's updater checks GitHub's latest release for the app DMG. Keep `--latest=false`. The command creates a separate model tag on the default branch. Upload only the two listed model archives. Keep private face example exports off GitHub.

```sh
repo=Duckwithkeys/DuckSort
before=$(gh api "repos/$repo/releases/latest" --jq .tag_name)
echo "Current app release is $before"
gh release create people-models-v1 \
  --repo "$repo" --latest=false \
  --title "DuckSort People models v1" \
  --notes "Optional compiled YuNet 1280 and AuraFace models for local recognition. Each archive includes its license and conversion notice. Install from the People window in DuckSort." \
  YuNet1280.tar.zst AuraFace.tar.zst
```

## Verify

Run in the same shell. The latest app tag should be unchanged. Both archive hashes must match the values above.

```sh
after=$(gh api "repos/$repo/releases/latest" --jq .tag_name)
echo "App release before $before and after $after"
test -n "$before" && test "$before" = "$after"
gh release view people-models-v1 --repo "$repo" --json assets --jq '.assets[] | [.name, .size] | @tsv'
base=https://github.com/Duckwithkeys/DuckSort/releases/download/people-models-v1
curl -fsSL "$base/YuNet1280.tar.zst" | shasum -a 256
curl -fsSL "$base/AuraFace.tar.zst" | shasum -a 256
```

Open People on a Mac without a configured model folder. Download both models and scan a photo. Quit, disconnect from the network, and reopen the shoot to check offline use. Existing manual installs can keep using their current folders.

For future changes, use a new tag and update the app's pinned catalog and release URL. Never replace an archive in a published model release.
