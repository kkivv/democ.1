import JinnianCore
import SwiftUI
import WebKit

struct SchoolBrowser: View {
  let url: URL
  let session: Session
  var fromMenu = false
  @Environment(\.dismiss) private var dismiss
  @State private var problem = ""
  @State private var loading = true
  @State private var retry = 0
  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if loading { ProgressView().padding() }
        if !problem.isEmpty {
          RetryView(text: problem) {
            problem = ""
            loading = true
            retry += 1
          }.padding()
        }
        Page(url: fromMenu ? session.menuDestination(url) : url, session: session,
             problem: $problem, loading: $loading).id(retry)
      }
      .navigationTitle(url.host ?? "校园服务")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("关闭") { dismiss() } }
    }
  }
  private struct Page: UIViewRepresentable {
    let url: URL
    let session: Session
    @Binding var problem: String
    @Binding var loading: Bool
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = session.webStore
      let view = WKWebView(frame: .zero, configuration: config)
      view.allowsBackForwardNavigationGestures = true
      view.navigationDelegate = context.coordinator
      view.uiDelegate = context.coordinator
      context.coordinator.start(view)
      return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
      coordinator.pending?.cancel()
      view.navigationDelegate = nil
      view.uiDelegate = nil
      view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
      let page: Page
      var pending: Task<Void, Never>?
      private var firstRequest = true
      private var initialMethod = ""
      private var flow: SchoolWebFlow
      init(_ page: Page) {
        self.page = page
        flow = SchoolWebFlow(destination: page.url)
      }

      func start(_ view: WKWebView) {
        let session = page.session
        if session.vpn.mode == .always && !session.vpn.connected {
          pending = Task { [weak self, weak view] in
            _ = await session.vpn.connect(session)
            guard let self, let view, !Task.isCancelled else { return }
            self.perform(self.flow.start(newProfile: session.newWebProfile), in: view)
          }
        } else {
          perform(flow.start(newProfile: session.newWebProfile), in: view)
        }
      }

      private func perform(_ action: SchoolWebFlow.Action, in view: WKWebView) {
        switch action {
        case .show:
          page.loading = false
        case .load(let url):
          view.load(URLRequest(url: url))
        case .authenticate:
          let session = page.session
          let generation = session.generation
          pending = Task { [weak self, weak view] in
            let ticket = await session.webTicket()
            guard let self, let view, !Task.isCancelled, generation == session.generation else { return }
            if let request = ticket.flatMap(SchoolWeb.signIn(ticket:)) {
              view.load(request)
            } else {
              self.perform(self.flow.unavailable(), in: view)
            }
          }
        }
      }

      func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url else { page.loading = false; return }
        let action = flow.finished(url)
        if action == .show { firstRequest = false }
        if flow.authenticated && webView.configuration.websiteDataStore === page.session.webStore {
          page.session.webDidAuthenticate()
        }
        perform(action, in: webView)
      }

      func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                   decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == true {
          initialMethod = action.request.httpMethod ?? ""
          if initialMethod != "GET" { firstRequest = false }
        }
        decisionHandler(.allow)
      }

      // Open links intended for a new window in the same signed-in browser.
      func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                   for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
      }

      private func failed(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        page.loading = false
        page.problem = (error as? URLError).map { SchoolWeb.networkIssue($0).localizedDescription }
          ?? error.localizedDescription
      }
      func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error)
      { failed(error) }
      func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
      ) {
        let session = page.session
        guard firstRequest, !session.vpn.connected, let issue = error as? URLError,
              let target = issue.failingURL, target == page.url,
              session.vpn.mode.shouldRetry(target, method: initialMethod, error: issue.code)
        else { failed(error); return }
        firstRequest = false
        pending = Task { [weak self, weak webView] in
          let ready = await session.vpn.connect(session)
          guard let self, let webView, !Task.isCancelled else { return }
          if ready { webView.load(URLRequest(url: target)) }
          else { self.failed(error) }
        }
      }
    }
  }
}
