# xArt Contacts 3.0.1

Offline Android contact utility.

## Build
GitHub Actions workflow: `.github/workflows/android.yml`.
The workflow pins Flutter 3.29.3 to remain compatible with the project's existing
Android Gradle Plugin 8.7.3 setup.

## Android compatibility retained
- `minSdk = 23`
- `targetSdk = 35` (Android 15)
- Android Gradle Plugin `8.7.3`
- Kotlin Gradle plugin `2.1.0`
- Java 17

These Android compatibility versions are intentionally unchanged.

## Release signing
The workflow creates an installable CI-signed APK when no signing secrets are configured.
For stable updates over an already-installed signed build, configure the same persistent
keystore as GitHub Actions secrets:
`XART_KEYSTORE_BASE64`, `XART_KEYSTORE_PASSWORD`, `XART_KEY_ALIAS`, `XART_KEY_PASSWORD`.
A newly generated CI fallback key is not stable between workflow runs and cannot update
an APK signed by a different key.

## Contact handling
- Sequential contact generation, maximum 500 per operation.
- Existing phone numbers are checked and skipped.
- Progress, created, duplicate, failed, and remaining counts are reported separately.
- Cancellation is checked between batches.
- Deletion targets only raw contacts carrying the app's `xArtContacts:` marker.

Use only phone numbers you own or are authorized to save.
