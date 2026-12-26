import WebKit

/// Records the microphone through getUserMedia in a hidden web view. iOS gives a keyboard
/// extension no microphone of its own, but the web content process can record when the keyboard
/// has Full Access and the app has the microphone permission.
final class WebMicrophone: NSObject {
    enum Event {
        case started(sampleRate: Double)
        /// Mono 16-bit samples at the rate of `started`: 1,024 at a time, and fewer in the last
        /// message before `stopped`.
        case samples(Data)
        case failed(Failure)
        /// The web view let the microphone go after `stop()`. The samples that it took before
        /// came first.
        case stopped
    }

    enum Failure: Error {
        case denied
        /// A call, another app or the end of the web content process took the microphone.
        case interrupted
        case unavailable
    }

    var onEvent: ((Event) -> Void)?

    private enum Phase {
        case idle
        case recording
        /// Waits for the page to let the microphone go.
        case stopping
    }

    private let webView: WKWebView
    private var isLoaded = false
    /// Every start gets a new number, so that the page's late messages from an earlier recording
    /// are dropped.
    private var recording = 0
    private var phase = Phase.idle

    init(host: UIView) {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
        super.init()
        configuration.userContentController.add(MessageRelay(self), name: "microphone")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        host.insertSubview(webView, at: 0)
        load()
    }

    func start() {
        recording += 1
        phase = .recording
        if isLoaded {
            webView.evaluateJavaScript("start(\(recording))")
        }
    }

    func stop() {
        guard phase == .recording else { return }
        phase = .stopping
        if isLoaded {
            webView.evaluateJavaScript("stop(\(recording))")
        } else {
            finishStopping()
        }
    }

    private func load() {
        isLoaded = false
        webView.loadHTMLString(Self.page, baseURL: URL(string: "https://keyboard.suniye.app/"))
    }

    fileprivate func receive(_ body: Any) {
        guard let message = body as? [String: Any],
              message["id"] as? Int == recording,
              let type = message["type"] as? String
        else { return }
        switch type {
        case "samples":
            guard phase != .idle, let text = message["data"] as? String, let data = Data(base64Encoded: text) else { return }
            onEvent?(.samples(data))
        case "started":
            guard phase == .recording else { return }
            if let rate = message["rate"] as? Double {
                onEvent?(.started(sampleRate: rate))
            } else {
                fail(.unavailable)
            }
        case "stopped":
            guard phase == .stopping else { return }
            finishStopping()
        case "interrupted":
            fail(.interrupted)
        case "failed":
            fail(message["name"] as? String == "NotAllowedError" ? .denied : .unavailable)
        default:
            break
        }
    }

    private func finishStopping() {
        phase = .idle
        onEvent?(.stopped)
    }

    /// Also stops the page, which has already let the microphone go when the failure came from it.
    private func fail(_ failure: Failure) {
        guard phase == .recording else { return }
        phase = .idle
        if isLoaded {
            webView.evaluateJavaScript("stop(\(recording))")
        }
        onEvent?(.failed(failure))
    }

    /// The page keeps each start and stop apart by the number that Swift gives it. The audio
    /// worklet turns the samples to 16-bit and sends 1,024 at a time. At a stop it sends the
    /// samples that it holds, and then the page lets the microphone go. A context that does not
    /// run never answers, so the stop waits for the worklet for 100 ms at most.
    private static let page = """
    <!doctype html><meta charset="utf-8"><style>html { background: transparent; }</style><script>
    const post = (message) => webkit.messageHandlers.microphone.postMessage(message);
    const processor = URL.createObjectURL(new Blob([`
    registerProcessor("tap", class extends AudioWorkletProcessor {
      constructor() {
        super();
        this.chunk = new Int16Array(1024);
        this.filled = 0;
        this.port.onmessage = () => {
          if (this.filled > 0) this.port.postMessage(this.chunk.slice(0, this.filled).buffer);
          this.filled = 0;
          this.port.postMessage("flushed");
        };
      }
      process(inputs) {
        const samples = inputs[0][0];
        if (samples) {
          for (let i = 0; i < samples.length; i++) {
            const s = Math.max(-1, Math.min(1, samples[i]));
            this.chunk[this.filled++] = s < 0 ? s * 32768 : s * 32767;
            if (this.filled === this.chunk.length) {
              this.port.postMessage(this.chunk.buffer, [this.chunk.buffer]);
              this.chunk = new Int16Array(1024);
              this.filled = 0;
            }
          }
        }
        return true;
      }
    });`], { type: "text/javascript" }));
    let current = 0, stream = null, context = null, tap = null, stopping = 0;

    function encode(buffer) {
      const bytes = new Uint8Array(buffer);
      let binary = "";
      for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
      return btoa(binary);
    }

    function release() {
      if (stream) stream.getTracks().forEach((track) => track.stop());
      if (context) context.close();
      stream = null;
      context = null;
      tap = null;
    }

    function interrupted(id) {
      if (current !== id) return;
      current = 0;
      release();
      post({ type: "interrupted", id });
    }

    async function start(id) {
      release();
      current = id;
      try {
        const opened = await navigator.mediaDevices.getUserMedia({
          audio: { channelCount: 1, echoCancellation: false, noiseSuppression: false, autoGainControl: false }
        });
        if (current !== id) { opened.getTracks().forEach((track) => track.stop()); return; }
        stream = opened;
        context = new AudioContext();
        await context.audioWorklet.addModule(processor);
        if (current !== id) return;
        tap = new AudioWorkletNode(context, "tap", { numberOfInputs: 1, numberOfOutputs: 1, outputChannelCount: [1] });
        tap.port.onmessage = (event) => {
          if (event.data === "flushed") finishStop(id);
          else if (current === id) post({ type: "samples", id, data: encode(event.data) });
        };
        context.createMediaStreamSource(stream).connect(tap).connect(context.destination);
        stream.getAudioTracks()[0].onended = () => interrupted(id);
        context.onstatechange = () => { if (context && context.state === "interrupted") interrupted(id); };
        await context.resume();
        if (current === id) post({ type: "started", id, rate: context.sampleRate });
      } catch (error) {
        if (current !== id) return;
        current = 0;
        release();
        post({ type: "failed", id, name: error.name });
      }
    }

    function stop(id) {
      stopping = id;
      if (current === id && tap) {
        tap.port.postMessage("flush");
        setTimeout(() => finishStop(id), 100);
      } else {
        finishStop(id);
      }
    }

    function finishStop(id) {
      if (stopping !== id) return;
      stopping = 0;
      if (current === id) {
        current = 0;
        release();
      }
      post({ type: "stopped", id });
    }
    </script>
    """
}

extension WebMicrophone: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        if phase == .recording {
            webView.evaluateJavaScript("start(\(recording))")
        }
    }

    /// The microphone went away with the page.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoaded = false
        if phase == .stopping {
            finishStopping()
        } else {
            fail(.interrupted)
        }
        load()
    }

    func webView(
        _ webView: WKWebView,
        decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo,
        type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        type == .microphone ? .grant : .deny
    }
}

/// The user content controller keeps its handler alive, so the handler holds the microphone weakly.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    private weak var microphone: WebMicrophone?

    init(_ microphone: WebMicrophone) {
        self.microphone = microphone
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        microphone?.receive(message.body)
    }
}
