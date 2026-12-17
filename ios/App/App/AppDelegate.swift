import UIKit
import WebKit
import Capacitor
import FirebaseCore
import AppTrackingTransparency
import GoogleMobileAds

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate, WKScriptMessageHandler, BannerViewDelegate, FullScreenContentDelegate {

    var window: UIWindow?

    // Xcode에서 직접 실행(Debug)하면 테스트 광고, Archive(Release)는 실제 광고
    #if DEBUG
    let testMode = true
    #else
    let testMode = false
    #endif

    // iOS AdMob configuration
    let admobInterstitialAdUnitId = "ca-app-pub-6698738823810950/8540666078"
    let admobRewardedAdUnitId = "ca-app-pub-6698738823810950/7036012714"

    var admobBannerView: BannerView?
    var admobInterstitial: InterstitialAd?
    var admobRewarded: RewardedAd?
    var bridgeWebView: WKWebView?
    private var attRequested = false
    private var admobReady = false

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {

        // Firebase 초기화
        FirebaseApp.configure()
        initializeAdMobIfNeeded()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )

        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        setupBridgeIfNeeded()
    }

    @objc func appDidBecomeActive() {
        setupBridgeIfNeeded()
        requestTrackingIfNeeded()
    }

    // MARK: - Root ViewController (Scene 대응)
    func currentRootViewController() -> UIViewController? {
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?
            .rootViewController
    }

    // MARK: - ATT (앱 추적 투명성) 권한 요청
    private func requestTrackingIfNeeded() {
        guard !attRequested else { return }
        attRequested = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if #available(iOS 14, *) {
                if ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
                    ATTrackingManager.requestTrackingAuthorization { status in
                        print("ATT status: \(status.rawValue)")
                        DispatchQueue.main.async {
                            self.initializeAdMobIfNeeded()
                        }
                    }
                } else {
                    self.initializeAdMobIfNeeded()
                }
            } else {
                self.initializeAdMobIfNeeded()
            }
        }
    }

    private func initializeAdMobIfNeeded() {
        guard !admobReady else { return }

        if testMode {
            MobileAds.shared.requestConfiguration.testDeviceIdentifiers = ["EMULATOR"]
        }

        MobileAds.shared.start { [weak self] status in
            guard let self = self else { return }
            self.admobReady = true
            print("AdMob initialized successfully")
            DispatchQueue.main.async {
                self.loadAdMobAds()
            }
        }
    }

    private func loadAdMobAds() {
        guard admobReady else { return }

        let interstitialId = testMode
            ? "ca-app-pub-3940256099942544/1033173712"
            : admobInterstitialAdUnitId
        InterstitialAd.load(with: interstitialId, request: Request()) { [weak self] ad, error in
            guard let self = self else { return }
            if let error = error {
                print("AdMob interstitial load failed: \(error.localizedDescription)")
                return
            }
            self.admobInterstitial = ad
            ad?.fullScreenContentDelegate = self
            print("AdMob interstitial loaded")
        }

        let rewardedId = testMode
            ? "ca-app-pub-3940256099942544/5224354917"
            : admobRewardedAdUnitId
        RewardedAd.load(with: rewardedId, request: Request()) { [weak self] ad, error in
            guard let self = self else { return }
            if let error = error {
                print("AdMob rewarded load failed: \(error.localizedDescription)")
                return
            }
            self.admobRewarded = ad
            ad?.fullScreenContentDelegate = self
            print("AdMob rewarded ad loaded")
        }
    }

    // MARK: - Capacitor 브릿지 로드 및 JS 메시지 핸들러 등록
    private func setupBridgeIfNeeded() {
        guard bridgeWebView == nil,
              let bridgeVC = currentRootViewController() as? CAPBridgeViewController,
              let webView = bridgeVC.webView else { return }

        bridgeWebView = webView
        let userContentController = webView.configuration.userContentController

        for name in ["showBannerAd", "hideBannerAd", "showRewardedAd", "showInterstitialAd"] {
            userContentController.removeScriptMessageHandler(forName: name)
            userContentController.add(self, name: name)
        }

        // 안드로이드 UnityAdsBridge 호환용 JS 인터페이스
        let js = """
        window.UnityAdsBridge = {
            showBannerAd: function() { window.webkit.messageHandlers.showBannerAd.postMessage(null); },
            hideBannerAd: function() { window.webkit.messageHandlers.hideBannerAd.postMessage(null); },
            showRewardedAd: function() { window.webkit.messageHandlers.showRewardedAd.postMessage(null); },
            showInterstitialAd: function() { window.webkit.messageHandlers.showInterstitialAd.postMessage(null); }
        };
        window.AdMobAdsBridge = window.UnityAdsBridge;
        """
        // 이후 페이지 로드용
        userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // 이미 로드된 현재 페이지용
        webView.evaluateJavaScript(js, completionHandler: nil)

        print("Unity Ads JS bridge registered")
    }

    // MARK: - WKScriptMessageHandler
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "showBannerAd":
            showBannerAd()
        case "hideBannerAd":
            hideBannerAd()
        case "showRewardedAd":
            showRewardedAd()
        case "showInterstitialAd":
            showInterstitialAd()
        default:
            break
        }
    }

    // MARK: - Helper & Native Ad Functions
    private func jsEscaped(_ text: String) -> String {
        return text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    func evaluateJS(script: String) {
        DispatchQueue.main.async {
            let webView = self.bridgeWebView ?? (self.currentRootViewController() as? CAPBridgeViewController)?.webView
            webView?.evaluateJavaScript(script, completionHandler: nil)
        }
    }

    @objc public func showBannerAd() {
        // Banner ad logic (if needed with AdMob)
    }

    @objc public func hideBannerAd() {
        admobBannerView?.removeFromSuperview()
        admobBannerView = nil
    }

    @objc public func showRewardedAd() {
        DispatchQueue.main.async {
            if let rewarded = self.admobRewarded,
               let rootVC = self.currentRootViewController() {
                rewarded.present(from: rootVC, userDidEarnRewardHandler: {
                    self.evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityRewardCompleted'));")
                })
                return
            }
            print("showRewardedAd: AdMob rewarded ad not ready")
            self.loadAdMobAds()
            self.evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityAdFailed', { detail: 'not_ready' }));")
        }
    }

    @objc public func showInterstitialAd() {
        DispatchQueue.main.async {
            if let interstitial = self.admobInterstitial,
               let rootVC = self.currentRootViewController() {
                interstitial.present(from: rootVC)
                return
            }
            print("showInterstitialAd: AdMob interstitial ad not ready")
            self.loadAdMobAds()
            self.evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityAdFailed', { detail: 'not_ready' }));")
        }
    }

    // MARK: - Google AdMob Full-Screen Delegate
    func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        print("AdMob failed to present: \(error.localizedDescription)")
        if ad is InterstitialAd {
            admobInterstitial = nil
            DispatchQueue.main.async {
                self.loadAdMobAds()
            }
        } else if ad is RewardedAd {
            admobRewarded = nil
            DispatchQueue.main.async {
                self.loadAdMobAds()
            }
        }
        self.evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityAdFailed', { detail: '\(jsEscaped(error.localizedDescription))' }));")
    }

    func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        DispatchQueue.main.async {
            if ad is InterstitialAd {
                self.admobInterstitial = nil
                self.evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityInterstitialCompleted'));")
                self.loadAdMobAds()
            } else if ad is RewardedAd {
                self.admobRewarded = nil
                self.loadAdMobAds()
            }
        }
    }
}