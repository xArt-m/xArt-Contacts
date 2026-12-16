# xArt Contacts 2.0.1

Offline Android contact creation utility.

## Build
GitHub Actions workflow: `.github/workflows/android.yml`

## Performance design
- One Flutter-to-native request for the entire generation job.
- Contact names and sequential numbers are generated in Kotlin.
- Android Contacts Provider writes 100 contacts per `applyBatch` transaction.
- 100 is a conservative starting batch size (400 provider operations); it is not a claimed hardware maximum.
- The app reports committed contacts and elapsed time after completion.

## Safety
Every created raw contact receives a private marker note `xArtContacts:<batchId>`.
Bulk deletion queries this marker and deletes only matching raw-contact records.
Test deletion on a small sample before relying on it; Android account/contact aggregation behavior can vary by device and contacts provider.

## Package
`com.xart.contacts`
