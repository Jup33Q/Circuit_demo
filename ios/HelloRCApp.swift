//
//  HelloRCApp.swift
//  HelloRC
//
//  App 入口。负责两件事：
//  1) 注册 URL scheme 的两种冷/热启动入口（见 AppDelegate）；
//  2) 用 .onOpenURL 兜底接收 SwiftUI 场景下的 URL。
//

import SwiftUI
import UIKit

@main
struct HelloRCApp: App {

    // 冷启动：进程被系统用 URL 拉起时，launchOptions 里带 .url。
    // 热启动 / 后台恢复：走 application(_:open:options:)。
    // 两条路都汇聚到 AppModel.handle(url:)，与扫码入口共用同一套解析逻辑。
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                // SwiftUI 场景层的 URL 入口（onOpenURL 冷/热启动都会回调，
                // 与 AppDelegate 互为双保险；handle 内部做了幂等处理）。
                .onOpenURL { url in
                    model.handle(url: url)
                }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if let url = launchOptions?[.url] as? URL {
            AppModel.shared.handle(url: url)
        }
        return true
    }

    func application(_ app: UIApplication,
                     open url: URL,
                     options: [UIApplication.OpenURLOptionsKey : Any] = [:]) -> Bool {
        AppModel.shared.handle(url: url)
        return true
    }
}
