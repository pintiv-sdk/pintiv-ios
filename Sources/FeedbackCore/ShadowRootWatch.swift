import FeedbackCoreObjC
import UIKit

/// The shadow-root watch: a short script WebKit runs at the start of every document (top and
/// frames) of a web view, in the page's own world, so that `WebFieldProbe` can find password and
/// one-time-code inputs inside closed shadow roots, which no other script can see.
///
/// It wraps `Element.prototype.attachShadow` (and `attachInternals`, which hands a custom element
/// its declared shadow root) and keeps each closed root it sees, weakly and up to `maxRoots`. When
/// the probe asks (a DOM event of this launch's own name, sent from the probe's content world, and
/// answered at once by another), it lists the rects of those roots' fields: the fields' own boxes,
/// never their hosts' (a field can draw outside its host). Where it can't be sure it answers so, and
/// the probe covers the whole web view: more closed roots than it keeps, a declarative shadow root
/// a script inserted (`setHTMLUnsafe`, `parseHTMLUnsafe`, `document.write`), a visible frame inside
/// a closed root, a kept root whose host moved to another document, a field in a running animation,
/// or a custom element not defined yet that may hold a declared closed root. A closed root made
/// with another document's `attachShadow` (a frame's) is handed to the watch of its host's
/// document, and every frame's watch registers the roots it keeps with the top-most same-origin
/// document's watch, which covers the web view if one's host leaves its frame's document (even a
/// frame that is hidden or was removed). Each answer comes from the watch of the probed
/// document. It never changes the page: no attribute, no element, nothing the page's scripts can
/// read but the wrapped functions themselves.
///
/// A document loaded before the watch was added to its web view has no watch: there the probe
/// falls back to covering the whole web view for any custom element with a box and no open shadow
/// root (an element that isn't a custom element, such as a `div`, with a closed root isn't seen).
///
/// It is added to a web view's `WKUserContentController` when feedback first opens in a launch
/// (each web view in the app's windows then), at each probe (an app can drop user scripts, as
/// react-native-webview does when its props change), and by `Pintiv.prepareWebView(_:)`, which an
/// app calls when it creates a web view so its pages have the watch from their first load. Once per
/// controller: web views that share a controller share the script. WebKit isn't linked: everything
/// goes through the Objective-C runtime, with any exception caught. Main thread only.
@MainActor
package enum ShadowRootWatch {
    /// At most this many closed roots kept per document; one more and the document's answer is
    /// "too many roots" (the whole web view is covered) until it is reloaded.
    nonisolated static let maxRoots = 1_000
    /// At most this many web views get the watch per walk of the windows.
    static let maxWebViewsPerWalk = 20
    /// At most this many views are looked at per walk of the windows.
    static let maxViewsPerWalk = 5_000

    /// This launch's own name for the probe's question and the watch's answer: random, so a page
    /// can't guess it.
    nonisolated static let token: String = {
        var generator = SystemRandomNumberGenerator()
        return String(generator.next() as UInt64, radix: 16) + String(generator.next() as UInt64, radix: 16)
    }()

    /// The DOM event the probe sends to ask a document's watch.
    nonisolated static var questionEvent: String { "pintiv-\(token)-q" }
    /// The DOM event the watch answers with: its `detail` is a JSON string.
    nonisolated static var answerEvent: String { "pintiv-\(token)-a" }
    /// The DOM event one document's watch hands another a closed root with (made with the first
    /// one's `attachShadow` for an element of the second).
    nonisolated static var keepEvent: String { "pintiv-\(token)-k" }
    /// The DOM event a frame's watch registers each closed root it kept with, at the top-most
    /// same-origin document's watch (which covers the web view if its host leaves that frame).
    nonisolated static var registerEvent: String { "pintiv-\(token)-r" }
    /// The DOM event a page asks its opener's watch with whether one of the opener's closed roots
    /// now has its host in that page (moved there after `window.open`).
    nonisolated static var openerEvent: String { "pintiv-\(token)-o" }

    /// Whether feedback has opened in this launch (then every web view found gets the watch).
    private(set) static var openedOnce = false

    /// When feedback first opens in this launch: the watch for each web view in `windows`. Later
    /// opens do nothing here (the probe adds it to each web view it asks).
    /// `windows`: the app's own windows (nil: those of its window scenes, pintiv's left out).
    package static func feedbackOpened(windows: [UIWindow]? = nil) {
        guard !openedOnce else { return }
        openedOnce = true
        install(inWebViewsOf: windows ?? appWindows())
    }

    /// The windows of the app's own window scenes, without the ones left out of capture (pintiv's).
    @_optimize(size)
    static func appWindows() -> [UIWindow] {
        var windows: [UIWindow] = []
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes
        where scene.session.role == .windowApplication {
            for window in scene.windows where !window.pintivExcludedFromCapture { windows.append(window) }
        }
        return windows
    }

    /// For the tests: as at launch, before feedback first opened.
    static func resetOpenedOnce() { openedOnce = false }

    /// Adds the watch to the web views in `windows` (hidden ones included), bounded by
    /// `maxViewsPerWalk` and `maxWebViewsPerWalk`. Returns how many web views were found.
    @discardableResult
    @_optimize(size)
    static func install(inWebViewsOf windows: [UIWindow]) -> Int {
        guard NSClassFromString("WKWebView") != nil else { return 0 }
        var stack: [UIView] = windows
        stack.reverse()
        var visited = 0, found = 0
        while let view = stack.popLast(), visited < maxViewsPerWalk, found < maxWebViewsPerWalk {
            visited += 1
            if PintivWebViews.isWebView(view) {
                found += 1
                install(in: view)
                continue // a web view's own subviews are WebKit's
            }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found
    }

    /// What `install(in:)` did.
    package enum InstallResult: Equatable {
        /// The web view's controller already had the watch.
        case present
        /// The watch was added: pages loaded from now on have it.
        case added
        /// Not a web view, or its controller couldn't be reached or take the script.
        case unavailable
    }

    /// Adds the watch to `webView`'s user content controller unless it is already there.
    @discardableResult
    @inline(never)
    package static func install(in webView: UIView) -> InstallResult {
        guard PintivWebViews.isWebView(webView),
              let configuration = PintivWebViews.objectProperty(webView, "configuration"),
              let controller = PintivWebViews.objectProperty(configuration, "userContentController") else {
            return .unavailable
        }
        return install(in: controller)
    }

    /// Adds the watch to `controller` (a `WKUserContentController`) unless it is already there.
    @_optimize(size)
    package static func install(in controller: NSObject) -> InstallResult {
        if hasWatch(controller) { return .present }
        guard let script = makeUserScript() else { return .unavailable }
        let selector = NSSelectorFromString("addUserScript:")
        guard controller.responds(to: selector) else { return .unavailable }
        let added = PNTVPerformGuarded { _ = controller.perform(selector, with: script) }
        return added && hasWatch(controller) ? .added : .unavailable
    }

    /// Whether `controller`'s user scripts hold this launch's watch.
    @_optimize(size)
    package static func hasWatch(_ controller: NSObject) -> Bool {
        guard let scripts = PintivWebViews.objectProperty(controller, "userScripts") as? NSArray else { return false }
        let source = userScriptSource as NSString
        // A handful of scripts in practice. From the end: an added script goes last.
        for case let script as NSObject in scripts.reversed() {
            if let other = PintivWebViews.objectProperty(script, "source") as? NSString, other.isEqual(to: source as String) {
                return true
            }
        }
        return false
    }

    /// A `WKUserScript` of `userScriptSource`, at document start, in every frame, in the page's
    /// content world; nil when WebKit's classes or initialiser can't be found.
    private static func makeUserScript() -> NSObject? {
        guard let world = pageWorld() else { return nil }
        return PNTVMakeUserScript(userScriptSource, world) as? NSObject
    }

    /// `WKContentWorld.pageWorld`: the page's own scripts' world, where its shadow roots are made.
    private static func pageWorld() -> AnyObject? {
        let selector = NSSelectorFromString("pageWorld")
        guard let worldClass = NSClassFromString("WKContentWorld") as? NSObject.Type,
              worldClass.responds(to: selector) else { return nil }
        return worldClass.perform(selector)?.takeUnretainedValue()
    }

    /// The watch's script, with this launch's event names.
    nonisolated static let userScriptSource: String = userScriptTemplate
        .replacingOccurrences(of: "__QUESTION__", with: questionEvent)
        .replacingOccurrences(of: "__ANSWER__", with: answerEvent)
        .replacingOccurrences(of: "__KEEP__", with: keepEvent)
        .replacingOccurrences(of: "__REGISTER__", with: registerEvent)
        .replacingOccurrences(of: "__OPENER__", with: openerEvent)
        .replacingOccurrences(of: "__MAX_ROOTS__", with: String(maxRoots))

    /// The watch. Everything it calls later is read once here, at the document's start, before
    /// the page's own scripts run, so a page that replaces a DOM function later doesn't change what
    /// the watch sees. Any error is caught: the page never sees one from it, and the watch then
    /// answers "error" (the whole web view is covered).
    ///
    /// The script has no comments and one space per level, since every byte of it ships in the
    /// app. What its parts do:
    /// - `registered`: every closed root kept by a frame's watch, registered with the top-most
    ///   same-origin document's watch: a host that later leaves its document (into this one, a
    ///   sibling frame, or after its frame was hidden or removed) is seen here even when that frame
    ///   isn't read.
    /// - `topWindow`: the top document when it is this frame's origin (even through frames of
    ///   another origin between them), else the highest ancestor of this origin before one of
    ///   another.
    /// - `keep`: a root made with another document's attachShadow (a frame's, say) is handed to the
    ///   watch of the host's document. Without one there, that document has no watch: the probe's
    ///   fallback covers it.
    /// - `wrap`: replaces proto[name] with make(original), keeping the property's attributes.
    /// - `attachInternals`: a custom element's declared closed root (<template
    ///   shadowrootmode="closed"> in its HTML) reaches its own code through
    ///   attachInternals().shadowRoot.
    /// - `declares`: a declarative shadow root inserted by a script is made by the parser, not
    ///   attachShadow. Only strings are read (a page's own toString never runs); anything else
    ///   counts as one.
    /// - `watchWrite`: document.write and writeln: every argument, and the end of the last call's
    ///   text, so a template split over arguments or calls is still seen. They (and open) can also
    ///   erase the document's listeners: the watch's are added again after each.
    /// - `moving`: whether the node, or any element it is drawn inside (across shadow boundaries
    ///   and slots), is in a running or pending animation or transition.
    /// - `undefinedHost`: a custom element that isn't defined yet, with a box, no open root and no
    ///   closed root the watch kept: its HTML may have declared a closed root, which no script sees.
    /// - `scanTree`: an open root inside a closed one is walked too, since the probe's own walk
    ///   can't reach it.
    /// - `answer`: written out by hand, since JSON.stringify would read the page's toJSON hooks. A
    ///   frame's closed root whose host left the frame's document covers the web view. In a page
    ///   opened by another (window.open, in a web view of its own), a closed root the opener's
    ///   pages kept whose host was moved into this document is theirs, not this watch's: it is
    ///   asked of each opener's top document, four openers up at most. A kept root whose host
    ///   moved to another document (a frame's) covers the web view: its rects aren't this one's.
    /// - `onKeep`: a closed root made with another document's attachShadow for an element of this
    ///   one.
    /// - `onRegister`: a frame's watch registering a closed root it kept (with its document).
    /// - `onOpenerQuestion`: a page this one opened asks whether a closed root kept here (or
    ///   registered by a frame) now has its host in that page's document.
    private nonisolated static let userScriptTemplate = #"""
    (function () {
     'use strict';
     try {
      var Q = '__QUESTION__', A = '__ANSWER__', MAX_ROOTS = __MAX_ROOTS__;
      var MAX_FIELDS = 200, MAX_ELEMENTS = 50000, MAX_DEPTH = 64, MAX_UP = 256;
      var SEL = 'input[type="password" i],input[autocomplete~="current-password" i],' +
       'input[autocomplete~="new-password" i],input[autocomplete~="one-time-code" i]';
      var FP = Function.prototype, uncurry = FP.bind.bind(FP.call), apply = uncurry(FP.apply);
      var getter = function (proto, name) {
       var d = proto && Object.getOwnPropertyDescriptor(proto, name);
       return d && d.get ? uncurry(d.get) : null;
      };
      var method = function (proto, name) {
       return proto && typeof proto[name] === 'function' ? uncurry(proto[name]) : null;
      };
      var EP = Element.prototype, NP = Node.prototype, SRP = window.ShadowRoot && ShadowRoot.prototype;
      var nativeAttach = EP.attachShadow;
      if (typeof nativeAttach !== 'function' || !SRP) return;
      var addListener = method(EventTarget.prototype, 'addEventListener');
      var dispatch = method(EventTarget.prototype, 'dispatchEvent');
      var Custom = window.CustomEvent, Weak = window.WeakRef;
      var deref = Weak ? uncurry(Weak.prototype.deref) : null;
      var rootMode = getter(SRP, 'mode'), rootHost = getter(SRP, 'host');
      var shadowOf = getter(EP, 'shadowRoot'), nameOf = getter(EP, 'localName');
      var connected = getter(NP, 'isConnected'), parentOf = getter(NP, 'parentNode');
      var typeOf = getter(NP, 'nodeType');
      var rectOf = method(EP, 'getBoundingClientRect'), animationsOf = method(EP, 'getAnimations');
      var findAll = method(DocumentFragment.prototype, 'querySelectorAll');
      var AP = window.Animation && Animation.prototype;
      var playState = getter(AP, 'playState'), pending = getter(AP, 'pending');
      var internalsRoot = getter(window.ElementInternals && ElementInternals.prototype, 'shadowRoot');
      var roots = [], tooMany = false, declared = false, broken = false, writeTail = '';
      var K = '__KEEP__', R = '__REGISTER__';
      var registered = [], tooManyRegistered = false, MAX_REGISTERED = 5 * MAX_ROOTS, O = '__OPENER__';
      var topWindow = (function () {
       try { if (window.top.document) return window.top; } catch (x) {}
       var w = window, top = window;
       try { while (w.parent && w.parent !== w) { var p = w.parent; if (!p.document) break; top = p; w = p; } } catch (x) {}
       return top;
      })();
      var WeakSetCtor = window.WeakSet, hosts = WeakSetCtor ? new WeakSetCtor() : null;
      var hostsAdd = hosts ? uncurry(WeakSetCtor.prototype.add) : null;
      var hostsHas = hosts ? uncurry(WeakSetCtor.prototype.has) : null;
      var ownerOf = getter(NP, 'ownerDocument'), namespaceOf = getter(EP, 'namespaceURI');
      var slotOf = getter(EP, 'assignedSlot'), matches = method(EP, 'matches');
      var clientRectsOf = method(EP, 'getClientRects'), styleOf = window.getComputedStyle;
      var detailOf = getter(window.CustomEvent && CustomEvent.prototype, 'detail');
      var prevent = method(Event.prototype, 'preventDefault');
      var prevented = getter(Event.prototype, 'defaultPrevented');
      var isRoot = function (x) { try { return !!x && typeOf(x) === 11 && !!rootHost(x); } catch (e) { return false; } };
    
      function prune() {
       var kept = [];
       for (var i = 0; i < roots.length; i++) if (live(roots[i])) kept[kept.length] = roots[i];
       roots = kept;
      }
      function live(entry) { return deref ? deref(entry) : entry; }
      function keep(root) {
       try {
        if (tooMany || !root || rootMode(root) !== 'closed') return;
        var host = rootHost(root), doc = ownerOf(host);
        if (doc !== document) {
         var ev = new Custom(K, { detail: root, cancelable: true });
         dispatch(doc, ev);
         return;
        }
        if (hosts) hostsAdd(hosts, host);
        for (var i = 0; i < roots.length; i++) if (live(roots[i]) === root) return;
        if (topWindow !== window) {
         try { dispatch(topWindow.document, new Custom(R, { detail: { root: root, doc: document } })); }
         catch (x) { broken = true; }
        }
        if (roots.length >= MAX_ROOTS) prune();
        if (roots.length >= MAX_ROOTS) { tooMany = true; roots = []; return; }
        roots[roots.length] = Weak ? new Weak(root) : root;
       } catch (x) { broken = true; }
      }
      function wrap(proto, name, make) {
       var d = proto && Object.getOwnPropertyDescriptor(proto, name);
       if (!d || typeof d.value !== 'function') return;
       Object.defineProperty(proto, name, {
        value: make(d.value), writable: d.writable, enumerable: d.enumerable, configurable: d.configurable
       });
      }
      function named(f, original, name) {
       try { Object.defineProperty(f, 'name', { value: name }); } catch (x) {}
       try { Object.defineProperty(f, 'length', { value: original.length }); } catch (x) {}
       return f;
      }
      wrap(EP, 'attachShadow', function (original) {
       return function attachShadow(init) {
        var root = apply(original, this, arguments);
        keep(root);
        return root;
       };
      });
      if (internalsRoot) {
       wrap(window.HTMLElement && HTMLElement.prototype, 'attachInternals', function (original) {
        return function attachInternals() {
         var internals = apply(original, this, arguments);
         try { keep(internalsRoot(internals)); } catch (x) { broken = true; }
         return internals;
        };
       });
      }
      function declares(text) {
       if (typeof text !== 'string') { declared = true; return; }
       try { if (/shadowrootmode/i.test(text)) declared = true; } catch (x) { declared = true; }
      }
      function watchHTML(proto, name) {
       wrap(proto, name, function (original) {
        return named(function () { declares(arguments[0]); return apply(original, this, arguments); }, original, name);
       });
      }
      watchHTML(EP, 'setHTMLUnsafe');
      watchHTML(SRP, 'setHTMLUnsafe');
      watchHTML(window.Document, 'parseHTMLUnsafe');
      function watchWrite(name) {
       wrap(Document.prototype, name, function (original) {
        return named(function () {
         var text = writeTail;
         for (var i = 0; i < arguments.length; i++) {
          if (typeof arguments[i] !== 'string') { declared = true; continue; }
          text += arguments[i];
         }
         declares(text);
         writeTail = text.length > 64 ? text.slice(text.length - 64) : text;
         try { return apply(original, this, arguments); } finally { listen(this); }
        }, original, name);
       });
      }
      watchWrite('write');
      watchWrite('writeln');
      wrap(Document.prototype, 'open', function (original) {
       return named(function () {
        try { return apply(original, this, arguments); } finally { listen(this); }
       }, original, 'open');
      });
    
      function Stop(why) { this.why = why; }
      function visible(r) { return r.width > 0 && r.height > 0; }
      function moving(node) {
       if (!animationsOf || !playState) return false;
       for (var n = node, k = 0; n && k < MAX_UP; k++) {
        var type = typeOf(n);
        if (type === 1) {
         var list = animationsOf(n);
         for (var a = 0; a < list.length; a++) {
          if (playState(list[a]) === 'running' || (pending && pending(list[a]))) return true;
         }
         n = (slotOf && slotOf(n)) || parentOf(n);
        } else if (type === 11) {
         n = rootHost(n);
        } else {
         return false;
        }
       }
       return k >= MAX_UP;
      }
      function undefinedHost(el, tag) {
       if (tag.indexOf('-') < 1 || namespaceOf(el) !== 'http://www.w3.org/1999/xhtml' || shadowOf(el)) return false;
       if ((hosts && hostsHas(hosts, el)) || matches(el, ':defined')) return false;
       return clientRectsOf(el).length > 0 || apply(styleOf, window, [el]).display === 'contents';
      }
      function scanTree(root, out, count, depth) {
       var fields = findAll(root, SEL);
       for (var i = 0; i < fields.length; i++) {
        var r = rectOf(fields[i]);
        if (!visible(r)) continue;
        if (out.length / 4 >= MAX_FIELDS) throw new Stop('many');
        if (moving(fields[i])) throw new Stop('moving');
        out[out.length] = r.left; out[out.length] = r.top; out[out.length] = r.width; out[out.length] = r.height;
       }
       var all = findAll(root, '*');
       count.n += all.length;
       if (count.n > MAX_ELEMENTS) throw new Stop('size');
       for (var j = 0; j < all.length; j++) {
        var el = all[j], tag = nameOf(el);
        if (tag === 'iframe' || tag === 'frame' || tag === 'object' || tag === 'embed' || tag === 'portal') {
         if (visible(rectOf(el))) throw new Stop('frame');
        }
        if (undefinedHost(el, tag)) throw new Stop('undef');
        var open = shadowOf(el);
        if (open) {
         if (depth >= MAX_DEPTH) throw new Stop('size');
         scanTree(open, out, count, depth + 1);
        }
       }
      }
      function answer() {
       if (broken) return '{"why":"error"}';
       if (tooMany) return '{"why":"roots"}';
       if (declared) return '{"why":"declared"}';
       if (tooManyRegistered) return '{"why":"roots"}';
       var out = [], count = { n: 0 };
       try {
        for (var g = 0; g < registered.length; g++) {
         var made = live(registered[g].root);
         if (!made) continue;
         var madeHost = rootHost(made);
         if (madeHost && connected(madeHost) && ownerOf(madeHost) !== live(registered[g].doc)) throw new Stop('frame');
        }
        if (window === window.top) {
         var opener = null;
         try { opener = window.opener; } catch (x) { opener = null; }
         for (var up = 0; opener && up < 4; up++) {
          var question = { doc: document, hit: false }, openerTop = null;
          try { openerTop = opener.top; dispatch(openerTop.document, new Custom(O, { detail: question })); }
          catch (x) { break; }
          if (question.hit) throw new Stop('frame');
          try { opener = openerTop.opener; } catch (x) { opener = null; }
         }
        }
        for (var i = 0; i < roots.length; i++) {
         var root = live(roots[i]);
         if (!root) continue;
         var host = rootHost(root);
         if (!host || !connected(host)) continue;
         if (ownerOf(host) !== document) throw new Stop('frame');
         scanTree(root, out, count, 0);
        }
       } catch (e) {
        return '{"why":"' + (e instanceof Stop ? e.why : 'error') + '"}';
       }
       var text = '{"f":[';
       for (var k = 0; k < out.length; k++) {
        if (typeof out[k] !== 'number' || !isFinite(out[k])) return '{"why":"error"}';
        text += (k ? ',' : '') + out[k];
       }
       return text + '],"n":' + roots.length + '}';
      }
      function onQuestion() {
       var detail;
       try { detail = answer(); } catch (x) { detail = '{"why":"error"}'; }
       try { dispatch(document, new Custom(A, { detail: detail })); } catch (x) {}
      }
      function onKeep(ev) {
       try {
        var root = detailOf(ev);
        if (!isRoot(root) || ownerOf(rootHost(root)) !== document) return;
        keep(root);
        prevent(ev);
       } catch (x) { broken = true; }
      }
      function onRegister(ev) {
       try {
        var d = detailOf(ev), root = d && d.root, doc = d && d.doc;
        if (!isRoot(root) || !doc || typeOf(doc) !== 9) return;
        if (registered.length >= MAX_REGISTERED) {
         var kept = [];
         for (var i = 0; i < registered.length; i++) if (live(registered[i].root)) kept[kept.length] = registered[i];
         registered = kept;
        }
        if (registered.length >= MAX_REGISTERED) { tooManyRegistered = true; registered = []; return; }
        registered[registered.length] = { root: Weak ? new Weak(root) : root, doc: Weak ? new Weak(doc) : doc };
       } catch (x) { broken = true; }
      }
      function onOpenerQuestion(ev) {
       try {
        var q = detailOf(ev);
        if (!q || typeof q !== 'object') return;
        var lists = [roots, registered];
        for (var l = 0; l < 2; l++) {
         for (var i = 0; i < lists[l].length; i++) {
          var root = live(l ? lists[l][i].root : lists[l][i]);
          var host = root && rootHost(root);
          if (host && connected(host) && ownerOf(host) === q.doc) { q.hit = true; return; }
         }
        }
        if (tooMany || tooManyRegistered) q.hit = true;
       } catch (x) { try { q.hit = true; } catch (y) {} }
      }
      function listen(doc) {
       if (doc !== document) return;
       try {
        addListener(document, Q, onQuestion, true); addListener(document, K, onKeep, true);
        addListener(document, R, onRegister, true); addListener(document, O, onOpenerQuestion, true);
       } catch (x) {}
      }
      listen(document);
     } catch (x) {}
    })();
    """#
}
