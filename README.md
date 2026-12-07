# Winnow

The fastest way through a camera roll: swipe to keep or delete, file the keepers into albums as you go, and back up
only those. Website: https://winnow.photos · Support: james@winnow.photos (Help & feedback in the app).

This is the phone app (Android, iPhone), free and open source. Winnow for Mac, Windows and Linux is a separate app,
with a free trial at https://winnow.photos.

## What it does
- **Review**: one photo (or burst) at a time, swipe right to keep it in its album, left to delete it; a month at a
  time in the grid, where selecting the keepers deletes the gaps between them. Undo steps back through everything.
- **Albums**: suggested by date ("2026-07 Hawaii"), with a catch-all per year or month; albums already in your
  services show up to file into. Browse the whole library album by album, move photos or whole albums.
- **Find and tidy**: duplicates and near-duplicates; filter with rules (description, keyword, date, rating, color
  label, type, resolution and more); optional ratings, color labels, keywords and descriptions.
- **Sync only the keepers** to [Immich](https://immich.app), Google Photos (Android), PhotoPrism, Synology Photos,
  Nextcloud/WebDAV, SFTP, S3-compatible storage, Backblaze B2, Dropbox and OneDrive, into the same albums
  everywhere; phone album folders on Android and real albums in Apple Photos on iPhone. Free up space once every
  backup has a photo.
- **Private**: no account, no ads, no analytics; photos go only to the services you set up
  ([privacy policy](PRIVACY.md)).

## Install
- **Android**: Google Play (coming soon), or with
  [Obtainium](https://github.com/ImranR98/Obtainium): Add app -> `https://github.com/jamespatedev/winnow`. Android 11+.
- **iPhone**: early; the release's unsigned `.ipa` sideloads with AltStore or Sideloadly.

## Build
Flutter 3.50 (Material widgets from the `material_ui` package). `lib/state.dart` holds the app state and logic, `lib/media.dart` the photo library (photo_manager),
`lib/db.dart` local SQLite, one file per integration (`immich.dart`, `gphotos.dart`, `webdav.dart`…), `lib/ui/` the
screens; native code (Android media management, Apple Photos albums) in `packages/winnow_native`.

```
flutter pub get
flutter test
flutter run
```

Debug builds install as "Winnow dev" (`photos.winnow.dev`) next to the release app. Google Photos sign-in needs your
own OAuth client for that package; OneDrive and Dropbox need app ids (`--dart-define ONEDRIVE_CLIENT_ID=…`,
`DROPBOX_APP_KEY=…`).

## Contributing
Issues are welcome; pull requests aren't accepted. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License
[GNU AGPL-3.0](LICENSE): free to use, change and share; any copy or modified version you distribute or run as a
service must stay AGPL with its source available. Copyright © 2025–2026 James Pate. The name "Winnow" and the logo
aren't covered by the license: forks need their own name and icon.
