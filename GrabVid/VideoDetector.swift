import Foundation

struct VideoCandidate: Identifiable {
    let id = UUID()
    let url: URL
    var isHLS: Bool { url.pathExtension.lowercased() == "m3u8" }
    var label: String {
        if isHLS { return "HLS stream" }
        return url.pathExtension.isEmpty ? "Video" : url.pathExtension.uppercased()
    }
}

// Injected into every page and frame. When a tap lands on a <video> (even under an overlay),
// it collects the video's sources plus media URLs seen in fetch/XHR and sends them to Swift.
let detectorJS = #"""
(function () {
  if (window.__grabvid) return;
  window.__grabvid = true;
  var net = [];
  var lastHref = location.href;
  function checkNav() {
    if (location.href !== lastHref) {
      lastHref = location.href;
      net = [];
    }
  }
  function abs(u) { try { return new URL(u, location.href).href; } catch (e) { return null; } }
  function isMedia(u) { return /\.(mp4|m4v|mov|webm|m3u8)(\?|#|$)/i.test(u); }
  function note(u) {
    checkNav();
    var a = abs(u);
    if (a && isMedia(a) && net.indexOf(a) < 0) net.push(a);
  }
  var of = window.fetch;
  if (of) {
    window.fetch = function () {
      try {
        var r = arguments[0];
        note(typeof r === 'string' ? r : (r && (r.href || r.url)));
      } catch (e) {}
      return of.apply(this, arguments);
    };
  }
  var xo = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (m, u) {
    try { note(u); } catch (e) {}
    return xo.apply(this, arguments);
  };
  function fromVideo(v) {
    var out = [];
    function add(u) { var a = abs(u); if (a) out.push(a); }
    if (v.currentSrc) add(v.currentSrc);
    if (v.src) add(v.src);
    var s = v.querySelectorAll('source');
    for (var i = 0; i < s.length; i++) add(s[i].src);
    return out;
  }
  function dedup(list) {
    var seen = {};
    return list.filter(function (u) {
      if (!u || u.indexOf('blob:') === 0 || seen[u]) return false;
      seen[u] = true;
      return true;
    });
  }
  function collectAll() {
    checkNav();
    var urls = [];
    if (isMedia(location.href)) urls.push(location.href);
    var vids = document.querySelectorAll('video');
    for (var i = 0; i < vids.length; i++) {
      urls = urls.concat(fromVideo(vids[i]));
    }
    urls = urls.concat(net);
    return dedup(urls);
  }
  function broadcastFrames() {
    var frames = document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      try { frames[i].contentWindow.postMessage('__grabvid_collect', '*'); } catch (e) {}
    }
  }
  window.__grabvidTriggerShare = function () {
    var urls = collectAll();
    try { window.webkit.messageHandlers.grabvid.postMessage({ kind: 'scan', urls: urls }); } catch (e) {}
    broadcastFrames();
  };
  window.addEventListener('message', function (ev) {
    if (ev && ev.data === '__grabvid_collect') {
      var urls = collectAll();
      if (urls.length) {
        try { window.webkit.messageHandlers.grabvid.postMessage({ kind: 'scan', urls: urls }); } catch (e) {}
      }
      broadcastFrames();
    }
  });
  document.addEventListener('click', function (e) {
    checkNav();
    var els = document.elementsFromPoint ? document.elementsFromPoint(e.clientX, e.clientY) : [];
    var vids = els.filter(function (x) { return x.tagName === 'VIDEO'; });
    if (!vids.length) return;
    var urls = [];
    vids.forEach(function (v) { urls = urls.concat(fromVideo(v)); });
    urls = dedup(urls.concat(net));
    try { window.webkit.messageHandlers.grabvid.postMessage({ urls: urls }); } catch (err) {}
  }, true);
})();
"""#
