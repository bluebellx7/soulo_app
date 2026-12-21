# iCloud settings safety — 1.2.1 (30)

## Report and cause

A 1.2.0 (27) user reported that enabling sync after installing Soulo on a new phone immediately removed custom search sites, groups and settings from their old phone and iPad. The old implementation wrote one complete `soulo_settings_payload_v2` snapshot, then treated its `missingKeys` and collection replacements as authoritative. A new installation could publish defaults before iCloud's initial download and replace the established snapshot.

Apple documents that the initial key-value-store download can arrive asynchronously; calling `synchronize()` does not establish that all remote data has arrived. The fix must remain safe even when the first cloud download arrives after the new device's upload. See [NSUbiquitousKeyValueStore](https://developer.apple.com/documentation/foundation/nsubiquitouskeyvaluestore).

## Implemented safeguards

- Each installation writes a separate `soulo_settings_v3.<writerID>` journal. Its identity combines a persisted installation ID with the device's vendor ID so restoring device backups cannot create two writers sharing a cloud key. New clients never replace the legacy v2 document.
- Factory preferences are excluded from migration baselines. Legacy documents contribute existing values only; missing keys and empty lists never imply deletions. Explicit v3 edits outrank migration baselines. Conflicts on the same setting use timestamp, sequence and writer ID; different settings and separate site/group/subscription additions merge independently.
- Deletions require an explicit per-item tombstone. Built-in sites use semantic identity, with device UUID aliases retained for group membership. Usage counters and subscription download statistics/errors remain local.
- Local edits made while sync is disabled or the app is closed are compared with a persisted anchor on the next start. Remote reloads do not become fresh user edits or echo uploads. Stable journal encoding prevents repeated uploads of unchanged records.
- Before first migration and before applying remote changes, the service saves a validated atomic local backup. It keeps the initial migration backup indefinitely plus 20 recent copies. Disk/backup errors prevent remote replacement. Invalid cloud documents fail closed without partially applying settings. Quota errors preserve local data; an iCloud account change disables syncing until the user chooses to enable it again.
- Settings → Settings Backups lets the user save and restore copies. Restore first backs up the current settings, disables iCloud, and records the restored differences locally. No restore upload happens until the user enables sync again.

Backups are device-local and contain configuration only. They do not recover data already erased by 1.2.0 before a surviving copy was captured. Keep the app installed and retain any unaffected/offline device or earlier backup. Updating every device to 1.2.1 prevents remaining 1.2.0 clients from continuing their unsafe v2 synchronization with one another.

## Automated verification

On 2026-10-08, Xcode 26.2 / iPhone 17 Pro / iOS 26.2 simulator:

- All 17 `CloudSyncSafetyTests` passed: late initial download, legacy default/empty documents, concurrent changes, explicit deletions, built-in group remapping at migration and after initial sync, exclusion of factory preferences, local usage/cache updates, custom subscription merge, restore without upload, backup retention, backup failure, corrupt journals, quota/account changes, offline changes, Foundation boolean-string preferences and cancellation of pending uploads.
- All four `SharedWebLinkTests`, five `SouloURLRouteTests`, and both selected existing payload/init tests passed. Total: 28 unit tests, zero failures.
- Final unit result: `/tmp/soulo-sync-share-final-unit-20261008.xcresult`; log: `/tmp/soulo-sync-share-final-unit-20261008.log`.
- All three `DefaultBrowserUITests` passed: system Settings handoff, exact URL-based launches and the real Save → Restore confirmation → Restore settings-backup flow. UI passes are in `/tmp/soulo-sync-share-final-tests-20261008.xcresult` and its matching `.log`. That combined bundle also contains unit failures from a test fixture registering process-wide defaults; the fixture was corrected to use its isolated suite and those unit results were superseded by the final successful unit run above.
- Metadata exporter/check passed for all 50 locales. Strict localization passed: 873 keys × 50 locales, with no invisible-character metadata warnings.

## Signed-device acceptance

Use disposable settings with two devices on the same test iCloud account. Test new installation with delayed/offline initial download, enable/disable/re-enable, simultaneous edits to different sites/settings, explicit deletion, and restore followed by deliberate re-enabling. Confirm the existing devices retain their custom sites and groups, the restored device keeps its copy with sync off, and unrelated local cache/usage updates do not create repeated uploads. These tests exercise the real iCloud service and are separate from the deterministic store tests above.

## Optional data categories (December 2026)

Keep the v3 settings and bookmark journals compatible with installed clients. Extra preferences follow the settings switch in a separate private iCloud file. Search, browsing, web video progress, tabs, extensions and wallpapers each require opt-in. Sharing local extension archives has an additional switch. Each installation writes only its own file per category under `SouloData/v1`. A successful local exchange cannot confirm that another device has downloaded it.

- Exercise an empty device, overlapping edits, explicit removal while offline, restart, delayed downloads, account changes, quota errors and an incomplete peer. Check that a bad file blocks only its category. A later search or playback can restore an explicitly deleted entry.
- Turn on clearing browsing history on exit and verify visits stay paused. Check the three-day retention period. Test seeks in both directions, two episodes and refreshed signed links. Verify that private browsing, local files, cookies, authorization headers and temporary media credentials stay local.
- Install an extension through a supported store and import a second extension from a local archive. Verify automatic installation on the receiving device, including disabled items, website exclusions, declared persistent permissions and script injection rules. Temporary grants and runtime data stay local. Test an older install without an original package and a package over 16 MiB. Neither should export its live directory. Conflicting script sources must leave the local copy intact and allow manual review. Verify that a deleted installation stays deleted after another exchange. Only opt in with scripts and archives whose contents may be shared.
- Try light and dark custom photos, up to 30 MiB each. A single candidate fills an empty slot and later edits to that shared photo propagate both ways. An independent local choice or conflicting sources still require review. Toggle a favorite independently.
- With two signed devices, repeat after backgrounding either app mid-transfer and after enabling sync on an older app version. Check the receiving device and both local stores separately. The simulated filesystem tests do not exercise Apple account provisioning or iCloud propagation.

### Local measurements on 2026-12-19

On the same iOS 27.2 simulator in Debug, the 3,000-search test used two in-memory Core Data stores with a temporary file exchange. Initial exchange took 674 ms before the changes and 208 ms on the repeat run. Replaying unchanged records took 532 ms and 174 ms respectively. These measurements include validation and file I/O. They exclude iCloud network transfer. The playback test saved 256 distinct episodes in 16 batches and checked contents after reopening and deleting them.

For the home layout comparison, four process launches per build used the same gradient wallpaper and toolbar configuration with cloud sync disabled. Median time from the internal `app_init` marker to `native_home_controls_ready` changed from 791 ms to 749 ms. The slowest launch was about 900 ms in both sets. These markers exclude process launch and library opening and do not measure touch latency. Recheck on physical devices with large libraries and an active iCloud account.

### Identity, extension progress and tabs on 2026-12-20

Drive and key-value-store identity notifications trigger revalidation. The app preserves the switches while the identity is missing and retries when the same account returns. It compares the saved identity token by object equality when supported. A verified different account stops all three transports and clears the old synchronization anchors. If a legacy digest cannot be matched, transfers pause until the original account returns or the user confirms a reset of the sync switches. This keeps local data in place. A previous build that already turned switches off did not keep a recoverable list of choices.

Extension progress is available under Sync & Backup and in the installed extensions list. Counts are per local installation. Store links and scripts share one inventory, and opted-in local archives have a second one. Each inventory advances as a unit after iCloud reports the file uploaded. The receiver shows the installation name, position in the batch, received count and any conflicts. An upload cannot prove delivery or installation on another device. Check an older install with no package, a store ID with an expired source URL, a Soulo market item, a script and a reimported ZIP. Verify that a corrupt third device is flagged while valid items still install. A missing archive row opens the corresponding management screen.

Enable regular tab sync on both devices. The receiving device adds missing pages to its current normal tab list. No separate cloud button or picker is needed. The sender publishes a deduplicated snapshot across live windows. Verify that received pages stay suspended until selected, the active page is unchanged and the sender does not receive its own tabs back. Closing a received page must survive a refresh and relaunch. Source navigation may change an unopened copy. Closing a linked tab on either device closes the corresponding idle copy. A missing entry or a scripted close leaves the other device alone. Test private mode, multiple iPad windows, credentials, signed query parameters, blank pages, local files and extension pages.

Add a bookmark directly inside a nested folder. Test name and date ordering in both directions and restore the original manual order. Drag both folders and links. Verify the new order on another device. Select nested folders and individual bookmarks, cancel once, then confirm deletion. Verify that unrelated items survive on both devices.

For signed-device acceptance, check the same Apple account on iPhone and iPad. Observe pending uploads with the network down, reconnect and confirm that the items arrive on the other device. Repeat after a Drive interruption, an actual account switch and an app restart. Inspect both local stores and confirm that matching installations apply automatically and conflicting installations require review. Simulator file exchanges cannot measure iCloud propagation.

Before automatic installation and direct tab merging, the iPadOS 27.2 simulator passed 112 unit tests and two UI tests. The selection covered account recovery and migration, bookmark and settings safety, extension installation and rollback, archive reimport with explicit opt-in, multiwindow tab isolation, the offline progress screen and the other-device tab sheet. Both UI tests also passed on the iOS 26.2 iPhone simulator.

### Direct application and bookmark verification on 2026-12-20

The 13-inch iPadOS 27.2 simulator passed the 129 selected unit tests. The local transport tests checked automatic script and package installation, a store preview supplied by a fixture, permissions, deletion suppression, both directions of wallpaper updates, and 86 suspended tab addresses across several exchanges and a restart. Bookmark tests used SQLite for sorting, exercised two local peers for order and deletion, and checked that the older folder field allowlist remains readable. The store fixture does not exercise an external download. Signed iCloud propagation still needs device testing.

The iOS 26.2 iPhone and 11-inch iPadOS 27.2 simulators both passed the bookmark UI flow for creation, ordering by name and date, dragging with the native handles, and deleting a mixed selection. On iPad the manual list is presented separately because edge drags could move the library pager into History. The normal tab overview and offline extension progress UI tests also passed on both.

An independent regression check remains open on the 11-inch iPad simulator. The system Find session returned the expected match counts, but its navigator visibility assertion timed out. The browser menu test reproduced a dimmed page with no visible search field after a simulator restart. On the 13-inch simulator the same build passed the session test and the real menu flow, including next, previous, dismissal and reopening. Check this on a signed iPad before classifying it as a simulator issue.


### Cross-device deletions and Sync & Backup

Use the same Apple Account and enable the same categories on both devices. Check both directions. For a real iCloud test, use separate signed installations with disposable data. The simulator transport exercises local file coordination and deterministic merging.

- The optional inventory deletion map in a v1 journal is independent of history and favorite tombstones. Each writer retains its own explicit operations. Only validated maps participate in filtering incoming and outgoing inventory. A writer saves pending operations locally across restart and drains matching entries after a successful coordinated write. A verified account change clears its pending queue. Older clients can read the existing records but do not apply inventory removals.
- Close an ordinary tab and a group, cancel once, and confirm Close Others and Close All. Verify the same URL opened independently, private tabs, pinned pages and the current selection survive. Received tabs keep their origin after activation. Closing a received tab targets the page that was received so a newer address on its source device survives. A protected closure is reconsidered during later exchanges. Test a form in an iframe, inline and native playback, and a download in progress. Only a Boolean is used to signal form editing. Web content, extensions closing windows, app resets, cache cleanup and missing snapshots must never request a remote close.
- Uninstall from a sender and a recipient. Test scripts, store extensions and a local archive with package sync enabled. Retry against a stale third writer and reinstall the same source as a new installation. Independent installations with the same name or code keep their own IDs. Test the separate opt-in for packages on both devices.
- Delete a photo for each appearance and check the other appearance, including the legacy shared wallpaper file. Try a newer edit, a conflicting independent photo and an in-flight import. Verify the deleted wallpaper stays gone and a later replacement propagates. Confirm that cancel leaves the local photo unchanged.
- Verify the top summary counts main categories. Packages are an option under extensions. Check the account message, retry, last check time and extension status link. The progress denominator counts eligible uploads only. Review exclusions separately. Check the exit-history preference, the explanations for disabled controls, backup actions, the privacy notice and the delete confirmations on both devices.
- Use the navigation bar shortcut to reach Manual Backups on a small screen. It should scroll without creating a backup. Create a backup, restore it with confirmation and verify that the saved copy remains available.

On 2026-12-20 the iOS 26.2 iPhone and 13-inch iPadOS 27.2 simulators each passed 171 selected regression tests. These included offline and repeated delivery, a stale third installation, independent duplicates, real WebKit form input, local video playback, and light and dark photo deletion. File exchange used temporary directories. Live iCloud delivery between signed devices and external store downloads remain separate checks.

Both simulators also passed six UI flows covering Simplified Chinese sync settings with paused history, English progress and offline retry, the manual backup shortcut and confirmed restore, cancellation and confirmation of Close All, the backup and reset controls, and bookmark ordering and mixed deletion. The shortcut made manual backup reachable without scrolling through all sync categories on the smaller screen.

### Extension recovery in 1.2.36

A successful iCloud exchange can leave individual packages uninstalled. The overview names the first failure. Open Extension Sync Progress to inspect each item and retry. A retry checks the current cloud inventory before installing. Disabling a category or losing the account clears its pending installation messages.

- Combine a missing store package with a valid user script. On the receiving device, check that the script installs, its inventory is published once and the absent package remains visible. A repeated automatic exchange should leave it alone. Retry manually, then check the count and the installed script again.
- The automatic retry delay lasts for the current process, up to six hours for HTTP 404 or 410, two minutes for transport errors and 30 minutes for other installation errors. Changing the installation, version or configuration invalidates the delay. On systems before iOS 18.4, check the version notice before any WebExtension download. User scripts still work.
- A local TYTY import may carry a Chrome identity for messaging. Only an actual store source or verified store identifier justifies a store request. With local package sync enabled, try the retained publisher archive and a legacy installation missing that file. A missing archive requires the original package on the source device. Never transfer a prepared directory or an extension profile.
- Delay Spotlight indexing while synchronizing explicit history deletions. Check the local transaction commits, the next category proceeds and the other device receives the deletion. Clearing a cache and edits while sync is disabled must stay local.

### App Benefits in Settings

Use a production App Store installation and compare its original purchase time against the App Store record. Count the first local calendar date as day one. Recheck after midnight, a time zone change and returning to the foreground. The number describes elapsed calendar days, including days without a launch. If the transaction is unavailable or unverified, both fields should show a dash and current access should remain unchanged. Simulator and sandbox dates cannot establish a paid purchase.
