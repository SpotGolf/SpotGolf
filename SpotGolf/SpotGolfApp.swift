import SwiftData
import SwiftUI
import UIKit
import os

@main
struct SpotGolfApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
    @State private var services: PhoneServices
    /// The splash shows once, over the app, on a cold launch
    @State private var showsSplash = SplashTimeline.shows(isUITesting: LaunchOptions.current.isUITesting,
                                                          reducesMotion: UIAccessibility.isReduceMotionEnabled)

    init() {
        Log.rounds.notice("Phone app launched")
        // UI tests run at machine speed: nothing waits for an animation to finish
        if LaunchOptions.current.isUITesting {
            UIView.setAnimationsEnabled(false)
        }
        let services = PhoneServices()
        PhoneAppDelegate.pinShare = services.pinShare
        _services = State(initialValue: services)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                PhoneRootView()
                    .transaction { transaction in
                        if LaunchOptions.current.isUITesting {
                            transaction.disablesAnimations = true
                        }
                    }
                    .environment(services)
                    .modelContainer(services.container)
                    .onAppear {
                        Task {
                            await services.courseService.refreshIndex()
                        }
                    }
                if showsSplash {
                    SplashView {
                        withAnimation(.easeOut(duration: 0.3)) {
                            showsSplash = false
                        }
                    }
                    .transition(.opacity)
                    // Stays on top while it fades out
                    .zIndex(1)
                }
            }
        }
    }
}

/// The permissions screen until every required permission is granted, then the golf bag setup
/// until the player has set up their bag or left it for later, then the app.
private struct PhoneRootView: View {
    @Environment(PhoneServices.self) private var services
    @Environment(\.scenePhase) private var scenePhase
    /// Decided once per launch: Later closes the setup until the app is next opened fresh
    @State private var showsBagSetup = BagSetupView.shows(
        isSetUp: UserDefaults.standard.bool(forKey: SettingsKey.bagSetUp),
        isUITesting: LaunchOptions.current.isUITesting, uiTestAsksForIt: LaunchOptions.current.showsBagSetup)

    var body: some View {
        Group {
            if !services.permissions.allGranted {
                PhonePermissionsView()
            } else if showsBagSetup {
                BagSetupView(bag: services.golfBag.bag) {
                    showsBagSetup = false
                }
            } else {
                ContentView()
            }
        }
        // A launch with a round in progress goes straight to the app
        .onChange(of: services.roundStore.currentRound == nil, initial: true) { _, hasNoRound in
            if !hasNoRound {
                showsBagSetup = false
            }
        }
        // Permissions may have changed in Settings, or an "Allow Once" grant ran out. A Live
        // Activity that could not start in the background starts now.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                services.permissions.refresh()
                services.roundTracker.appBecameActive()
                services.cloudSync.appBecameActive()
            }
        }
    }
}
