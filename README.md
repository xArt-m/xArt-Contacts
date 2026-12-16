# xArt Contacts

Offline Flutter Android app for creating and removing contacts created by this app.

## Build

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

APK output: `build/app/outputs/flutter-apk/app-release.apk`.

## Notes
- Requires Android READ_CONTACTS and WRITE_CONTACTS permissions.
- Contact creation uses Android Contacts Provider batch operations.
- Each created raw contact carries an app-specific note marker; bulk deletion only targets those marked records.
- No network service or account is used. The support link opens Telegram externally.
