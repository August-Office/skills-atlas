# Sparkle update key

`public-ed-key.txt` holds the **public** EdDSA key that every update must be signed with. It is not
secret and belongs in git. `scripts/build-app.sh` copies it into `SUPublicEDKey` in `Info.plist`.

The file is empty until the owner generates a key pair. Until then, builds have updates switched
off: the **Check for Updates…** command stays disabled and Atlas never contacts the feed. The release
workflow refuses to build a release without a key.

Generate the key pair once, on a trusted Mac:

```sh
swift package resolve
.build/artifacts/sparkle/Sparkle/bin/generate_keys            # stores the private key in your login keychain
.build/artifacts/sparkle/Sparkle/bin/generate_keys -p > packaging/sparkle/public-ed-key.txt
.build/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private-key.txt   # export for CI
```

Store the exported private key as the `SPARKLE_ED_PRIVATE_KEY` secret in the `release` environment, then delete
`sparkle-private-key.txt`. Never commit it. Losing the private key means existing installs can't
verify new updates, so keep a backup in a password manager. See [docs/RELEASING.md](../../docs/RELEASING.md).
