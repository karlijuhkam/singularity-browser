import SingularityCore
import WebKit

/// A favorite's `Notification` stand-in. WKWebView has no web notifications, so a favorite's page
/// gets a replacement `window.Notification` that is always "granted" and hands each notice to the
/// app. Same split as `PageCaptureScript`:
///
/// 1. **The stand-in**, in the page's world (the page has to call it). It sends a notice as a DOM
///    event with a random-per-launch name.
/// 2. **The relay**, in a world of ours, passes each event's detail string to the message handler.
///    A handler in our own world is invisible to pages.
///
/// Both begin by checking `location` with the same rule as `Favorites.isOnSite` and do nothing
/// elsewhere (a sign-in detour on another site sees no trace). The app checks the sender again for
/// every message (`FavoriteBridge`). Known limit: a pop-up a favorite opens shares the content
/// controller, so a same-site pop-up also reads "granted"; the bridge drops what it sends.
@MainActor
enum FavoriteNotificationScript {
    static let world = WKContentWorld.world(name: "singularity-favorite")
    static let handlerName = "singularityFavorite"
    /// Internal so a test can send the relay an event of its own.
    static let noticeEvent = "sg-" + UUID().uuidString.lowercased()
    private static let clickEvent = "sg-" + UUID().uuidString.lowercased()

    /// The relay and the stand-in for a favorite whose site is `site`.
    static func scripts(site: String) -> [WKUserScript] {
        guard let data = try? JSONSerialization.data(withJSONObject: [site]),
              let array = String(data: data, encoding: .utf8) else { return [] }
        let siteJSON = String(array.dropFirst().dropLast())
        func fill(_ template: String) -> String {
            template.replacingOccurrences(of: "__SITE__", with: siteJSON)
                .replacingOccurrences(of: "__NOTICE__", with: "\"\(noticeEvent)\"")
                .replacingOccurrences(of: "__CLICK__", with: "\"\(clickEvent)\"")
                .replacingOccurrences(of: "__HANDLER__", with: "\"\(handlerName)\"")
        }
        return [
            // The relay first, so it is listening before the stand-in can send anything.
            WKUserScript(source: fill(relay), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world),
            WKUserScript(source: fill(standIn), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page),
        ]
    }

    /// Adds both scripts and registers the bridge in `world`. Once per configuration: only a
    /// favorite's `controller(for:in:)` calls it, before the plugin scripts attach (so these are base scripts).
    static func install(in configuration: WKWebViewConfiguration, site: String, bridge: FavoriteBridge) {
        let controller = configuration.userContentController
        for script in scripts(site: site) { controller.addUserScript(script) }
        controller.add(bridge, contentWorld: world, name: handlerName)
    }

    /// Makes the page's notification `pageID` fire `click` (and its `onclick`).
    static func fireClick(pageID: Int, in webView: WKWebView) async {
        _ = try? await webView.callAsyncJavaScript(
            "window.dispatchEvent(new CustomEvent(\"\(clickEvent)\", { detail: id }));",
            arguments: ["id": pageID], in: nil, contentWorld: world)
    }

    /// The same rule as `Favorites.isOnSite`: host lowercased, brackets and a trailing dot dropped;
    /// the site itself or a subdomain of it; https, or http on loopback. Any mismatch only blocks.
    private static let siteCheck = ##"""
      const norm = (h) => {
        h = String(h).toLowerCase();
        if (h.length > 1 && h[0] === "[" && h[h.length - 1] === "]") h = h.slice(1, -1);
        if (h.endsWith(".")) h = h.slice(0, -1);
        return h;
      };
      const SITE = norm(__SITE__);
      const host = norm(location.hostname);
      if (!(host === SITE || host.endsWith("." + SITE))) return;
      if (location.protocol === "http:") {
        if (!["localhost", "127.0.0.1", "::1"].includes(host)) return;
      } else if (location.protocol !== "https:") return;
    """##

    private static var relay: String {
        """
        (() => {
        \(siteCheck)
          const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[__HANDLER__];
          if (!handler) return;
          window.addEventListener(__NOTICE__, (event) => {
            if (typeof event.detail === "string") handler.postMessage(event.detail);
          });
        })();
        """
    }

    private static var standIn: String {
        """
        (() => {
        \(siteCheck)
          // Our own references: the page may replace these later.
          const dispatch = window.dispatchEvent.bind(window);
          const RealCustomEvent = CustomEvent;
          const RealEvent = Event;
          const RealEventTarget = EventTarget;
          const stringify = JSON.stringify;
          // Notices that may still be clicked, oldest first; at most 100 (an app that never calls
          // close() would otherwise keep every notice and its onclick for as long as it is loaded).
          const live = new Map();
          const ids = new WeakMap();
          // Ids start at a random point per document, so an id the inbox kept from before a reload
          // can't name another notice of the new document.
          let counter = Math.floor(Math.random() * 2 ** 40);
          const cut = (value, limit) => {
            try { return String(value === undefined || value === null ? "" : value).slice(0, limit); } catch (_) { return ""; }
          };
          class Notification extends RealEventTarget {
            constructor(title, options) {
              super();
              const o = options && typeof options === "object" ? options : {};
              const id = ++counter;
              this.title = cut(title, 2000);
              this.body = cut(o.body, 2000);
              this.tag = cut(o.tag, 200);
              this.onclick = null; this.onclose = null; this.onshow = null; this.onerror = null;
              live.set(id, this);
              if (live.size > 100) live.delete(live.keys().next().value);
              ids.set(this, id);
              try {
                dispatch(new RealCustomEvent(__NOTICE__, { detail: stringify({ title: this.title, body: this.body, tag: this.tag, id }) }));
              } catch (_) {}
            }
            close() { live.delete(ids.get(this)); }
            static get permission() { return "granted"; }
            static get maxActions() { return 0; }
            static requestPermission(callback) {
              if (typeof callback === "function") { try { callback("granted"); } catch (_) {} }
              return Promise.resolve("granted");
            }
          }
          window.addEventListener(__CLICK__, (event) => {
            const note = live.get(event.detail);
            if (!note) return;
            const click = new RealEvent("click");
            try { note.dispatchEvent(click); } catch (_) {}
            if (typeof note.onclick === "function") { try { note.onclick.call(note, click); } catch (_) {} }
          });
          Object.defineProperty(window, "Notification", { value: Notification, writable: true, configurable: true });
          // Some apps ask the Permissions API instead of `Notification.permission`. On the site only
          // (we are past the site check), "notifications" answers "granted"; every other name goes
          // to the original.
          const permissions = navigator.permissions;
          const realQuery = permissions && typeof permissions.query === "function" ? permissions.query.bind(permissions) : null;
          if (realQuery) {
            class PermissionStatus extends RealEventTarget {
              constructor() { super(); this.onchange = null; }
              get state() { return "granted"; }
              get name() { return "notifications"; }
            }
            const query = function query(descriptor) {
              let name;
              try { name = descriptor && descriptor.name; } catch (_) { name = undefined; }
              if (name === "notifications") return Promise.resolve(new PermissionStatus());
              return realQuery(descriptor);
            };
            try { Object.defineProperty(permissions, "query", { value: query, writable: true, configurable: true }); } catch (_) {}
          }
        })();
        """
    }
}

/// Receives the relay's messages and passes a notice to `onNotice` when everything checks out.
/// Task 7 sets `onNotice` (inbox entry, banner, number). Nothing is logged but the tab id.
@MainActor
final class FavoriteBridge: NSObject, WKScriptMessageHandler {
    private weak var state: AppState?
    /// (tab, Space, notice, the sender's host)
    var onNotice: (_ tabID: UUID, _ spaceID: UUID, _ notice: FavoriteNotice, _ host: String) -> Void = { _, _, _, _ in }

    init(state: AppState?) {
        self.state = state
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Size limits on untrusted input are in UTF-8 bytes.
        guard message.frameInfo.isMainFrame, let json = message.body as? String, json.utf8.count <= 16_000,
              let state, let webView = message.webView, let tabID = state.web.tabID(for: webView),
              // A pop-up's web view is a tab of its own that is no favorite: nothing goes through.
              let controller = state.web.existingController(tabID), !controller.isLittle, !controller.isPrivate,
              let site = state.space(controller.spaceID)?.tab(tabID)?.favoriteSite else { return }
        let origin = message.frameInfo.securityOrigin
        guard Favorites.isOnSite(scheme: origin.protocol, host: origin.host, site: site),
              let notice = FavoriteNotice(json: json) else { return }
        onNotice(tabID, controller.spaceID, notice, origin.host)
    }
}
