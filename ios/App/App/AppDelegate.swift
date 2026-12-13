import UIKit
import WebKit
import Capacitor
import UnityAds
import FirebaseCore
import AppTrackingTransparency
import GoogleMobileAds

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate, WKScriptMessageHandler, UADSBannerViewDelegate, UnityAdsInitializationDelegate, UnityAdsLoadDelegate, UnityAdsShowDelegate, BannerViewDelegate, FullScreenContentDelegate {

    var window: UIWindow?

    // Unity 대시보드 기준 ID
    let gameId = "800380054" // iOS Game ID

    // Xcode에서 직접 실행(Debug)하면 테스트 광고, Archive(Release)는 실제 광고
    #if DEBUG
    let testMode = true
    #else
    let testMode = false
    #endif

    let bannerPlacement = "Banner_ios"
    let rewardedPlacement = "BP_Rewarded_iOS"
    let interstitialPlacement = "BP_Interstitial_iOS"

    // iOS AdMob configuration
    let admobInterstitialAdUnitId = "ca-app-pub-6698738823810950/8540666078"
    let admobRewardedAdUnitId = "ca-app-pub-6698738823810950/7036012714"

    var currentBannerView: UADSBannerView?
    var admobBannerView: BannerView?
    var admobInterstitial: InterstitialAd?
    var admobRewarded: RewardedAd?
    var bridgeWebView: WKWebView?
    private var attRequested = false
    private var unityAdsInitializationStarted = false
    private var unityAdsReady = false
    private var admobReady = false
    private var pendingBannerRequest = false
    private var initRetryCount = 0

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

        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            self?.initializeUnityAdsIfNeeded()
        }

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
                            self.initializeUnityAdsIfNeeded()
                        }
                    }
                } else {
                    self.initializeAdMobIfNeeded()
                    self.initializeUnityAdsIfNeeded()
                }
            } else {
                self.initializeAdMobIfNeeded()
                self.initializeUnityAdsIfNeeded()
            }
        }
    }

    private func initializeUnityAdsIfNeeded() {
        guard !unityAdsInitializationStarted else { return }
        unityAdsInitializationStarted = true
        UnityAds.initialize(gameId, testMode: testMode, initializationDelegate: self)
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

    // MARK: - Unity Ads Initialization Delegate
    func initializationComplete() {
        print("Unity Ads initialized successfully in iOS Native (testMode: \(testMode))")
        DispatchQueue.main.async {
            self.unityAdsReady = true
            self.loadAds()
            if self.pendingBannerRequest {
                self.pendingBannerRequest = false
                self.showBannerAd()
            }
        }
    }

    func initializationFailed(_ error: UnityAdsInitializationError, withMessage message: String) {
        print("Unity Ads initialization failed: \(error) - \(message)")
        DispatchQueue.main.async {
            guard self.initRetryCount < 3 else { return }
            self.initRetryCount += 1
            self.unityAdsInitializationStarted = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.initializeUnityAdsIfNeeded()
            }
        }
    }

    func loadAds() {
        UnityAds.load(rewardedPlacement, loadDelegate: self)
        UnityAds.load(interstitialPlacement, loadDelegate: self)
    }

    // MARK: - Unity Ads Load Delegate
    func unityAdsAdLoaded(_ placementId: String) {
        print("Unity ad loaded successfully: \(placementId)")
    }

    func unityAdsAdFailed(toLoad placementId: String, withError error: UnityAdsLoadError, withMessage message: String) {
        print("Unity ad load failed: \(placementId) - \(error) - \(message)")
    }

    // MARK: - Unity Ads Show Delegate
    func unityAdsShowStart(_ placementId: String) {
        print("Unity ad show start: \(placementId)")
    }

    func unityAdsShowClick(_ placementId: String) {
        print("Unity ad clicked: \(placementId)")
    }

    func unityAdsShowComplete(_ placementId: String, withFinish state: UnityAdsShowCompletionState) {
        print("Unity ad complete: \(placementId) state: \(state)")
        loadAds()

        if placementId == rewardedPlacement {
            // 끝까지 시청한 경우에만 보상 지급 (건너뛰기는 실패 이벤트로 전달)
            if state == .showCompletionStateCompleted {
                evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityRewardCompleted'));")
            } else {
                evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityAdFailed', { detail: 'skipped' }));")
            }
        } else if placementId == interstitialPlacement {
            evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityInterstitialCompleted'));")
        }
    }

    func unityAdsShowFailed(_ placementId: String, withError error: UnityAdsShowError, withMessage message: String) {
        print("Unity ad show failed: \(placementId) - \(error) - \(message)")
        loadAds()
        evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityAdFailed', { detail: '\(jsEscaped(message))' }));")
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
        DispatchQueue.main.async {
            guard self.unityAdsReady else {
                self.pendingBannerRequest = true
                print("showBannerAd: Unity Ads not initialized yet, queued")
                return
            }
            guard let rootVC = self.currentRootViewController() else {
                print("showBannerAd: rootViewController not found")
                return
            }
            self.currentBannerView?.removeFromSuperview()

            let banner = UADSBannerView(placementId: self.bannerPlacement, size: CGSize(width: 320, height: 50))
            banner.delegate = self
            banner.translatesAutoresizingMaskIntoConstraints = false
            rootVC.view.addSubview(banner)
            rootVC.view.bringSubviewToFront(banner)

            NSLayoutConstraint.activate([
                banner.centerXAnchor.constraint(equalTo: rootVC.view.centerXAnchor),
                banner.bottomAnchor.constraint(equalTo: rootVC.view.safeAreaLayoutGuide.bottomAnchor)
            ])

            banner.load()
            self.currentBannerView = banner
        }
    }

    @objc public func hideBannerAd() {
        DispatchQueue.main.async {
            self.pendingBannerRequest = false
            self.currentBannerView?.removeFromSuperview()
            self.currentBannerView = nil
        }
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
            guard self.unityAdsReady else {
                self.evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityAdFailed', { detail: 'not_ready' }));")
                return
            }
            guard let rootVC = self.currentRootViewController() else {
                print("showRewardedAd: rootViewController not found")
                return
            }
            UnityAds.show(rootVC, placementId: self.rewardedPlacement, showDelegate: self)
        }
    }

    @objc public func showInterstitialAd() {
        DispatchQueue.main.async {
            if let interstitial = self.admobInterstitial,
               let rootVC = self.currentRootViewController() {
                interstitial.present(from: rootVC)
                return
            }
            guard self.unityAdsReady else {
                self.evaluateJS(script: "window.dispatchEvent(new CustomEvent('unityAdFailed', { detail: 'not_ready' }));")
                return
            }
            guard let rootVC = self.currentRootViewController() else {
                print("showInterstitialAd: rootViewController not found")
                return
            }
            UnityAds.show(rootVC, placementId: self.interstitialPlacement, showDelegate: self)
        }
    }

    // MARK: - Google AdMob Full-Screen Delegate
    func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        print("AdMob failed to present: \(error.localizedDescription)")
        if ad is InterstitialAd {
            admobInterstitial = nil
            DispatchQueue.main.async {
                self.loadAdMobAds()
                self.showInterstitialAd()
            }
        } else if ad is RewardedAd {
            admobRewarded = nil
            DispatchQueue.main.async {
                self.loadAdMobAds()
                self.showRewardedAd()
            }
        }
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

    // MARK: - UADSBannerViewDelegate
    func bannerViewDidLoad(_ bannerView: UADSBannerView) {
        print("iOS Unity Banner Loaded Successfully")
    }

    func bannerViewDidClick(_ bannerView: UADSBannerView) {
        print("iOS Unity Banner Clicked")
    }

    func bannerViewDidLeaveApplication(_ bannerView: UADSBannerView) {
        print("iOS Unity Banner Left Application")
    }

    func bannerViewDidError(_ bannerView: UADSBannerView, error: UADSBannerError) {
        print("iOS Unity Banner Load Error: \(error.localizedDescription)")
    }
}