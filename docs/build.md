# Build

[한국어](ko/build.md)

You need macOS 14 or later and Xcode. PaceLeft is developed with Xcode 27.1; older versions haven't been tried. There are no third-party dependencies.

## Mac app without iCloud

```bash
mac/PaceLeftCollector/scripts/build-app.sh
```

The result, `mac/PaceLeftCollector/build/PaceLeft.app`, is signed for use on this Mac only. To give it to someone else you would need a Developer ID signature and notarization, which aren't set up here.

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

Development builds use CloudKit's development environment, and distributed builds use production. The Mac and iPhone must use the same one. Before distributing, deploy the schema to production in the CloudKit console.

## iPhone app without iCloud

It builds and runs, but has nothing to show. For a look at it, run a Debug build with the launch argument `-PaceLeftMock`, which shows sample data.
