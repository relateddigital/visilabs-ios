//
//  AppDelegate.swift
//  VisilabsIOS
//
//  Created by egemen@visilabs.com on 03/30/2020.
//  Copyright (c) 2020 egemen@visilabs.com. All rights reserved.
//

import UIKit
import VisilabsIOS
import Euromsg
import UserNotifications

var visilabsProfile = VisilabsProfile()

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Visilabs.createAPI(organizationId: "676D325830564761676D453D", profileId: "356467332F6533766975593D",
                           dataSource: "visistore",
                           inAppNotificationsEnabled: true,
                           channel: "IOS",
                           requestTimeoutInSeconds: 30,
                           geofenceEnabled: true,
                           askLocationPermmissionAtStart: true,
                           maxGeofenceCount: 20,
                           isIDFAEnabled: true,
                           loggingEnabled: true,
                           isTest: false,
                           captureApiKey: "")
        Euromsg.configure(appAlias: visilabsProfile.appAlias, enableLog: false)
        // Push tıklamasının (didReceive response) çağrılabilmesi için delegate mutlaka set edilmeli
        UNUserNotificationCenter.current().delegate = self
        PushDebugURLProtocol.install()
        InAppHelper.downloadMiniIconImagesAndSave()
        
        if let vlp = DataManager.readVisilabsProfile() {
            visilabsProfile = vlp
        }

        
        // iOS 13 öncesi için geriye dönük uyumluluk (iOS 13 ve üzerinde bu işi SceneDelegate yapar)
        if #available(iOS 13, *) {
            // SceneDelegate handles window & push
        } else {
            if let userInfo = launchOptions?[UIApplication.LaunchOptionsKey.remoteNotification] as? [String: Any] {
                Euromsg.handlePush(pushDictionary: userInfo)
            }
            let window = UIWindow(frame: UIScreen.main.bounds)
            window.backgroundColor = UIColor.white
            let storyboard = UIStoryboard(name: "Main", bundle: nil)
            let initialVC = storyboard.instantiateInitialViewController() ?? HomeViewController()
            window.rootViewController = initialVC
            window.makeKeyAndVisible()
            self.window = window
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        visilabsProfile.appToken = deviceToken.reduce("", {$0 + String(format: "%02X", $1)})
        DataManager.saveVisilabsProfile(visilabsProfile)
        Euromsg.registerToken(tokenData: deviceToken)
    }

    // MARK: - UISceneSession Lifecycle

    /*
    @available(iOS 13.0, *)
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    @available(iOS 13.0, *)
    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
    }
 */

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) {
        Euromsg.handlePush(pushDictionary: userInfo)
        handleLegacyTapIfNeeded(application, userInfo: userInfo)
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        Euromsg.handlePush(pushDictionary: userInfo)
        handleLegacyTapIfNeeded(application, userInfo: userInfo)
        completionHandler(.newData)
    }

    /// UNUserNotificationCenter delegate'i devreye girmezse tıklama bu metoda `.inactive` durumda düşer.
    private func handleLegacyTapIfNeeded(_ application: UIApplication, userInfo: [AnyHashable: Any]) {
        guard application.applicationState == .inactive else { return }
        PushDebug.handleTap(userInfo: userInfo, source: "application(didReceiveRemoteNotification) [inactive]")
    }

    private static func stateName(_ state: UIApplication.State) -> String {
        switch state {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler:
                                    @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.alert, .badge, .sound])
    }

    // This function will be called right after user tap on the notification
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        Euromsg.handlePush(pushDictionary: userInfo)
        PushDebug.handleTap(userInfo: userInfo, source: "userNotificationCenter(didReceive) [app durumu: \(Self.stateName(UIApplication.shared.applicationState))]")
        completionHandler()
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey : Any] = [:]) -> Bool {
        
        let sendingAppID = options[.sourceApplication]
        print("source application = \(sendingAppID ?? "Unknown")")
        print("url.absoluteString = \(url.absoluteString)")
        
        let storyVC = StoryViewController()
        window?.rootViewController = storyVC
        
        return true
    }
    
    // MARK: - UISceneSession Lifecycle

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
    }
}
