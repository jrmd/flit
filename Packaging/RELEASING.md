# Releasing Flit

Flit uses **Sparkle 2** and the **`flit-releases`** Cloudflare R2 bucket, served at `https://updates.flit.bonusobjective.com`.

- Public appcast: `https://updates.flit.bonusobjective.com/appcast.xml`
- Versioned archive (immutable, 1y cache): `https://updates.flit.bonusobjective.com/Flit-<version>-<build>.zip`
- Rolling latest archive (`no-cache`): `https://updates.flit.bonusobjective.com/Flit-latest.zip`

## Release Checklist

1. Be on `main`.
2. Bump `CFBundleShortVersionString` (e.g. `0.2.0`) and increment numeric `CFBundleVersion` in `project/Info.plist`.
3. Run `Packaging/release.sh` to test, archive with XcodeGen + Xcode, sign Sparkle helpers + app, notarize, staple, zip, and generate the signed `appcast.xml` under `build/releases/<version>-<build>/feed`.
4. Inspect `feed/appcast.xml` and verify the unzipped `Flit.app` passes `codesign --verify --deep --strict`.
5. Run `Packaging/release.sh --publish` to upload the versioned archive, `Flit-latest.zip`, and `appcast.xml` to R2.
6. Update `FLIT_VERSION` and `FLIT_DOWNLOAD_URL` in `flit-site/src/data/flit-content.ts` and run `npm run deploy` in `flit-site`.

## Signing & Credentials

- **Sparkle EdDSA key**: Stored in the macOS login Keychain under account `flit`. Back it up offline using `generate_keys --account flit -x <secure-path>` from `build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin`, then delete the local export. Never commit the private key.
- **Developer ID & Notary**: Uses `Developer ID Application: Jerome Duncan (DQG6RVCCWV)` and the `notarytool` keychain profile `murmur` (override via `DEVELOPER_ID`, `DEVELOPMENT_TEAM`, `NOTARY_PROFILE`, `SPARKLE_ACCOUNT`, `R2_BUCKET`, or `RELEASE_BASE_URL`).
- **Cloudflare R2**: Requires `wrangler` authenticated to the account owning `flit-releases`.
