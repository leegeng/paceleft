# Build

[한국어](ko/build.md)

You need macOS 14 or later and Xcode. PaceLeft is developed with Xcode 27.1; older versions haven't been tried. There are no third-party dependencies.

## Mac app without iCloud

```bash
mac/PaceLeftCollector/scripts/build-app.sh
```

The result, `mac/PaceLeftCollector/build/PaceLeft.app`, is signed for use on this Mac only. To give the app to other people, see [A download for other people](#a-download-for-other-people).

## Mac and iPhone apps with iCloud

You need a paid Apple Developer membership, and the same Apple Account signed in to iCloud on both devices.

1. Copy the example settings. The copy is ignored by git.

   ```bash
   cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
   ```

2. Edit `ios/Config/Local.xcconfig`:
   - your Team ID
   - a bundle id, App Group and iCloud container name of your own
   - remove `//` from the four lines at the end. Set them together: with a container name but no entitlement, the app can crash when it opens iCloud.

3. Open `mac/PaceLeftMac.xcodeproj` and run the `PaceLeft` scheme. Then open `ios/PaceLeft.xcodeproj` and run its `PaceLeft` scheme on your iPhone. Xcode registers the bundle ids, App Group and iCloud container with your team. **An iCloud container can't be deleted once created.**

4. Put the Mac app in `/Applications`, turn on **Send to iPhone** for an account, and turn that account on in the iPhone app's Settings.

A new container can take around 10 minutes to work. Until then you may see iCloud errors.

Builds you run from Xcode use CloudKit's development environment, and distributed builds use production. The two don't share data, so the Mac and iPhone must use the same one.

## iPhone app without iCloud

It builds and runs, but has no values of yours to show. Tap **See a sample** on the empty screen for a look at it.

## A download for other people

`release-app.sh` makes a `PaceLeft.zip` that opens on any Mac with macOS 14 or later. It signs the app and its helper with Developer ID, switches iCloud to production, has Apple notarize the app, and checks the result. It doesn't publish anything.

**Once, before the first release**

1. Finish the iCloud setup above.
2. Create a Developer ID Application certificate. Only the Account Holder of the team can: in Xcode, open Settings → Apple Accounts, select the team, then Manage Certificates → **+** → Developer ID Application. Keep a backup of the certificate with its private key. Anyone who downloads the app can see the team's name and Team ID in its signature.
3. Store credentials for the notary service in your keychain. The command asks for your Apple Account, an [app-specific password](https://support.apple.com/102654) and the Team ID:

   ```bash
   xcrun notarytool store-credentials paceleft-notary
   ```

4. Deploy the CloudKit schema. Production doesn't create record types on its own, so without this step sending to the iPhone fails.
   - Send one account to iPhone with a build run from Xcode, so the development schema exists.
   - In the [CloudKit console](https://icloud.developer.apple.com), choose the container and check that the development schema has the record type `UsageObservation` with an encrypted `payload` field.
   - Choose **Deploy Schema Changes…** and deploy to production. **Record types and fields can't be removed from production later.**

**For each release**

1. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `mac/Config/PaceLeftMac.xcconfig`, and commit.
2. See what is missing, if anything:

   ```bash
   mac/PaceLeftCollector/scripts/release-app.sh --check
   ```

3. Make the download. The first time, let Xcode create the Developer ID provisioning profile by adding `--allow-provisioning-updates`.

   ```bash
   mac/PaceLeftCollector/scripts/release-app.sh
   ```

4. Open the app from `mac/PaceLeftCollector/build/release/PaceLeft.zip`, on another Mac if you can, and try it.

To try the build without a Developer ID certificate, use `--rehearse`. It signs with your development certificate and uploads nothing. Don't share that build: its profile lists your devices.

**The iPhone app must use production too.** A downloaded Mac app can't reach an iPhone app run from Xcode. Use an iPhone build from TestFlight or the App Store, made with the same iCloud container. Values sent before stay in the development environment; the Mac sends new ones.

## The iPhone app on TestFlight

`testflight.sh` builds the iPhone app and widget for CloudKit production, checks them and uploads them to App Store Connect. Testers get nothing until you add the build to a group there.

**Once, before the first upload**

1. Finish the iCloud setup above, and deploy the CloudKit schema to production.
2. In [App Store Connect](https://appstoreconnect.apple.com), choose Apps → **+** → **New App**: iOS, a name, a primary language, your `PACELEFT_BUNDLE_ID` and any SKU. App names are unique across the App Store.
3. Check that Xcode is signed in to the same team. The first upload lets Xcode create the distribution certificate and App Store profiles.

**For each build**

1. Raise `MARKETING_VERSION` in `ios/Config/Common.xcconfig` for a new version, and commit. Xcode raises the build number on upload.
2. Build and check without uploading. This uses your development certificate:

   ```bash
   ios/scripts/testflight.sh --rehearse
   ```

3. Upload:

   ```bash
   ios/scripts/testflight.sh --upload
   ```

4. When Apple has processed the build, open the TestFlight tab. Add it to a group of internal testers (people on your App Store Connect team) to install it right away. External testers and public links need a short review by Apple first. A build lasts 90 days.

The Mac must use production too: install the Mac app made by `release-app.sh` with the same container. A Mac app run from Xcode can't reach a TestFlight build. The TestFlight app replaces one installed from Xcode on the same iPhone.
