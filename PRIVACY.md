# Winnow privacy policy

_Last updated December 1, 2026 · applies to the Winnow app on Android, iPhone, Mac, Windows and Linux_

Winnow is a photo-culling app made by James Pate. Winnow has no accounts and no server of its own that your data goes to, and it doesn’t collect, sell or share any of your data with its developer or anyone else. There are no analytics, ads, trackers or crash reporting. Everything below happens on your device, or between your device and services you choose to connect.

## What Winnow accesses, and why

- **Photos and videos** in your library (or the folders you pick), with their file names, dates, sizes and albums: to show them to you for review, file them into albums, and move the ones you delete to the system trash.
- **Location in a photo’s metadata** (where it was taken): read to show in photo info. It stays inside the photo file; Winnow doesn’t use it for anything else.
- **What you add**: your keep/delete decisions, album names, descriptions, and (if you turn them on) ratings, color labels and keywords.
- **Sign-ins and keys** for the services you connect (server address, user name, password or API key, or a sign-in token).

All of this is stored only on your device, in Winnow’s private app storage.

## Who your data goes to

Only to the services you set up yourself, when you ask Winnow to sync, straight from your device over an encrypted connection (HTTPS or SFTP):

- **Photo services and storage you connect**: Immich, Google Photos, PhotoPrism, Synology Photos, Nextcloud/WebDAV, SFTP servers, S3-compatible storage, Backblaze B2, Dropbox and OneDrive, and Apple Photos on your device. They receive the photos and videos you keep (with the metadata inside the files, including location), their album names, and, where that service supports them, your descriptions, ratings, keywords and labels. Each service’s own privacy policy applies to what it holds.
- **Sign-in providers** (Google, Microsoft, Dropbox): when you connect one of those services, you sign in with that company, and Winnow keeps the token it gives back on your device.

Nothing goes anywhere until you connect a service. Photos you delete are never uploaded.

## Google user data

When you connect Google Photos, Winnow asks Google for your account’s email address (to show which account is connected) and access only to what Winnow itself adds to Google Photos: it creates albums, uploads the photos you keep into them, updates their descriptions, and lists what it created, all from your device. It can’t see the rest of your Google Photos library. That data isn’t transferred to the developer or anyone else, used for advertising, or read by people. Winnow’s use and transfer of information received from Google APIs adheres to the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy), including the Limited Use requirements.

## Other connections

- **Update check (Mac, Windows, Linux only)**: the desktop app asks winnow.photos, and if that fails GitHub, whether there’s a newer version. It sends nothing about you or your photos; like any web request, your IP address reaches the server, which keeps only standard short-lived web logs. Phones update through their app store or Obtainium and don’t make this check.
- **Buying Winnow Desktop**: payment is handled by Stripe, the seller of record, under its [privacy policy](https://stripe.com/privacy); it receives your name, email, payment details and country. The page that shows your license key (on winnow.photos, run by Cloudflare) reads your name, email and purchase date from Stripe to put them in the key, and stores nothing; the key is also emailed to you through Resend, which delivers the message. The key is saved only on your computer, and the app checks it there, without contacting anyone.
- **Supporter purchase (Android)**: an optional thank-you purchase is handled entirely by Google Play; Winnow only learns whether you bought it.
- **Reporting a problem or emailing support** opens GitHub or your email app with a message you can edit; nothing is sent unless you send it.

## Keeping and deleting your data

- Winnow’s data stays on your device until you delete it: uninstalling the app (or clearing its data) removes all of it.
- Removing a service in Settings deletes its sign-in from your device. Photos already uploaded stay on that service; delete them there.
- Settings → export saves everything Winnow stores to a file you keep, including service sign-ins and keys, so keep that file private.

## Children

Winnow isn’t directed at children and doesn’t knowingly collect anyone’s data.

## Changes

If this policy changes, the new version is posted here with a new date.

## Contact

Questions about privacy or anything else: [james@winnow.photos](mailto:james@winnow.photos), or an issue at [github.com/jamespatedev/winnow/issues](https://github.com/jamespatedev/winnow/issues).

Also at https://winnow.photos/privacy
