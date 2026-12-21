import SwiftUI

struct PrivacyPolicyView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Group {
                    sectionTitle("Privacy Policy")
                    Text("Last updated December 2026")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    sectionTitle("1. Data Collection")
                    Text("Soulo stores browsing history, bookmarks, and preferences locally by default. Search queries go directly to the platform you choose. Optional feedback sends the information described below to DKluge for customer support; Soulo does not automatically upload your browsing history or bookmarks.")

                    sectionTitle("2. Search Queries")
                    Text("When you search, Soulo constructs a URL using your keyword and opens it within an embedded browser. Your search terms are sent directly to the selected platform (e.g., Google, Baidu, YouTube) — Soulo does not intercept or store these queries on any server.")

                    sectionTitle("3. Local Storage")
                    Text("The app stores the following data locally on your device:\n• Search history (can be cleared at any time)\n• Web pages visited in the last 3 days (cleared with browsing cache)\n• Bookmarked pages\n• Platform configuration and preferences\n• Language and appearance settings\n\nYou choose which categories to sync with iCloud as described below.")
                }

                Group {
                    sectionTitle("4. iCloud Sync")
                    Text("Choose which data to sync through your Apple account in iCloud. Options include settings, bookmarks, searches, three days of browsing history, web video history and progress, normal tab addresses, extensions, and wallpapers. Regular tabs merge automatically and load when selected. When you turn on sync for a category, deleting history, bookmarks or wallpapers, uninstalling extensions or scripts, and closing tabs apply to linked copies on your other devices. Tabs in use stay open while they are active. Extension sync includes store links and user script source. Check scripts for personal information. You can also opt in to sync newly imported local extension packages up to 16 MB. Missing extensions and scripts are installed automatically with their saved settings and persistent permissions. Local copies are kept in case of conflicts. Wallpaper sync includes selected photos and favorites. Private browsing, cookies, login sessions, extension runtime data, downloads, and caches stay local. Turning sync off stops transfers and keeps existing copies on the device and in iCloud.")

                    sectionTitle("5. Camera & Microphone")
                    Text("Soulo uses microphone access for voice search. Soulo may also let a website request camera or microphone access for features such as calls, recording, scanning codes, or taking a photo. Secure websites reach the system permission prompt only when they request access, and Soulo never grants access automatically. Soulo does not record, store, or send captured audio or video to a Soulo server; a website you approve may process it under that website's privacy policy.")

                    sectionTitle("6. Third-Party Content")
                    Text("Search results are displayed from third-party platforms via WebView. These platforms have their own privacy policies. Soulo does not control their content. Optional ad filtering may block known advertising requests and hide matching page elements.")

                    sectionTitle("7. User-Installed Scripts")
                    Text("UserScript is an experimental, opt-in browser feature. A script you choose to install can read or modify matching web pages and may make network requests according to its code. If you enable extension sync, Soulo automatically installs your synced scripts. Soulo does not send script data to its servers. Only install and enable scripts from authors you trust.")

                    sectionTitle("8. Feedback")
                    Text("When you tap Submit in Feedback, Soulo sends your feedback category, message, optional email or other contact details, app version, device model and name, operating system, screen size and scale, and language to api.dkluge.com. This information is used to investigate your request and reply to you. Contact details are optional. You can request deletion of submitted feedback at contact@dkluge.com; removing the app does not delete feedback already submitted.")

                    sectionTitle("9. Network Services and File Transfer")
                    Text("Website icons are requested from the original website; if unavailable, the website domain may be sent to DuckDuckGo or Google to retrieve an icon. Full page URLs and search terms are not included in icon requests. Online wallpapers, filter subscriptions, and translation contact their selected providers. Google translation sends the text or page you choose to Google. Wi-Fi Transfer exposes files to devices connected to your transfer session; keep pairing enabled on shared networks and stop the transfer when finished.")

                    sectionTitle("10. Children's Privacy")
                    Text("Soulo does not knowingly collect any information from children under 13. The app does not require registration or personal information.")

                    sectionTitle("11. Optional diagnostics")
                    Text("Share diagnostics is on by default. When enabled, Soulo sends extension installation and runtime error codes and system-provided crash diagnostics to api2.dkluge.com. Reports include app and OS versions, extension identifiers or a hash of the package name, package version, and app binary identifiers and code offsets where available. They exclude page URLs, credentials and script contents. DKluge uses these reports for troubleshooting and retains reports for up to 30 days. Turn off sharing in Privacy to stop sending and discard pending reports.")
                    sectionTitle("12. Contact")
                    Text("If you have questions about this privacy policy, please contact us at contact@dkluge.com")
                }
            }
            .font(.system(size: 15))
            .padding(20)
        }
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 17, weight: .semibold))
            .padding(.top, 4)
    }
}
