import FeedbackCoreObjC
import QuartzCore
import UIKit

/// Finds the password and one-time-code inputs inside web views before a capture
/// so capture can cover them in web views it doesn't cover whole: at Hide
/// nothing every web view, and at the other levels the ones the app opted out.
///
/// A short script runs in each such `WKWebView`, in its own content world (the page's scripts
/// can't see it or change what it calls), and lists the rects of `input[type=password]` and of
/// inputs whose `autocomplete` holds `current-password`, `new-password` or `one-time-code`, in the
/// top document, every same-origin frame and every open shadow root. In each of those documents it
/// also asks the shadow-root watch (`ShadowRootWatch`, a page-world script) for the fields inside
/// the closed shadow roots it kept. Capture then paints those rects like native password fields.
///
/// It fails closed: when the script can't run or answer within `timeout` (150 ms), JavaScript is
/// off (`preferences.javaScriptEnabled`, or the page's own scripts with `allowsContentJavaScript`:
/// the probe could still run in its own world, but such a page can hold a declarative closed shadow
/// root, which no script can see), the page is loading or zoomed with
/// `pageZoom`, the page has a visible frame the script can't read (cross-origin, sandboxed, a
/// plugin) or that is drawn transformed, a form-associated custom element that has a box has no open
/// shadow root (its fields may be in a closed one, which no script can see), a field is inside a
/// running CSS animation, the answer can't be read or is stale (`maxAnswerAge`), or the web view
/// (or a scroll area inside its page) scrolled, zoomed, moved or navigated since, the whole web view
/// is covered for that capture (`WebFieldScan.coverWhole`). So is it when a document's watch isn't
/// sure (too many closed roots, a declarative root a script inserted, a visible frame inside a
/// closed root, a field in an animation), when a document with it has a custom element not defined
/// yet (with a box and no open root), and when a document without the watch (loaded before it
/// was added) has a custom element with a box and no open shadow root. Without the watch, a closed
/// root on an element that isn't a custom element (a `div`) can't be seen and doesn't cover the
/// web view; with it, a closed root a page declares in its HTML is seen only on a custom element
/// that calls `attachInternals()`.
///
/// Main thread only. The wait is asynchronous: the main thread is free while the page answers.
/// WebKit isn't linked: the web view is reached through the Objective-C runtime, as
/// `PintivWebViews` finds it, so an app that never loads WebKit doesn't load it for pintiv.
@MainActor
enum WebFieldProbe {
    /// How long the pages have to answer, together.
    nonisolated static let timeout: TimeInterval = 0.15
    /// At most this many web views are asked per capture; any further one is covered whole.
    static let maxWebViews = 20
    /// At most this many field rects per web view; more and the web view is covered whole.
    static let maxFields = 200
    /// Points added around each field, so a field that moved a little since the answer stays
    /// covered.
    static let padding: CGFloat = 2
    /// An answer older than this when the probe ends (it waits for the slowest page) is stale: the
    /// page may have changed since, so its web view is covered whole.
    nonisolated static let maxAnswerAge: TimeInterval = 0.05

    /// The script. Internal so the tests can swap in one that throws or never answers in time.
    static var script = defaultScript

    /// Asks the page of each web view in `webViews` for its fields, all at once, and returns what
    /// each answered (or `coverWhole` for each one that didn't answer in time). `evaluator` runs the
    /// script; the tests give a fake one.
    static func scan(_ webViews: [UIView], timeout: TimeInterval = WebFieldProbe.timeout,
                     evaluator: WebScriptEvaluator) async -> WebFieldScans {
        guard !webViews.isEmpty else { return WebFieldScans() }
        let state = ScanState(webViews: webViews)
        let start = CACurrentMediaTime()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            state.continuation = continuation
            ask(webViews, state: state, timeout: timeout, evaluator: evaluator)
        }
        var scans = state.scans(staleBefore: CACurrentMediaTime() - maxAnswerAge)
        scans.wallMilliseconds = (CACurrentMediaTime() - start) * 1000
        scans.mainThreadMilliseconds = state.busy * 1000
        return scans
    }

    /// The part of `scan` before the wait: sends the script to each web view, or settles its
    /// answer at once, and sets the timeout. Kept out of line so `scan` stays small.
    @inline(never) @_optimize(size)
    private static func ask(_ webViews: [UIView], state: ScanState, timeout: TimeInterval,
                            evaluator: WebScriptEvaluator) {
        let busyStart = CACurrentMediaTime()
        for (index, webView) in webViews.enumerated() {
            if index >= maxWebViews {
                state.finish(index, .coverWhole(.tooManyWebViews))
                continue
            }
            // The shadow-root watch, added again if the app dropped it (for the pages loaded
            // from now on; the page on show answers whether it has it).
            ShadowRootWatch.install(in: webView)
            if let reason = precheck(webView) {
                state.finish(index, .coverWhole(reason))
                continue
            }
            guard let geometry = WebViewGeometry(of: webView) else {
                state.finish(index, .coverWhole(.noScrollView))
                continue
            }
            let started = evaluator.evaluate(script, in: webView) { [weak webView] answer in
                // WebKit calls back on the main thread; hop there anyway, so the state is only
                // ever touched on it.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        receive(answer, index: index, webView: webView, requestedAt: geometry, state: state)
                    }
                }
            }
            if !started { state.finish(index, .coverWhole(.scriptUnavailable)) }
        }
        state.busy += CACurrentMediaTime() - busyStart
        if !state.isDone {
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                MainActor.assumeIsolated { state.expire() }
            }
        }
    }

    /// Reads web view `index`'s answer, on the main thread.
    @inline(never)
    private static func receive(_ answer: Result<String, WebScriptError>, index: Int, webView: UIView?,
                                requestedAt geometry: WebViewGeometry, state: ScanState) {
        // An answer after the timeout (or a second one) is dropped unread.
        guard state.isOpen(index) else { return }
        let handleStart = CACurrentMediaTime()
        let scan = Self.scan(from: answer, webView: webView, requestedAt: geometry)
        state.finish(index, scan, at: CACurrentMediaTime())
        state.busy += CACurrentMediaTime() - handleStart
    }

    /// Why a web view is covered whole before the script is even sent, or nil to send it.
    @inline(never)
    static func precheck(_ webView: UIView) -> WebFieldScan.Reason? {
        if PintivWebViews.boolProperty(webView, "isLoading") != false { return .loading }
        if !PintivWebViews.isJavaScriptOn(webView) { return .javaScriptOff }
        // WebKit's page zoom scales the page apart from the scroll view's zoom: rects can't be
        // placed for sure.
        guard let pageZoom = PintivWebViews.pageZoom(of: webView), abs(pageZoom - 1) <= 0.0001 else { return .pageZoom }
        return nil
    }

    /// Reads the script's answer: the fields' rects, or `coverWhole` when the answer isn't a
    /// complete, valid list, or the web view moved, scrolled or zoomed while the page answered.
    static func scan(from answer: Result<String, WebScriptError>, webView: UIView?,
                     requestedAt geometry: WebViewGeometry) -> WebFieldScan {
        guard let webView else { return .coverWhole(.gone) }
        let json: String
        switch answer {
        case .success(let value): json = value
        case .failure(let error): return .coverWhole(error == .notAString ? .badAnswer : .scriptFailed)
        }
        guard let now = WebViewGeometry(of: webView), now.matches(geometry) else { return .coverWhole(.moved) }
        switch parse(json) {
        case .success(let rects): return .fields(rects, geometry: geometry)
        case .failure(let reason): return .coverWhole(reason)
        }
    }

    /// Parses `{"ok":true,"f":[x,y,w,h,...]}` (document CSS pixels). Anything else, a number that
    /// isn't finite, a negative size or more than `maxFields` rects is a failure.
    @_optimize(size)
    static func parse(_ json: String) -> Result<[CGRect], WebFieldScan.Reason> {
        guard json.utf8.count <= 64 * 1024, let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(.badAnswer)
        }
        guard object["ok"] as? Bool == true else {
            switch object["why"] as? String {
            case "frame": return .failure(.unreadableFrame)
            case "moving": return .failure(.moving)
            case "closed": return .failure(.closedRoot)
            case "many": return .failure(.tooManyFields)
            case "size": return .failure(.tooManyElements)
            case "nob": return .failure(.noRootWatch)
            case "roots": return .failure(.tooManyRoots)
            case "declared": return .failure(.declaredRoot)
            case "undef": return .failure(.undefinedElement)
            default: return .failure(.scriptFailed)
            }
        }
        guard let numbers = object["f"] as? [Any], numbers.count % 4 == 0 else { return .failure(.badAnswer) }
        guard numbers.count / 4 <= maxFields else { return .failure(.tooManyFields) }
        var values: [CGFloat] = []
        values.reserveCapacity(numbers.count)
        for number in numbers {
            // A JSON boolean bridges to NSNumber too: only real numbers count.
            guard let value = number as? NSNumber, CFGetTypeID(value) == CFNumberGetTypeID() else {
                return .failure(.badAnswer)
            }
            let double = value.doubleValue
            guard double.isFinite, abs(double) < 10_000_000 else { return .failure(.badAnswer) }
            values.append(CGFloat(double))
        }
        var rects: [CGRect] = []
        rects.reserveCapacity(values.count / 4)
        var index = 0
        while index < values.count {
            // Checked before the rect is made: CGRect's width and height are always positive.
            guard values[index + 2] >= 0, values[index + 3] >= 0 else { return .failure(.badAnswer) }
            rects.append(CGRect(x: values[index], y: values[index + 1], width: values[index + 2], height: values[index + 3]))
            index += 4
        }
        return .success(rects)
    }

    /// Where a field's rect (document CSS pixels) is in the web view's own coordinates now: scaled
    /// by the zoom into the scroll view's content, then converted, then padded. Nil when the web
    /// view has no scroll view any more.
    @inline(never)
    static func webViewRect(forDocumentRect rect: CGRect, in webView: UIView) -> CGRect? {
        guard let scrollView = PintivWebViews.scrollView(of: webView) else { return nil }
        let zoom = scrollView.zoomScale
        guard zoom.isFinite, zoom > 0 else { return nil }
        let content = WebFieldGeometry.contentRect(forDocumentRect: rect, zoomScale: zoom)
        return scrollView.convert(content, to: webView).insetBy(dx: -padding, dy: -padding)
    }

    /// The probe's script, with this launch's names for the shadow-root watch's question and answer.
    static let defaultScript = scriptTemplate
        .replacingOccurrences(of: "__QUESTION__", with: ShadowRootWatch.questionEvent)
        .replacingOccurrences(of: "__ANSWER__", with: ShadowRootWatch.answerEvent)

    /// The probe's script: an expression that evaluates to a JSON string. It never changes the page
    /// (the question to each document's shadow-root watch is a DOM event, sent and gone).
    ///
    /// The script has no comments and one space per level, since every byte of it ships in the
    /// app. What its parts do:
    /// - `closedFormControl`: a form-associated custom element (its class's formAssociated is
    ///   true; such an element also matches :enabled or :disabled, which a plain custom element
    ///   never does) with no open shadow root: its fields may be in a closed one, which no script
    ///   can see. The registry is the page's, read in this world; a getter that throws doesn't
    ///   count, the selector still does. Only one with no box at all (display:none, on it or above
    ///   it) draws nothing. A box of no size still counts: its closed root's content can overflow
    ///   it or be positioned outside it. display:contents has no box of its own but draws its
    ///   children.
    /// - `unwatchedCustom`: without the shadow-root watch in its document, a custom element with a
    ///   box and no open shadow root may hold fields in a closed one. An element that isn't a
    ///   custom element (a div, say) with a closed root isn't seen.
    /// - `askWatch`: asks the document's shadow-root watch (the page-world script that keeps its
    ///   closed shadow roots) for the fields inside them, in the document's viewport. A DOM event
    ///   goes out and the watch answers with another, at once; no answer: no watch in this
    ///   document (null). An answer that can't be read, or that isn't sure, fails.
    /// - `htmlDocument`: an HTML document (the watch isn't put in an SVG document an object or
    ///   embed shows).
    /// - `checkHidden`: a frame that draws nothing (hidden or of no size), and the frames inside
    ///   it: each same-origin one's watch is asked (its fields draw nothing, so they're dropped). A
    ///   frame of another origin can't reach this page's elements, so it's skipped.
    /// - `transformed`: a frame drawn scaled, rotated or zoomed: its inner rects can't be placed
    ///   for sure.
    /// - `scanRoot`: lists root's fields (and its frames' and shadow roots', and those its
    ///   document's watch knows in closed roots); returns whether it has any. watched: whether
    ///   root's document has the watch (a document is asked here; a shadow root is in its
    ///   document's). A same-origin frame without the watch in a document that has it fails
    ///   ('nob'): its realm's attachShadow isn't watched, and could make a closed root for the
    ///   page. With the watch, a custom element not defined yet (with a box and no open root) may
    ///   hold a closed root its HTML declared, which the watch can't see ('undef'). A frame that
    ///   draws nothing still has its watch read: one that isn't sure (a closed root whose host
    ///   left the frame) covers the web view, and so does a same-origin frame without the watch in
    ///   a document that has it. A field (or a frame or shadow host holding one) inside a running
    ///   CSS animation or transition moves between this answer and the screenshot ('moving').
    private static let scriptTemplate = #"""
    (function () {
     try {
      var SEL = 'input[type="password" i],input[autocomplete~="current-password" i],' +
       'input[autocomplete~="new-password" i],input[autocomplete~="one-time-code" i]';
      var MAX_FIELDS = 200, MAX_DEPTH = 8, MAX_ELEMENTS = 50000;
      var Q = '__QUESTION__', A = '__ANSWER__', HTML = 'http://www.w3.org/1999/xhtml';
      var WATCH_WHY = { many: 'many', moving: 'moving', frame: 'frame', size: 'size', roots: 'roots',
       declared: 'declared', undef: 'undef' };
      var out = [], seen = 0;
      function fail(why) { var e = new Error(why); e.pintiv = why; throw e; }
      function visible(r) { return r.width > 0 && r.height > 0; }
      function closedFormControl(el) {
       var name = el.localName;
       if (el.shadowRoot || name.indexOf('-') < 1) return false;
       var associated = false;
       try { associated = el.matches(':enabled,:disabled'); } catch (x) { associated = false; }
       if (!associated) {
        try {
         var def = window.customElements && customElements.get(name);
         associated = !!def && def.formAssociated === true;
        } catch (x) { associated = false; }
       }
       if (!associated) return false;
       if (el.getClientRects().length > 0) return true;
       return getComputedStyle(el).display === 'contents';
      }
      function unwatchedCustom(el) {
       if (el.shadowRoot || el.namespaceURI !== HTML || el.localName.indexOf('-') < 1) return false;
       if (el.getClientRects().length > 0) return true;
       return getComputedStyle(el).display === 'contents';
      }
      function askWatch(doc) {
       var answers = [];
       var listen = function (e) { answers.push(e.detail); };
       doc.addEventListener(A, listen, true);
       try { doc.dispatchEvent(new CustomEvent(Q)); } finally { doc.removeEventListener(A, listen, true); }
       if (!answers.length) return null;
       var rects = [];
       for (var i = 0; i < answers.length && i < 4; i++) {
        if (typeof answers[i] !== 'string' || answers[i].length > 65536) fail('error');
        var o = JSON.parse(answers[i]);
        if (!o || typeof o !== 'object') fail('error');
        if (o.why !== undefined) fail(WATCH_WHY[o.why] || 'error');
        var f = o.f;
        if (!Array.isArray(f) || f.length % 4 !== 0) fail('error');
        for (var k = 0; k < f.length; k++) {
         if (typeof f[k] !== 'number' || !isFinite(f[k])) fail('error');
         rects.push(f[k]);
        }
       }
       if (answers.length > 4) fail('error');
       return rects;
      }
      function htmlDocument(doc) { return !!doc.documentElement && doc.documentElement.namespaceURI === HTML; }
      function checkHidden(el, depth, parentWatched) {
       var tag = el.localName;
       if (tag !== 'iframe' && tag !== 'frame' && tag !== 'object' && tag !== 'embed') return;
       var doc = null;
       try { doc = el.contentDocument || (el.getSVGDocument && el.getSVGDocument()); } catch (x) { doc = null; }
       if (!doc || !doc.documentElement) return;
       if (depth > MAX_DEPTH) fail('frame');
       var known = askWatch(doc);
       if (known === null && parentWatched && htmlDocument(doc)) fail('nob');
       var inner = doc.querySelectorAll('iframe,frame,object,embed');
       seen += inner.length;
       if (seen > MAX_ELEMENTS) fail('size');
       for (var i = 0; i < inner.length; i++) checkHidden(inner[i], depth + 1, known !== null);
      }
      function transformed(el) {
       for (var n = el, k = 0; n && n.nodeType === 1 && k < 64; n = n.parentElement, k++) {
        var st = getComputedStyle(n);
        if ((st.transform && st.transform !== 'none') || (st.zoom && st.zoom !== '1' && st.zoom !== 'normal')) return true;
       }
       return false;
      }
      function scanRoot(root, dx, dy, depth, watched) {
       var anchors = [], found = false;
       if (root.nodeType === 9) {
        var known = askWatch(root);
        if (known === null && watched && htmlDocument(root)) fail('nob');
        watched = known !== null;
        for (var w = 0; known && w < known.length; w += 4) {
         if (known[w + 2] <= 0 || known[w + 3] <= 0) continue;
         if (out.length / 4 >= MAX_FIELDS) fail('many');
         out.push(known[w] + dx, known[w + 1] + dy, known[w + 2], known[w + 3]);
         found = true;
        }
       }
       var fields = root.querySelectorAll(SEL);
       for (var i = 0; i < fields.length; i++) {
        var r = fields[i].getBoundingClientRect();
        if (!visible(r)) continue;
        if (out.length / 4 >= MAX_FIELDS) fail('many');
        out.push(r.left + dx, r.top + dy, r.width, r.height);
        anchors.push(fields[i]);
       }
       var all = root.querySelectorAll('*');
       seen += all.length;
       if (seen > MAX_ELEMENTS) fail('size');
       for (var j = 0; j < all.length; j++) {
        var el = all[j];
        if (el.shadowRoot && scanRoot(el.shadowRoot, dx, dy, depth, watched)) anchors.push(el);
        if (closedFormControl(el)) fail('closed');
        if (!watched && unwatchedCustom(el)) fail('nob');
        if (watched && unwatchedCustom(el) && !el.matches(':defined')) fail('undef');
        var tag = el.localName;
        if (tag === 'iframe' || tag === 'frame' || tag === 'object' || tag === 'embed' || tag === 'portal') {
         var fr = el.getBoundingClientRect();
         if (!visible(fr)) { checkHidden(el, depth + 1, watched); continue; }
         if (depth >= MAX_DEPTH) fail('frame');
         var doc = null;
         try { doc = el.contentDocument || (el.getSVGDocument && el.getSVGDocument()); } catch (x) { doc = null; }
         if (!doc || !doc.documentElement) fail('frame');
         if (Math.abs(fr.width - el.offsetWidth) > 0.5 || Math.abs(fr.height - el.offsetHeight) > 0.5 ||
           transformed(el)) fail('frame');
         var cs = getComputedStyle(el);
         var ox = fr.left + el.clientLeft + (parseFloat(cs.paddingLeft) || 0);
         var oy = fr.top + el.clientTop + (parseFloat(cs.paddingTop) || 0);
         if (scanRoot(doc, dx + ox, dy + oy, depth + 1, watched)) anchors.push(el);
        }
       }
       if (anchors.length && root.getAnimations) {
        var anims = root.getAnimations();
        for (var a = 0; a < anims.length; a++) {
         if (anims[a].playState !== 'running' && !anims[a].pending) continue;
         var t = anims[a].effect && anims[a].effect.target;
         if (!t || !t.contains) continue;
         for (var m = 0; m < anchors.length; m++) {
          if (t === anchors[m] || t.contains(anchors[m])) fail('moving');
         }
        }
       }
       return found || anchors.length > 0;
      }
      if (!document.documentElement) return JSON.stringify({ ok: true, f: [] });
      scanRoot(document, window.scrollX || 0, window.scrollY || 0, 0, false);
      return JSON.stringify({ ok: true, f: out });
     } catch (e) {
      return JSON.stringify({ ok: false, why: (e && e.pintiv) || 'error' });
     }
    })()
    """#
}

/// Pure geometry of the probe, unit tested.
enum WebFieldGeometry {
    /// A rect in document CSS pixels in the web view's scroll-view content coordinates: WebKit
    /// draws the document scaled by the scroll view's zoom scale, from the content's origin.
    static func contentRect(forDocumentRect rect: CGRect, zoomScale: CGFloat) -> CGRect {
        CGRect(x: rect.minX * zoomScale, y: rect.minY * zoomScale,
               width: rect.width * zoomScale, height: rect.height * zoomScale)
    }
}

/// Where a web view's scroll view was, to tell whether it moved between the question and the
/// capture.
struct WebViewGeometry: Equatable {
    var contentOffset: CGPoint
    var zoomScale: CGFloat
    var boundsSize: CGSize
    var isMoving: Bool
    /// The page's URL, so a page that navigated since the answer isn't matched.
    var url: String?
    /// The content offsets of the scroll views inside the page (WebKit's own, for `overflow`
    /// scrolling areas), in walk order.
    var innerOffsets: [CGPoint] = []
    /// False when the walk for inner scroll views stopped at its cap: then it never matches.
    var isComplete = true

    /// At most this many views are walked inside a web view for its inner scroll views.
    static let innerWalkLimit = 2_000

    init(contentOffset: CGPoint, zoomScale: CGFloat, boundsSize: CGSize, isMoving: Bool = false, url: String? = nil) {
        self.contentOffset = contentOffset
        self.zoomScale = zoomScale
        self.boundsSize = boundsSize
        self.isMoving = isMoving
        self.url = url
    }

    /// The web view's geometry now, or nil when it has no scroll view.
    @MainActor
    @inline(never)
    init?(of webView: UIView) {
        guard let scrollView = PintivWebViews.scrollView(of: webView) else { return nil }
        self.init(contentOffset: scrollView.contentOffset, zoomScale: scrollView.zoomScale,
                  boundsSize: webView.bounds.size, isMoving: Self.isMoving(scrollView),
                  url: (PintivWebViews.objectProperty(webView, "URL") as? NSURL)?.absoluteString)
        // The page's own scroll areas: where each is, and whether one is moving.
        var stack = scrollView.subviews
        stack.reverse()
        var visited = 0
        while let view = stack.popLast() {
            visited += 1
            if visited > Self.innerWalkLimit {
                isComplete = false
                break
            }
            if let inner = view as? UIScrollView {
                innerOffsets.append(inner.contentOffset)
                if Self.isMoving(inner) { isMoving = true }
            }
            stack.append(contentsOf: view.subviews.reversed())
        }
    }

    @MainActor
    private static func isMoving(_ scrollView: UIScrollView) -> Bool {
        scrollView.isDragging || scrollView.isDecelerating || scrollView.isZooming ||
            scrollView.isZoomBouncing || scrollView.isTracking
    }

    /// The same place, to within a quarter point, the same page, and still: a moving one (or one
    /// whose inner walk was cut short) never matches.
    func matches(_ other: WebViewGeometry) -> Bool {
        guard !isMoving, !other.isMoving, isComplete, other.isComplete, url == other.url,
              innerOffsets.count == other.innerOffsets.count else { return false }
        let close: (CGFloat, CGFloat) -> Bool = { $0.isFinite && $1.isFinite && abs($0 - $1) <= 0.25 }
        for (mine, theirs) in zip(innerOffsets, other.innerOffsets) where !(close(mine.x, theirs.x) && close(mine.y, theirs.y)) {
            return false
        }
        return close(contentOffset.x, other.contentOffset.x) && close(contentOffset.y, other.contentOffset.y) &&
            close(boundsSize.width, other.boundsSize.width) && close(boundsSize.height, other.boundsSize.height) &&
            zoomScale.isFinite && other.zoomScale.isFinite && abs(zoomScale - other.zoomScale) <= 0.0001
    }
}

/// What the probe found in one web view.
enum WebFieldScan: Equatable {
    /// The fields' rects, in document CSS pixels, and where the scroll view was when the page
    /// answered. Capture covers them, or the whole web view if it has moved since.
    ///
    /// Boxed (`indirect`), so the enum is one pointer wide and cheap to copy.
    indirect case fields([CGRect], geometry: WebViewGeometry)
    /// Cover the whole web view for this capture.
    case coverWhole(Reason)

    enum Reason: Equatable, Error {
        case timedOut, scriptFailed, scriptUnavailable, badAnswer, unreadableFrame, tooManyFields
        case tooManyWebViews, javaScriptOff, loading, noScrollView, moved, gone, notScanned
        case pageZoom, moving, stale, closedRoot, tooManyElements
        /// A document without the shadow-root watch held a custom element with a box and no open
        /// shadow root.
        case noRootWatch
        /// The watch kept as many closed roots as it may (`ShadowRootWatch.maxRoots`) and saw more.
        case tooManyRoots
        /// A script inserted a declarative shadow root, which the watch can't see.
        case declaredRoot
        /// A document with the watch held a custom element not defined yet, with a box and no open
        /// shadow root: its HTML may have declared a closed root, which the watch can't see.
        case undefinedElement

        /// `reason` on the usage event `webViewCoveredWhole` (the spec's list), or nil for a reason
        /// it doesn't count: too many web views, fields, elements or closed roots, the web view
        /// moved, animated, went away or its answer went stale. A declarative shadow root a script
        /// inserted, and a custom element not defined yet in a document with the watch, count as
        /// `closed_root`.
        package var usageReason: String? {
            switch self {
            case .timedOut: return "timeout"
            case .scriptFailed, .scriptUnavailable, .badAnswer: return "script_error"
            case .javaScriptOff: return "js_off"
            case .loading: return "loading"
            case .pageZoom: return "zoom"
            case .unreadableFrame: return "frame"
            case .closedRoot, .declaredRoot, .undefinedElement: return "closed_root"
            case .noRootWatch: return "no_root_watch"
            case .tooManyFields, .tooManyElements, .tooManyRoots, .tooManyWebViews, .noScrollView, .moved, .gone,
                 .notScanned, .moving, .stale:
                return nil
            }
        }
    }
}

/// The probe's answers for one capture, by web view (held weakly: a web view freed since is
/// never matched by another at the same address).
struct WebFieldScans {
    private struct Entry {
        weak var webView: UIView?
        let scan: WebFieldScan
    }

    private var entries: [Entry] = []
    /// The time from the question to the last answer (the main thread is free meanwhile).
    var wallMilliseconds: Double = 0
    /// The probe's own time on the main thread: sending the script and reading the answers.
    var mainThreadMilliseconds: Double = 0

    init() {}

    @_optimize(size)
    mutating func set(_ scan: WebFieldScan, for webView: UIView) {
        entries.removeAll { $0.webView == nil || $0.webView === webView }
        entries.append(Entry(webView: webView, scan: scan))
    }

    /// The answer for `webView`, or `coverWhole(.notScanned)` when it wasn't asked.
    func scan(for webView: UIView) -> WebFieldScan {
        entries.first { $0.webView === webView }?.scan ?? .coverWhole(.notScanned)
    }

    var count: Int { entries.count }
}

/// The probe's in-flight state: an answer slot per web view, and the continuation, resumed once.
/// Touched on the main thread only.
@MainActor
private final class ScanState {
    let webViews: [Weak]
    var results: [WebFieldScan?]
    /// When each answer was read, for `staleBefore`.
    var answeredAt: [CFTimeInterval?]
    var continuation: CheckedContinuation<Void, Never>?
    var busy: CFTimeInterval = 0

    struct Weak {
        weak var view: UIView?
    }

    @_optimize(size)
    init(webViews: [UIView]) {
        self.webViews = webViews.map { Weak(view: $0) }
        results = Array(repeating: nil, count: webViews.count)
        answeredAt = Array(repeating: nil, count: webViews.count)
    }

    var isDone: Bool { !results.contains { $0 == nil } }

    /// Whether `index` still waits for its answer.
    @inline(never)
    func isOpen(_ index: Int) -> Bool { results.indices.contains(index) && results[index] == nil }

    @inline(never)
    func finish(_ index: Int, _ scan: WebFieldScan, at time: CFTimeInterval? = nil) {
        guard isOpen(index) else { return }
        results[index] = scan
        answeredAt[index] = time
        if isDone { resume() }
    }

    @inline(never)
    @_optimize(size)
    func expire() {
        for index in results.indices where results[index] == nil {
            results[index] = .coverWhole(.timedOut)
        }
        resume()
    }

    private func resume() {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume()
    }

    /// The answers, with each list of fields read before `staleBefore` turned into `coverWhole`.
    @_optimize(size)
    func scans(staleBefore: CFTimeInterval) -> WebFieldScans {
        var scans = WebFieldScans()
        for (index, entry) in webViews.enumerated() {
            guard let view = entry.view else { continue }
            var scan = results[index] ?? .coverWhole(.timedOut)
            if case .fields = scan, (answeredAt[index] ?? -.infinity) < staleBefore { scan = .coverWhole(.stale) }
            scans.set(scan, for: view)
        }
        return scans
    }
}

/// Why the script gave no string.
enum WebScriptError: Error, Equatable {
    case failed
    case notAString
}

/// Runs a script in a web view and calls back once with its string result. The live one goes
/// through the Objective-C runtime; the tests give fakes.
@MainActor
protocol WebScriptEvaluator {
    /// Sends `script`; returns false when it couldn't be sent (then `completion` is never called).
    func evaluate(_ script: String, in webView: UIView,
                  completion: @escaping (Result<String, WebScriptError>) -> Void) -> Bool
}

/// `WKWebView.evaluateJavaScript(_:in:in:completionHandler:)` in the default client content world,
/// called through the runtime (WebKit isn't linked), with any Objective-C exception caught.
struct RuntimeWebScriptEvaluator: WebScriptEvaluator {
    private typealias Completion = @convention(block) (AnyObject?, NSError?) -> Void
    private typealias Evaluate = @convention(c) (AnyObject, Selector, NSString, AnyObject?, AnyObject, Completion) -> Void

    @_optimize(size)
    func evaluate(_ script: String, in webView: UIView,
                  completion: @escaping (Result<String, WebScriptError>) -> Void) -> Bool {
        let selector = NSSelectorFromString("evaluateJavaScript:inFrame:inContentWorld:completionHandler:")
        guard PintivWebViews.isWebView(webView), webView.responds(to: selector),
              let world = PintivWebViews.defaultClientWorld() else { return false }
        let implementation = webView.method(for: selector)
        guard implementation != nil else { return false }
        let evaluate = unsafeBitCast(implementation, to: Evaluate.self)
        let block: Completion = { result, error in
            if error != nil { return completion(.failure(.failed)) }
            guard let string = result as? String else { return completion(.failure(.notAString)) }
            completion(.success(string))
        }
        return PNTVPerformGuarded {
            evaluate(webView, selector, script as NSString, nil, world, block)
        }
    }
}

extension PintivWebViews {
    /// The web view's `scrollView`, through the runtime.
    @inline(never)
    static func scrollView(of webView: UIView) -> UIScrollView? {
        let selector = NSSelectorFromString("scrollView")
        guard isWebView(webView), webView.responds(to: selector) else { return nil }
        return webView.perform(selector)?.takeUnretainedValue() as? UIScrollView
    }

    /// `WKWebView.pageZoom` (iOS 14 and later), or nil when it can't be read.
    @inline(never)
    static func pageZoom(of webView: UIView) -> CGFloat? {
        guard webView.responds(to: NSSelectorFromString("pageZoom")) else { return nil }
        var value: CGFloat?
        _ = PNTVPerformGuarded {
            value = (webView.value(forKey: "pageZoom") as? NSNumber).map { CGFloat($0.doubleValue) }
        }
        return value
    }

    /// `WKContentWorld.defaultClient`: a world of the app's own, apart from the page's scripts.
    static func defaultClientWorld() -> AnyObject? {
        let selector = NSSelectorFromString("defaultClientWorld")
        guard let worldClass = NSClassFromString("WKContentWorld") as? NSObject.Type,
              worldClass.responds(to: selector) else { return nil }
        return worldClass.perform(selector)?.takeUnretainedValue()
    }

    /// A Boolean property of `object` read through key-value coding, only when the object has its
    /// getter (so no undefined-key exception); nil otherwise.
    @inline(never)
    static func boolProperty(_ object: NSObject, _ getter: String) -> Bool? {
        guard object.responds(to: NSSelectorFromString(getter)) else { return nil }
        var value: Bool?
        _ = PNTVPerformGuarded {
            value = (object.value(forKey: getter) as? NSNumber)?.boolValue
        }
        return value
    }

    /// An object property of `object` through its getter, or nil.
    @inline(never)
    static func objectProperty(_ object: NSObject, _ getter: String) -> NSObject? {
        let selector = NSSelectorFromString(getter)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? NSObject
    }

    /// Whether the web view runs JavaScript: `configuration.preferences.javaScriptEnabled` and
    /// `configuration.defaultWebpagePreferences.allowsContentJavaScript` both on. The probe's own
    /// world would still run with the second off, but a page without scripts can declare a closed
    /// shadow root in its HTML (`<template shadowrootmode="closed">`), which no script can see and
    /// the form-associated check can't catch: such a page is covered whole. Anything that can't be
    /// read counts as off. Scripts turned off for one navigation (the `WKWebpagePreferences` a
    /// navigation delegate hands back) can't be read from the web view, and aren't seen.
    @inline(never)
    static func isJavaScriptOn(_ webView: UIView) -> Bool {
        guard let configuration = objectProperty(webView, "configuration") else { return false }
        if let preferences = objectProperty(configuration, "preferences"),
           boolProperty(preferences, "javaScriptEnabled") == false {
            return false
        }
        guard let pagePreferences = objectProperty(configuration, "defaultWebpagePreferences"),
              boolProperty(pagePreferences, "allowsContentJavaScript") == true else { return false }
        return true
    }
}
