//
//  SwingCoachApp.swift
//  SwingCoach
//
//  Created by Ruari Craig on 01/11/2025.
//

import SwiftUI

@main
struct SwingCoachApp: App {
    init() {
        // Before the fixture records the launch audio policy.
        PlaybackAudioSession.configure()
        #if DEBUG
        UITestFixture.prepareLaunch()
        // scripts/verify.sh checks that a run cleans up after itself, so a
        // test launch must not do it for the run before.
        if !UITestFixture.isActive { LeftoverRecordings.clear() }
        #else
        LeftoverRecordings.clear()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            AppRootView()
        }
    }
}
