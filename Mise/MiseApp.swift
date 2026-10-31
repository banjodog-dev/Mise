import SwiftUI
import CloudKit
import Combine

@main
struct MiseApp: App {

    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var cookTimers = CookTimerManager()
    @StateObject private var cloudKit: CloudKitService
    @StateObject private var libraryVM: RecipeLibraryViewModel
    @StateObject private var categoryVM: CategoryViewModel
    @StateObject private var groceryVM: GroceryViewModel
    @StateObject private var mealPlanVM: MealPlanViewModel
    @StateObject private var shareCoordinator = ShareAcceptanceCoordinator.shared
    @StateObject private var importCoordinator = RecipeImportCoordinator.shared
    @State private var pendingImport: PendingRecipeImport?
    /// Tracks whether the app has actually been backgrounded, so the scene-phase
    /// reload fires only on a real return-from-background — not on the initial
    /// launch activation, which `.task` below already handles.
    @State private var wasBackgrounded = false

    init() {
        let ck = CloudKitService()
        _cloudKit = StateObject(wrappedValue: ck)
        _libraryVM = StateObject(wrappedValue: RecipeLibraryViewModel(cloudKit: ck))
        _categoryVM = StateObject(wrappedValue: CategoryViewModel(cloudKit: ck))
        _groceryVM = StateObject(wrappedValue: GroceryViewModel(cloudKit: ck))
        _mealPlanVM = StateObject(wrappedValue: MealPlanViewModel(cloudKit: ck))
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(cookTimers)
                .environmentObject(cloudKit)
                .environmentObject(libraryVM)
                .environmentObject(categoryVM)
                .environmentObject(groceryVM)
                .environmentObject(mealPlanVM)
                .task {
                    // Wait for CloudKit setup so `activeZoneID` reflects the
                    // user's persisted library choice (own vs. shared) before
                    // the first fetch. Otherwise a shared-library recipient
                    // briefly sees their own library on launch until setup
                    // finishes and `.onChange(of: isShared)` swaps it.
                    await cloudKit.waitForSetup()
                    await libraryVM.load()
                    await categoryVM.load()
                    await mealPlanVM.load()
                }
                .onReceive(shareCoordinator.$pendingMetadata.compactMap { $0 }) { metadata in
                    Task {
                        ShareLog.record("Accepting share…")
                        do {
                            try await cloudKit.acceptShare(metadata: metadata)
                            ShareLog.record("Share accepted ✓ — switching to shared library")
                            await libraryVM.load()
                            await categoryVM.load()
                        } catch {
                            ShareLog.record("Share accept FAILED: \(error.localizedDescription)")
                        }
                        shareCoordinator.pendingMetadata = nil
                    }
                }
                .onReceive(importCoordinator.$pendingFileURL.compactMap { $0 }) { url in
                    Task { await loadRecipeFile(url) }
                }
                .onReceive(NotificationCenter.default.publisher(for: .libraryCacheDidSync)) { note in
                    guard note.userInfo?["libraryKey"] as? String == cloudKit.activeLibraryKey else { return }
                    Task {
                        await categoryVM.load()
                        await mealPlanVM.load()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .cloudKitPushReceived)) { _ in
                    Task { await libraryVM.handlePushChanges() }
                }
                .sheet(item: $pendingImport) { pending in
                    RecipeImportSheet(archive: pending.archive)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wasBackgrounded = true
            case .active where wasBackgrounded:
                // Returned from the background — refresh once. The initial launch
                // activation is skipped here because `.task` already loads, and a
                // duplicate full-zone fetch on every cold launch is wasteful.
                wasBackgrounded = false
                Task {
                    await cloudKit.refreshAccountStatus()
                    await libraryVM.load()
                    await groceryVM.load()
                    await mealPlanVM.load()
                }
            default:
                break
            }
        }
        .onChange(of: cloudKit.isShared) { _, _ in
            Task {
                await libraryVM.load()
                await categoryVM.load()
                await mealPlanVM.load()
            }
        }
    }

    /// Decodes a tapped `.miserecipe` file and stages it for the confirmation
    /// sheet. The bytes are read under a security scope because the URL is handed
    /// to us by another app (Files, Mail, AirDrop). Image data is embedded in the
    /// archive, so nothing else needs the file once it's decoded.
    @MainActor
    private func loadRecipeFile(_ url: URL) async {
        defer { importCoordinator.pendingFileURL = nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let archive = try? LibraryTransfer.readArchive(from: url),
              !archive.recipes.isEmpty else {
            ShareLog.record("Recipe file import: could not read \(url.lastPathComponent)")
            return
        }
        pendingImport = PendingRecipeImport(archive: archive)
    }
}

// MARK: - Share acceptance coordinator
//
// CloudKit hands a share invitation to the app the instant the link is tapped.
// On a cold launch that happens before SwiftUI's view tree (and any
// `.onReceive`) exists, so a fire-and-forget post would be dropped. Holding the
// metadata as observable state lets the app accept it whenever it is ready.
@MainActor
final class ShareAcceptanceCoordinator: ObservableObject {
    static let shared = ShareAcceptanceCoordinator()
    @Published var pendingMetadata: CKShare.Metadata?
    private init() {}

    func enqueue(_ metadata: CKShare.Metadata, source: String) {
        ShareLog.record("Share metadata received via \(source)")
        pendingMetadata = metadata
    }
}

// MARK: - Recipe file import coordinator
//
// Mirrors ShareAcceptanceCoordinator for tapped `.miserecipe` files: the system
// can deliver the file URL during cold-launch scene connection (before the view
// tree exists) or while running. Holding it as observable state lets the app
// decode and present the import confirmation whenever it's ready.
@MainActor
final class RecipeImportCoordinator: ObservableObject {
    static let shared = RecipeImportCoordinator()
    @Published var pendingFileURL: URL?
    private init() {}

    /// Accepts only our own document type; other opened URLs are ignored.
    func enqueue(_ url: URL) {
        guard url.pathExtension.lowercased() == RecipeShare.fileExtension else { return }
        ShareLog.record("Recipe file received: \(url.lastPathComponent)")
        pendingFileURL = url
    }
}

/// A decoded archive awaiting the user's confirmation, wrapped to drive a
/// `.sheet(item:)`.
struct PendingRecipeImport: Identifiable {
    let id = UUID()
    let archive: LibraryArchive
}

// MARK: - App delegate
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        ShareLog.record("App launched")
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in }
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        // Wake the live sync coordinator. Its stored zone token makes this a
        // delta fetch; foreground activation remains a fallback if the app is suspended.
        NotificationCenter.default.post(name: .cloudKitPushReceived, object: nil)
        completionHandler(.noData)
    }

    // A SwiftUI app may route the CloudKit share to the scene delegate or — if
    // no scene delegate is installed — to this app-delegate method. Handle both
    // so the invitation can't slip through whichever path the system chooses.
    func application(_ application: UIApplication,
                     userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        ShareAcceptanceCoordinator.shared.enqueue(metadata, source: "AppDelegate")
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        ShareLog.record("configurationForConnecting — installing SceneDelegate")
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

// MARK: - Scene delegate
//
// A SwiftUI lifecycle app is scene-based, so the system delivers CloudKit share
// invitations here. Cold-launch invitations arrive in the scene's connection
// options; invitations accepted while the app runs arrive via windowScene.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene,
               willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        if let metadata = connectionOptions.cloudKitShareMetadata {
            ShareAcceptanceCoordinator.shared.enqueue(metadata, source: "SceneDelegate.willConnectTo")
        } else {
            ShareLog.record("SceneDelegate.willConnectTo — no share metadata")
        }
        // Cold-launch file open (e.g. tapping a .miserecipe in Files/Mail).
        for context in connectionOptions.urlContexts {
            RecipeImportCoordinator.shared.enqueue(context.url)
        }
    }

    func windowScene(_ windowScene: UIWindowScene,
                     userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        ShareAcceptanceCoordinator.shared.enqueue(cloudKitShareMetadata, source: "SceneDelegate.windowScene")
    }

    // File opened while the app is already running.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts {
            RecipeImportCoordinator.shared.enqueue(context.url)
        }
    }
}

// Re-enables the edge swipe-back gesture for views that hide the navigation bar.
// Without this, `.navigationBarHidden(true)` disables UIKit's interactivePopGestureRecognizer.
extension UINavigationController {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = nil
    }
}
