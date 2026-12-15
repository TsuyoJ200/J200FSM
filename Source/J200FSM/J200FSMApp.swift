import Combine
import SwiftUI
import WebKit
import Network
import UniformTypeIdentifiers

#if DEBUG
private final class FSMLogBuffer: @unchecked Sendable {
    static let shared = FSMLogBuffer()
    private let lock = NSLock()
    private var lines: [String] = []
    private var screenshots: [String: Data] = [:]
    func addScreenshot(_ name: String, _ data: Data) { lock.lock(); defer { lock.unlock() }; if screenshots.count < 20 { screenshots[name] = data } }
    func images() -> [String: Data] { lock.lock(); defer { lock.unlock() }; return screenshots }
    func append(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append("\(Date()) \(line)")
        if lines.count > 12000 { lines.removeFirst(2000) }
    }
    func snapshot() -> String {
        lock.lock(); defer { lock.unlock() }
        return lines.joined(separator: "\n") + "\n"
    }
}
private func fsmLog(_ format: String, _ arguments: CVarArg...) {
    let line = String(format: format, arguments: arguments)
    FSMLogBuffer.shared.append(line)
    NSLog("%@", line)
}
private func exportFSMDiagnostics() {
    let panel = NSSavePanel()
    let stamp = DateFormatter()
    stamp.locale = Locale(identifier: "en_US_POSIX")
    stamp.dateFormat = "yyyyMMdd-HHmmss"
    panel.nameFieldStringValue = "J200FSM-v0.11.5-\(stamp.string(from: Date()))-diagnostics.txt"
    panel.allowedContentTypes = [.plainText]
    if panel.runModal() == .OK, let url = panel.url {
        do {
            try FSMLogBuffer.shared.snapshot().write(to: url, atomically: true, encoding: .utf8)
            let images = FSMLogBuffer.shared.images()
            if !images.isEmpty {
                let folder = url.deletingPathExtension().appendingPathExtension("screenshots")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for (name, data) in images { try data.write(to: folder.appendingPathComponent(name), options: .atomic) }
            }
        }
        catch { let alert = NSAlert(error: error); alert.runModal() }
    }
}
#endif

struct Publication: Identifiable {
    let id: String
    let entry: String
    let detail: String
    static let all = [
        Self(id:"RM0814E",entry:"xmlweb/rm0814e/index.html",detail:"XML / HTML"),
        Self(id:"RM19U2E",entry:"xmlweb/rm19u2e/index.html",detail:"XML / HTML"),
        Self(id:"RM22W1E",entry:"rm22w1e/MANUAL.HTM/rm22w1e/index2.html",detail:"HTML edition"),
        Self(id:"RM22W1E V2",entry:"xmlweb/rm22w1e/index.html",detail:"XML / HTML edition"),
        Self(id:"RM2661E",entry:"rm2661e/MANUAL.HTM/rm2661e/index2.html",detail:"HTML edition"),
        Self(id:"N00244",entry:"N00244/pgm/top.html",detail:"PGM / HTML")]
    var coverage: String {
        switch id {
        case "RM0814E": return "Aug 2007 – Sep 2011"
        case "RM19U2E": return "Sep 2011 – Jan 2013"
        case "RM22W1E V2": return "Jan 2013 – Aug 2014"
        case "N00244": return "Aug 2014 – Aug 2016"
        case "RM22W1E": return "Through Aug 2013 · start unspecified"
        default: return "Aug 2015 listed · start unspecified"
        }
    }
    var engines: [String] {
        switch id {
        case "RM0814E": return ["1GR-FE","2UZ-FE","3UR-FE","1VD-FTV"]
        case "RM19U2E": return ["1GR-FE","2UZ-FE","1UR-FE","3UR-FE","1VD-FTV"]
        default: return ["1GR-FE","1UR-FE","3UR-FE","1VD-FTV"]
        }
    }
    var bounds: ClosedRange<Int>? {
        switch id {
        case "RM0814E": return 200708...201109
        case "RM19U2E": return 201109...201301
        case "RM22W1E V2": return 201301...201408
        case "N00244": return 201408...201608
        default: return nil
        }
    }
    var folder: String { id.replacingOccurrences(of:" ",with:"_") }
}

// Each publication gets its own loopback origin, preserving absolute paths.
final class LocalServer {
    let root: URL
#if DEBUG
    private var guideCandidates: [String: [String]]?
#endif
    let listener: NWListener
    private let queue = DispatchQueue(label:"fsm.http",qos:.userInitiated)
    init(root: URL) throws {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        listener = try NWListener(using:params)
    }
    func start(ready: @escaping (Result<URL,Error>)->Void) {
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let port = self?.listener.port, let url = URL(string:"http://127.0.0.1:\(port.rawValue)/") { ready(.success(url)) }
            case .failed(let error): ready(.failure(error))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self = self else { connection.cancel(); return }
            connection.start(queue:self.queue)
            self.receive(connection,Data())
        }
        listener.start(queue:queue)
    }
    private static let xslCompatibility = #"""

/* J200FSM compatibility: resolve XSL includes before WebKit imports the sheet. */
(function () {
    var NS = 'http://www.w3.org/1999/XSL/Transform';
    var original = initXsl;
    function loadSheet(url, stack) {
        if (url.origin !== location.origin) throw new Error('External stylesheet blocked: ' + url.href);
        if (stack.indexOf(url.href) !== -1 || stack.length > 32) throw new Error('Circular stylesheet include: ' + url.href);
        var req = new XMLHttpRequest();
        req.open('GET', url.href, false);
        req.send();
        if (req.status !== 200) throw new Error('Stylesheet HTTP ' + req.status + ': ' + url.href);
        var doc = new DOMParser().parseFromString(req.responseText, 'application/xml');
        if (doc.documentElement.namespaceURI !== NS) throw new Error('Invalid stylesheet: ' + url.href);
        if (doc.getElementsByTagNameNS(NS, 'import').length) throw new Error('XSL imports require original loader');
        var nodes = Array.from(doc.getElementsByTagNameNS(NS, 'include'));
        nodes.forEach(function (include) {
            var child = loadSheet(new URL(include.getAttribute('href'), url), stack.concat(url.href));
            Array.from(child.documentElement.children).forEach(function (node) {
                var copy = doc.importNode(node, true);
                Array.from(child.documentElement.attributes).forEach(function (attr) {
                    if (attr.namespaceURI === 'http://www.w3.org/2000/xmlns/' && !copy.hasAttribute(attr.name)) {
                        copy.setAttributeNS(attr.namespaceURI, attr.name, attr.value);
                    }
                });
                include.parentNode.insertBefore(copy, include);
            });
            include.parentNode.removeChild(include);
        });
        return doc;
    }
    initXsl = function (path) {
        try { return loadSheet(new URL(path.toLowerCase(), location.href), []); }
        catch (err) { return original(path); }
    };
})();

"""#
    private static let dialogCompatibility = #"""
(function () {
    var original = window.showModalDialog;
    window.showModalDialog = function(url, args, options) {
        var topWin = window.top, doc = topWin.document;
        if (!doc.body || doc.body.tagName.toUpperCase() !== 'FRAMESET') return original.call(window,url,args,options);
        var target = new URL(url, window.location.href);
        if (target.origin !== topWin.location.origin) return Promise.reject(new Error('External dialog blocked'));
        // Only switch between the three read-only reference panels. Other modal
        // dialogs may return a selection and must retain their original lifecycle.
        function switchable(url) {
            return /\/(pts_frame|ppr_frame|note_frame)\.html$/i.test(url.pathname);
        }
        var active = doc.getElementById('dialog-body');
        if (active) {
            if (switchable(target) && active.fsmReferenceSwitchable && typeof active.fsmCloseReference === 'function') {
                active.fsmCloseReference();

            } else {
                return Promise.reject(new Error('Close existing reference first'));
            }
        }
        var best = null, area = 0, priority = -1;
        function visit(w) {
            try {
                var d = w.document, body = d.body;
                if (body && body.tagName.toUpperCase() === 'BODY' && d.contentType === 'text/html') {
                    var a = w.innerWidth * w.innerHeight;
                    var src = '';
                    try { src = w.frameElement ? (w.frameElement.getAttribute('src') || '') : ''; } catch (_) {}
                    var rank = /(?:^|\/)(?:gen_)?contents\.html(?:[?#]|$)/i.test(d.URL) ? 2 : /(?:^|\/)(?:gen_)?contents\.html(?:[?#]|$)/i.test(src) ? 2 : 0;
                    if (w.innerWidth > 150 && w.innerHeight > 100 && (rank > priority || (rank === priority && a > area))) { best = d; area = a; priority = rank; }
                }
                for (var i=0; i<w.frames.length; i++) visit(w.frames[i]);
            } catch (_) {}
        }
        visit(topWin);
        if (!best) return Promise.reject(new Error('No visible HTML frame for reference'));

        return new Promise(function(resolve,reject) {
            var proxy = doc.createElement('div'), dialog = doc.createElement('dialog');
            var overlay = best.createElement('div'), frame = best.createElement('iframe'), bar = best.createElement('div'), button = best.createElement('button');
            var closed = false;
            function close() {
                if (closed) return;
                closed = true;
                var result = proxy.returnValue;
                if (result === undefined) result = frame.returnValue;
                if (best.defaultView) best.defaultView.removeEventListener('pagehide', close);
                overlay.remove(); proxy.remove(); dialog.remove();
                resolve(result);
            }
            try {
                proxy.id = 'dialog-body'; proxy.dialogArguments = args;
                proxy.fsmReferenceSwitchable = switchable(target);
                proxy.fsmCloseReference = close;
                Object.defineProperty(proxy,'contentWindow',{get:function(){return frame.contentWindow;}});
                Object.defineProperty(proxy,'contentDocument',{get:function(){return frame.contentDocument;}});
                dialog.close = close;
                doc.head.appendChild(proxy); doc.head.appendChild(dialog);
                overlay.style.cssText = 'position:fixed!important;inset:0!important;z-index:2147483647!important;background:white!important;display:flex!important;flex-direction:column!important;margin:0!important;padding:0!important;';
                bar.style.cssText = 'flex:0 0 auto;background:#eee;padding:8px;color:#111;text-align:right;';
                button.textContent = 'Close reference'; button.type = 'button'; button.onclick = close;
                // These three panels already supply Toyota's own Close control.
                if (!switchable(target)) { bar.appendChild(button); overlay.appendChild(bar); }
                frame.style.cssText = 'display:block!important;flex:1 1 0!important;min-height:0!important;width:100%!important;border:0!important;';
                frame.dialogArguments = args; frame.src = target.href;
                overlay.appendChild(frame); best.body.appendChild(overlay);
                if (switchable(target)) {
                    best.defaultView.addEventListener('pagehide', close, {once:true});
                }

            } catch(error) { overlay.remove(); proxy.remove(); dialog.remove(); reject(error); }
        });
    };
})();

"""#
    deinit { listener.cancel() }
    private func receive(_ c:NWConnection,_ prior:Data) {
        c.receive(minimumIncompleteLength:1,maximumLength:16384) { [weak self] data,_,done,error in
            guard let self = self, error == nil else { c.cancel(); return }
            var buffer = prior; if let data = data { buffer.append(data) }
            if buffer.count > 65536 { self.reply(c,400,"Bad Request"); return }
            if let end = buffer.range(of:Data("\r\n\r\n".utf8)) {
                self.handle(c,String(decoding:buffer[..<end.lowerBound],as:UTF8.self))
            } else if done { c.cancel() } else { self.receive(c,buffer) }
        }
    }
    private func reply(_ c:NWConnection,_ status:Int,_ reason:String,body:Data=Data(),type:String="text/plain",extra:String="",head:Bool=false) {
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-cache\r\n\(extra)\r\n"
        var packet = Data(header.utf8); if !head { packet.append(body) }
        c.send(content:packet,completion:.contentProcessed { _ in c.cancel() })
    }
    private func handle(_ c:NWConnection,_ request:String) {
        let parts = (request.components(separatedBy:"\r\n").first ?? "").split(separator:" ")
        guard parts.count == 3 else { reply(c,400,"Bad Request");return }
        let method = String(parts[0]); guard method == "GET" || method == "HEAD" else { reply(c,405,"Method Not Allowed");return }
        let target = String(parts[1]); guard target.hasPrefix("/"), let path = String(target.split(separator:"?",maxSplits:1,omittingEmptySubsequences:false)[0]).removingPercentEncoding, !path.contains("\0"), !path.split(separator:"/").contains("..") else {reply(c,403,"Forbidden");return}
        var file = root.appendingPathComponent(String(path.dropFirst())).standardizedFileURL.resolvingSymlinksInPath()
        var directory:ObjCBool = false
        if FileManager.default.fileExists(atPath:file.path,isDirectory:&directory),directory.boolValue { file = file.appendingPathComponent("index.html").resolvingSymlinksInPath() }
        guard file.path.hasPrefix(root.path + "/") else {reply(c,403,"Forbidden");return}
        // Redirect only known legacy path families and only to an existing file in this publication.
        if !FileManager.default.fileExists(atPath: file.path) {
            let bits = path.split(separator: "/").map(String.init)
            if let prefix = bits.first, ["rm22w1e", "rm2661e"].contains(prefix) {
                var corrected: String?
                if bits.count == 3 && bits[1] == "system" && bits[2] == "readme.html" {
                    corrected = "/" + prefix + "/MANUAL.HTM/system/readme.html"
                } else if bits.count >= 4 && bits[1] == "MANUAL.HTM" && bits[2] == "repair2" {
                    corrected = "/" + prefix + "/MANUAL.HTM/" + prefix + "/" + bits.dropFirst(2).joined(separator: "/")
                }
                if let corrected = corrected {
                    let candidate = root.appendingPathComponent(String(corrected.dropFirst())).standardizedFileURL.resolvingSymlinksInPath()
                    var isDir: ObjCBool = false
                    if candidate.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
                        let query = target.firstIndex(of: "?").map { String(target[$0...]) } ?? ""
                        let safe = corrected.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? corrected
#if DEBUG
                        fsmLog("[FSM PATH FIX] %@ -> %@", path, corrected)
#endif
                        reply(c,302,"Found",extra:"Location: \(safe)\(query)\r\n",head:method == "HEAD"); return
                    }
#if DEBUG
                    fsmLog("[FSM PATH FIX] Candidate unavailable: %@", corrected)
#endif
                }
            }
        }
        guard let data = try? Data(contentsOf:file,options:.mappedIfSafe) else {
#if DEBUG
            fsmLog("[FSM HTTP] 404 %@", path);
            if path.lowercased().hasSuffix("/system/readme.html") || path.lowercased().contains("/guidebook_") || path.lowercased().hasSuffix("/title-ps.xml") || path.lowercased().hasSuffix("/outline/abs.xml") {
                let fm=FileManager.default
                let parent=file.deletingLastPathComponent()
                let siblings=(try? fm.contentsOfDirectory(atPath:parent.path)) ?? []
                let matches=siblings.filter { $0.caseInsensitiveCompare(file.lastPathComponent) == .orderedSame }
                fsmLog("[FSM RESOURCE] %@ case matches: %@",path,String(describing:matches))
                if path.lowercased().contains("/guidebook_") {
                    if guideCandidates == nil {
                        let names: Set<String> = ["guidebook_head.html", "guidebook_menu.html", "guidebook_001.html", "guidebook_footer.html"]
                        var matchesByName: [String: [String]] = [:]
                        if let files = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
                            for case let url as URL in files {
                                let name = url.lastPathComponent.lowercased()
                                if names.contains(name) {
                                    matchesByName[name, default: []].append(String(url.path.dropFirst(root.path.count)))
                                }
                            }
                            guideCandidates = matchesByName
                            fsmLog("[FSM RESOURCE] Full publication guide scan completed")
                        }
                    }
                    let found = guideCandidates?[file.lastPathComponent.lowercased()] ?? []
                    fsmLog("[FSM RESOURCE] Full publication candidates %@: %@", path, String(describing: found))
                }
                if path.hasSuffix("/system/readme.html") {
                    let prefix=String(path.dropFirst()).components(separatedBy:"/").first ?? ""
                    let alt=root.appendingPathComponent(prefix+"/MANUAL.HTM/system/readme.html")
                    fsmLog("[FSM RESOURCE] Candidate %@ exists=%@",alt.path,String(fm.fileExists(atPath:alt.path)))
                }
            }
#endif
             reply(c,404,"Not Found",body:Data("Missing local file: \(path)".utf8));return}
        let ext = file.pathExtension.lowercased()
        let types = ["html":"text/html","htm":"text/html","js":"application/javascript","css":"text/css","xml":"application/xml","xsl":"application/xml","xslt":"application/xml","svg":"image/svg+xml","svgz":"image/svg+xml","json":"application/json","gif":"image/gif","png":"image/png","jpg":"image/jpeg","jpeg":"image/jpeg","pdf":"application/pdf","ico":"image/x-icon","txt":"text/plain"]
        var responseData = data
        if file.lastPathComponent.lowercased() == "xml.js",
           let script = String(data:data,encoding:.utf8),
           script.contains("function initXsl(xslPath)"),
           script.contains("function loadXMLDoc(filename)"),
           script.contains("getElementsByTagName(\"xsl:include\")") {
            responseData = Data((script + Self.xslCompatibility).utf8)
        }
        if file.lastPathComponent.lowercased() == "util.js",
           let script = String(data:data,encoding:.utf8),
           script.contains("window.showModalDialog = window.showModalDialog ||"),
           script.contains("dialog-body") {
            responseData = Data((script + "\n" + Self.dialogCompatibility).utf8)
        }
        reply(c,200,"OK",body:responseData,type:types[ext] ?? UTType(filenameExtension:ext)?.preferredMIMEType ?? "application/octet-stream",extra:ext == "svgz" ? "Content-Encoding: gzip\r\n" : "",head:method == "HEAD")
    }
}

#if DEBUG
final class DiagnosticSink: NSObject, WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let line = message.body as? String { fsmLog("[FSM JS] %@", String(line.prefix(4000))) }
    }
}
#endif

final class Browser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    let web = WKWebView(frame:.zero)
    @Published var selected: Publication?
#if DEBUG
    @Published private(set) var smokeTesting = false
    private var smokeToken: UUID?
    private var interactionAlert: String?
    private var interactionFailures = 0
    private var interactionPasses = 0
    private var interactionSkips = 0
#endif
    @Published var notice: String?
    @Published var status = "Choose a publication to begin."
    @Published var available: Set<String> = []
    private var servers:[String:LocalServer] = [:]
    private var origins:[String:URL] = [:]
    private var roots:[String:URL] = [:]
#if DEBUG
    private let diagnosticSink = DiagnosticSink()
#endif
    private var popupWindows: [ObjectIdentifier: NSWindow] = [:]
    override init() {
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        let controller = web.configuration.userContentController
#if DEBUG
        if #available(macOS 13.3, *) { web.isInspectable = true; fsmLog("[FSM] Web Inspector enabled: %@", String(web.isInspectable)) }

        controller.add(diagnosticSink, name: "fsmDiagnostic")
        controller.addUserScript(WKUserScript(source: Self.diagnosticScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        fsmLog("[FSM] v0.11.5 diagnostics enabled")
#else
        controller.addUserScript(WKUserScript(source: Self.referenceNavigationScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
#endif
        scan()
    }
#if DEBUG
    private static let diagnosticScript = #"""
(function () {
    function report(kind, value) {
        try { window.webkit.messageHandlers.fsmDiagnostic.postMessage(kind + ' | ' + location.href + ' | ' + String(value)); } catch (_) {}
    }
    window.addEventListener('error', function(e) {
        if (e.message) report('ERROR', e.message + ' @ ' + e.filename + ':' + e.lineno + ':' + e.colno + ' ' + (e.error && e.error.stack || ''));
        else if (e.target) report('RESOURCE ERROR', e.target.src || e.target.href || e.target.tagName);
    }, true);
    window.addEventListener('unhandledrejection', function(e) { report('PROMISE ERROR', e.reason && e.reason.stack || e.reason); });
    document.addEventListener('click', function(e) {
        var el = e.target && e.target.closest ? e.target.closest('a,button,input,[onclick],img') || e.target : e.target;
        // Close read-only references before Toyota handles sidebar or toolbar navigation.
        try {
            var path = location.pathname;
            var sidebar = /\/(?:gen_|rmv_|isp_)?local\.html$/i.test(path);
            var toolbar = /\/(?:gen_|rmv_|isp_)?global\.html$/i.test(path) && /\/(?:toc|rmv_ctt|rmv_toc|isp_ctt|isp_toc|trb_dag)\//i.test(path);
            if (sidebar || toolbar) {
                var active = window.top.document.getElementById('dialog-body');
                if (active && active.fsmReferenceSwitchable && typeof active.fsmCloseReference === 'function') {
                    var action = '';
                    // Inspect ancestors too: Toyota sometimes wraps links in images or spans.
                    for (var n = e.target; n && n.nodeType === 1; n = n.parentElement) {
                        action += ' ' + (n.getAttribute('href') || '') + ' ' + (n.getAttribute('onclick') || '');
                    }
                    try { action = decodeURIComponent(action); } catch (_) {}
                    var control = e.target && e.target.closest && e.target.closest('a,button,input,[onclick]');
                    var label = control ? (control.textContent || control.value || '').trim() : '';
                    var navigation = sidebar && (control || /(?:selectId|replaceParagraph|replaceSubParagraph|selectTypedLocation)\s*\(/i.test(action));
                    var toolbarNavigation = toolbar && (/(?:createDropDown|openTopPage|openPage|selectTypedLocation|history\.back)\s*\(/i.test(action) || /^(?:EWD|Top|Back|New)$/i.test(label));
                    if (navigation || toolbarNavigation) {
                        active.fsmCloseReference();
                        report('REFERENCE NAVIGATION', 'Closed reference before ' + (label || action));
                    }
                }
            }
        } catch (err) { report('REFERENCE NAVIGATION', err); }
        if (el) report('CLICK', (el.textContent || el.value || el.alt || '').trim().slice(0,160) + ' ' + (el.getAttribute && (el.getAttribute('onclick') || el.getAttribute('href') || el.getAttribute('src')) || ''));
    }, true);
    ['error','warn'].forEach(function(k) {
        var original = console[k];
        console[k] = function() { report('CONSOLE ' + k, Array.prototype.map.call(arguments, function(a) { return a && a.stack || String(a); }).join(' ')); return original.apply(console, arguments); };
    });
    report('FRAME', 'diagnostics attached');
    if (location.pathname.endsWith('/pgm/service.html')) {
        report('SEARCH WINDOW', 'opener=' + Boolean(window.opener));
    }
})();
"""#
#else
    private static let referenceNavigationScript = #"""
(function () {
    document.addEventListener('click', function(e) {
        var el = e.target && e.target.closest ? e.target.closest('a,button,input,[onclick],img') || e.target : e.target;
        // Close read-only references before Toyota handles sidebar or toolbar navigation.
        try {
            var path = location.pathname;
            var sidebar = /\/(?:gen_|rmv_|isp_)?local\.html$/i.test(path);
            var toolbar = /\/(?:gen_|rmv_|isp_)?global\.html$/i.test(path) && /\/(?:toc|rmv_ctt|rmv_toc|isp_ctt|isp_toc|trb_dag)\//i.test(path);
            if (sidebar || toolbar) {
                var active = window.top.document.getElementById('dialog-body');
                if (active && active.fsmReferenceSwitchable && typeof active.fsmCloseReference === 'function') {
                    var action = '';
                    // Inspect ancestors too: Toyota sometimes wraps links in images or spans.
                    for (var n = e.target; n && n.nodeType === 1; n = n.parentElement) {
                        action += ' ' + (n.getAttribute('href') || '') + ' ' + (n.getAttribute('onclick') || '');
                    }
                    try { action = decodeURIComponent(action); } catch (_) {}
                    var control = e.target && e.target.closest && e.target.closest('a,button,input,[onclick]');
                    var label = control ? (control.textContent || control.value || '').trim() : '';
                    var navigation = sidebar && (control || /(?:selectId|replaceParagraph|replaceSubParagraph|selectTypedLocation)\s*\(/i.test(action));
                    var toolbarNavigation = toolbar && (/(?:createDropDown|openTopPage|openPage|selectTypedLocation|history\.back)\s*\(/i.test(action) || /^(?:EWD|Top|Back|New)$/i.test(label));
                    if (navigation || toolbarNavigation) {
                        active.fsmCloseReference();
                    }
                }
            }
        } catch (_) {}
    }, true);
})();
"""#
#endif
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
#if DEBUG
        fsmLog("[FSM JS ALERT] %@", message)
#endif
        // Let the legacy JavaScript finish; show a native, dismissible notice separately.
        completionHandler()
#if DEBUG
        if smokeTesting { interactionAlert = message; return }
#endif
        status = "Manual alert: " + message
        DispatchQueue.main.async { [weak self, weak webView] in
            guard let self = self, let view = webView else { return }
            if view === self.web { self.notice = message; return }
            if let window = view.window, window.attachedSheet == nil {
                let alert = NSAlert()
                alert.messageText = "Toyota Service Information"
                alert.informativeText = message
                alert.addButton(withTitle: "Close")
                alert.beginSheetModal(for: window, completionHandler: nil)
            } else { self.notice = message }
        }
    }
    func scan() {
        let previous = roots
        roots = [:]
        let fm = FileManager.default
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("Manuals",isDirectory:true)
        for base in [bundled, LibraryStore.manuals, LibraryStore.local].compactMap({$0}) {
            for p in Publication.all {
                let root = base.appendingPathComponent(p.folder,isDirectory:true)
                if fm.fileExists(atPath:root.appendingPathComponent(p.entry).path) { roots[p.id] = root }
            }
        }
        for p in Publication.all {
            if let path = LibraryStore.saved[p.id] {
                let url = URL(fileURLWithPath: path, isDirectory: true)
                if fm.isReadableFile(atPath: url.appendingPathComponent(p.entry).path) { roots[p.id] = url }
            }
            if previous[p.id] != roots[p.id] {
                servers.removeValue(forKey: p.id)?.listener.cancel()
                origins.removeValue(forKey: p.id)
                if selected?.id == p.id { home() }
            }
        }
        available = Set(roots.keys)
    }
    func open(_ p:Publication, relative: String? = nil) {
        let relative = relative ?? p.entry
        guard !relative.hasPrefix("/"), !relative.split(separator:"/").contains(".."), !relative.contains("://") else { status="Invalid local address";return }
        func target(_ origin:URL) -> URL { URL(string:relative, relativeTo:origin)?.absoluteURL ?? origin.appendingPathComponent(p.entry) }
        guard let root=roots[p.id] else { status="Missing \(p.folder)/\(p.entry)";return }
        selected=p;status="Opening \(p.id)…"
        if let origin=origins[p.id] { web.load(URLRequest(url:target(origin)));return }
        do {
            let server=try LocalServer(root:root);servers[p.id]=server
            server.start { [weak self, weak server] result in DispatchQueue.main.async {
                guard let self=self, let server=server, self.servers[p.id] === server else{return}
                switch result {
                case .success(let origin): self.origins[p.id]=origin; if self.selected?.id == p.id { self.web.load(URLRequest(url:target(origin))) }
                case .failure(let error): self.status=error.localizedDescription
                }
            }}
        } catch { status=error.localizedDescription }
    }

#if DEBUG
    // A bounded smoke test, using the very same WebKit view and local server as normal browsing.
    // It observes document loading, not correctness of the repair instructions.
    func runSmokeTests() {
        guard !smokeTesting, selected == nil else { return }
        let token = UUID()
        smokeToken = token; smokeTesting = true
        fsmLog("[FSM TEST] Starting six-publication smoke test")
        smokeStep(0, token: token)
    }
    private func smokeStep(_ index: Int, token: UUID) {
        guard smokeToken == token else { return }
        guard index < Publication.all.count else {
            smokeToken = nil; smokeTesting = false; home()
            status = "Library smoke test finished. Export diagnostics for results."
            fsmLog("[FSM TEST] Finished all publication entry checks")
            return
        }
        let publication = Publication.all[index]
        guard available.contains(publication.id) else {
            fsmLog("[FSM TEST] FAIL missing bundled publication %@", publication.id)
            smokeStep(index + 1, token: token); return
        }
        fsmLog("[FSM TEST] Opening %@", publication.id)
        open(publication)
        smokePoll(index, token: token, attempts: 0)
    }
    private func smokePoll(_ index: Int, token: UUID, attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self, self.smokeToken == token else { return }
            let publication = Publication.all[index]
            if let origin = self.origins[publication.id], self.web.url?.port == origin.port, !self.web.isLoading {
                let probe = #"""
                (function(){var out=[];function visit(w){try{var d=w.document;out.push({url:d.URL,state:d.readyState,body:!!d.body,textLength:d.body?(d.body.innerText||'').length:0});for(var i=0;i<w.frames.length;i++)visit(w.frames[i]);}catch(e){out.push({error:String(e)});}}visit(window);return JSON.stringify(out);})()
                """#
                self.web.evaluateJavaScript(probe) { value, error in
                    guard self.smokeToken == token else { return }
                    if let error = error { fsmLog("[FSM TEST] FAIL %@ probe: %@", publication.id, error.localizedDescription) }
                    else { fsmLog("[FSM TEST] OBSERVED %@ frames: %@", publication.id, value as? String ?? "No result") }
                    self.smokeStep(index + 1, token: token)
                }
            } else if attempts >= 29 {
                fsmLog("[FSM TEST] TIMEOUT %@", publication.id)
                self.smokeStep(index + 1, token: token)
            } else { self.smokePoll(index, token: token, attempts: attempts + 1) }
        }
    }

    private struct InteractionCase {
        let publication: Publication
        let path: String
        let kind: String
    }
    // Discover a real procedure from local XML if a known regression fixture is absent.
    private func fixture(_ p: Publication, preferred: String, term: String, category: String) -> String? {
        guard let root = roots[p.id] else { return nil }
        let base = String(p.entry.dropLast("index.html".count)) + "repair/"
        let contents = root.appendingPathComponent(base + "contents", isDirectory: true)
        let fm = FileManager.default
        func address(_ id: String, _ cat: String, _ date: String) -> String? {
            let frame = cat == "A" ? "rmv_ctt/frame.html" : "toc/gen_frame.html"
            let path = base + "html/" + frame
            guard fm.fileExists(atPath: root.appendingPathComponent(path).path) else { return nil }
            return path + "?parag=" + id + "&term=" + date + "&idx=toc"
        }
        if fm.fileExists(atPath: contents.appendingPathComponent(preferred.lowercased()+".xml").path) {
            return address(preferred, category, term)
        }
        guard let files = fm.enumerator(at: contents, includingPropertiesForKeys: nil) else { return nil }
        let pattern = #"<para\b[^>]*>"#
        var examined = 0
        for case let file as URL in files {
            if file.pathExtension.lowercased() != "xml" { continue }
            examined += 1
            if examined > 2000 { break }
            guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8), let r = text.range(of: pattern, options: .regularExpression) else { continue }
            let tag = String(text[r])
            func attr(_ key: String) -> String? {
                guard let r = tag.range(of: "\\b"+key+"=\"[^\"]+\"", options: .regularExpression) else { return nil }
                return String(tag[r]).split(separator: "\"").dropFirst().first.map(String.init)
            }
            guard let id = attr("id"), id.lowercased() == file.deletingPathExtension().lastPathComponent.lowercased(), attr("category") == category else { continue }
            return address(id, category, attr("from") ?? term)
        }
        return nil
    }
    func runInteractionTests() {
        guard !smokeTesting, selected == nil else { return }
        let token = UUID(); smokeToken = token; smokeTesting = true
        interactionPasses = 0; interactionFailures = 0; interactionSkips = 0
        fsmLog("[FSM INTERACTION] Starting bounded regression suite v0.11.5")
        var cases: [InteractionCase] = []
        for p in Publication.all {
            if p.id == "RM0814E" || p.id == "RM19U2E" || p.id == "RM22W1E V2" {
                let term = p.id == "RM0814E" ? "200907" : p.id == "RM19U2E" ? "201109" : "201301"
                for category in ["A", "F"] {
                    let preferred = category == "A" ? "RM0000038OX00FX" : (p.id == "RM22W1E V2" ? "RM000000UYY0C5X" : "RM000001DWZ00JX")
                    if let path = fixture(p, preferred: preferred, term: term, category: category) {
                        cases.append(InteractionCase(publication:p,path:path,kind:"xml"))
                    } else { interactionResult("SKIP", p.id + " no verified fixture for category " + category) }
                }
            } else { cases.append(InteractionCase(publication:p,path:p.entry,kind:p.id == "N00244" ? "pgm" : "html")) }
        }
        interactionCase(cases, index:0, token:token)
    }
    private func interactionResult(_ outcome: String, _ detail: String) {
        if outcome == "PASS" { interactionPasses += 1 }
        else if outcome == "FAIL" { interactionFailures += 1 }
        else { interactionSkips += 1 }
        fsmLog("[FSM INTERACTION] %@ %@", outcome, detail)
    }
    private func interactionCase(_ cases: [InteractionCase], index: Int, token: UUID) {
        guard smokeToken == token else { return }
        for window in Array(popupWindows.values) { window.close() }
        guard index < cases.count else {
            let summary = "Interaction tests: \(interactionPasses) passed, \(interactionFailures) failed, \(interactionSkips) skipped/inconclusive."
            fsmLog("[FSM INTERACTION] %@", summary)
            smokeToken=nil; smokeTesting=false; home(); status=summary; return
        }
        let item=cases[index]
        interactionAlert=nil; notice=nil
        fsmLog("[FSM INTERACTION] CASE %@ %@", item.publication.id,item.path)
        open(item.publication,relative:item.path)
        interactionWait(cases,index:index,token:token,attempt:0)
    }
    private func interactionWait(_ cases:[InteractionCase],index:Int,token:UUID,attempt:Int) {
        DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self] in
            guard let self=self,self.smokeToken==token else { return }
            let item=cases[index]
            if let origin=self.origins[item.publication.id], self.web.url?.port == origin.port, !self.web.isLoading {
                let expected = item.path.components(separatedBy:"?").first ?? item.path
                if self.web.url?.path == "/"+expected {
                    let actions = item.kind == "xml" ? ["content","Bookmark capture","Bookmark reopen","Preparation","Parts Location","Note","sidebar","Preparation","EWD","New"] : (item.kind == "html" ? ["READ ME","Brake","Category links","HTML procedure"] : ["Help","Select date","Search"])
                    self.interactionAction(cases,index:index,token:token,actions:actions,step:0); return
                }
            }
            if attempt >= 29 { self.interactionResult("FAIL",item.publication.id+" procedure load timeout"); self.interactionCase(cases,index:index+1,token:token) }
            else { self.interactionWait(cases,index:index,token:token,attempt:attempt+1) }
        }
    }
    private static let interactionProbe = #"""
    (function(action){
      function walk(w, out){try{out.push(w);for(var i=0;i<w.frames.length;i++)walk(w.frames[i],out);}catch(e){}}
      function visible(e){if(!e)return false;var r=e.getBoundingClientRect(),s=e.ownerDocument.defaultView.getComputedStyle(e);return r.width>0&&r.height>0&&s.visibility!=='hidden'&&s.display!=='none';}
      var list=[];walk(window,list);
      var state={active:false,referenceVisible:false,referenceText:0,referenceURL:'',contentText:0,dropdown:false,links:0,categoryFrames:0,categoryErrors:0,dateSelected:false};
      var proxy=document.getElementById('dialog-body');
      if(proxy){state.active=true;try{var w=proxy.contentWindow,el=w.frameElement;state.referenceVisible=visible(el)&&visible(el.parentElement);state.referenceURL=w.location.href;var sub=[];walk(w,sub);sub.forEach(function(x){try{state.referenceText+=(x.document.body.innerText||'').trim().length;}catch(e){}});}catch(e){}}
      list.forEach(function(w){try{var d=w.document;if(w.name==='contents'&&!proxy)state.contentText=Math.max(state.contentText,(d.body.innerText||'').trim().length);if(/\/repair2\/html\/toc\/(?:sts_)?54\.html$/i.test(w.location.pathname)){var t=d.body?(d.body.innerText||'').trim():'';if(/^Missing local file:/i.test(t))state.categoryErrors++;else if(d.readyState==='complete'&&(t.length>0||d.querySelector('a,img')))state.categoryFrames++;}var date=d.getElementById('teki_date');if(date&&date.value)state.dateSelected=true;var menu=d.getElementById('lewd');if(visible(menu)){state.dropdown=true;state.links+=menu.querySelectorAll('a').length;}}catch(e){}});
      if(action==='probe')return state;
      if(action==='Category links'){
        var links=[];list.forEach(function(w){try{if(!/\/repair2\/html\/toc\/54\.html$/i.test(w.location.pathname))return;Array.from(w.document.querySelectorAll('a,[onclick]')).forEach(function(e){if(links.length<100&&visible(e))links.push({text:(e.innerText||e.textContent||'').trim().slice(0,160),href:e.getAttribute('href')||'',onclick:e.getAttribute('onclick')||''});});}catch(e){}});
        return {found:true,state:state,categoryLinks:links};
      }
      if(action==='HTML procedure'){
        for(var j=0;j<list.length;j++){var f=list[j];try{if(!/\/repair2\/html\/toc\/54\.html$/i.test(f.location.pathname))continue;
          var link=Array.from(f.document.querySelectorAll('a[href]')).find(function(a){return visible(a)&&/frame_rm[a-z0-9]+\.html$/i.test(a.getAttribute('href')||'')&&/PRECAUTION/i.test(a.textContent||'');});
          if(link){state.expectedProcedure=new URL(link.getAttribute('href'),f.location.href).pathname;link.click();return {found:true,state:state};}
        }catch(e){return {found:false,error:String(e),state:state};}}
        return {found:false,state:state};
      }
      if(action==='content')return {found:true,state:state};
      if(action==='Select date'){var date=document.getElementById('teki_date');if(!date)return {found:false,state:state};var opt=Array.from(date.options).find(function(o){return o.value&&!o.disabled;});if(!opt)return {found:false,state:state};date.value=opt.value;date.dispatchEvent(new Event('change',{bubbles:true}));return {found:true,state:state};}
      for(var i=0;i<list.length;i++){try{var w=list[i],d=w.document;if(action==='sidebar'&&w.name!=='local')continue;if(action!=='sidebar'&&action!=='READ ME'&&action!=='Help'&&action!=='Brake'&&action!=='Search'&&w.name!=='global')continue;
        var els=Array.from(d.querySelectorAll('a,button,input[type=button]'));
        var e=action==='Search' ? d.getElementById('btn_search') : els.find(function(x){if(!visible(x))return false;var a=(x.getAttribute('href')||'')+' '+(x.getAttribute('onclick')||'');if(action==='sidebar')return /selectId\s*\(/i.test(a);return (x.textContent||x.value||'').trim().toLowerCase()===action.toLowerCase();});
        if(e){if(action==='Search'){var input=d.getElementById('keyword');if(!input||!state.dateSelected)return {found:false,state:state};input.focus();input.classList.remove('deftxt');input.value='brake';input.dispatchEvent(new Event('input',{bubbles:true}));input.dispatchEvent(new Event('change',{bubbles:true}));input.blur();if(input.value!=='brake'||input.classList.contains('deftxt'))return {found:false,error:'Keyword did not survive input events',state:state};state.keyword=input.value;}e.click();return {found:true,state:state};}
      }catch(e){return {found:false,error:String(e),state:state};}}
      return {found:false,state:state};
    })
    """#
    private func interactionAction(_ cases:[InteractionCase],index:Int,token:UUID,actions:[String],step:Int) {
        guard smokeToken == token else { return }
        guard step < actions.count else { interactionCase(cases,index:index+1,token:token); return }
        let action=actions[step], item=cases[index], label=item.publication.id+" "+action
        interactionAlert=nil
        if action == "Bookmark capture" {
            bookmark { page in
                guard self.smokeToken == token else { return }
                let expected = item.path.components(separatedBy: "?").first ?? item.path
                let actual = page?.relative.components(separatedBy: "?").first ?? ""
                let ok = page?.publication == item.publication.id && actual == expected && page?.relative.contains("parag=") == true
                self.interactionResult(ok ? "PASS" : "FAIL", label + " captured " + (page?.relative ?? "nil"))
                self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1)
            }
            return
        }
        if action == "Bookmark reopen" {
            bookmark { page in
                guard self.smokeToken == token else { return }
                guard let page = page, let origin = self.origins[item.publication.id], let url = URL(string: page.relative, relativeTo: origin)?.absoluteURL else {
                    self.interactionResult("FAIL", label + " missing bookmark address")
                    self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1); return
                }
                self.open(item.publication, relative: item.publication.entry)
                self.waitBookmarkAway(url: url, item: item, token: token, attempt: 0) { ok in
                    self.interactionResult(ok ? "PASS" : "FAIL", label + " reopened captured procedure after leaving it")
                    self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1)
                }
            }
            return
        }
        let beforePopups=Set(popupWindows.keys)
        web.evaluateJavaScript(Self.interactionProbe+"('"+action+"')") { value,error in
            guard self.smokeToken==token else { return }
            if let error=error { self.interactionResult("FAIL",label+" click: "+error.localizedDescription); self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1); return }
            let result=value as? [String:Any] ?? [:]
            if let err=result["error"] as? String { self.interactionResult("FAIL",label+" "+err); self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1); return }
            guard result["found"] as? Bool == true else { self.interactionResult("SKIP",label+" control absent or hidden"); self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1); return }
            if action == "Category links" {
                let links = result["categoryLinks"] as? [[String:String]] ?? []
                fsmLog("[FSM CATEGORY LINKS] %@ %@", label, String(describing: links))
                self.interactionResult(links.isEmpty ? "SKIP" : "PASS", label + " visible controls inventoried \(links.count); destinations not tested")
                self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1); return
            }
            let before=result["state"] as? [String:Any] ?? [:]
            DispatchQueue.main.asyncAfter(deadline:.now()+2) {
                guard self.smokeToken==token else { return }
                self.web.evaluateJavaScript(Self.interactionProbe+"('probe')") { value,error in
                    guard self.smokeToken==token else { return }
                    let state=value as? [String:Any] ?? [:]
                    let active=state["active"] as? Bool ?? false
                    let visible=state["referenceVisible"] as? Bool ?? false
                    let text=state["referenceText"] as? Int ?? 0
                    let content=state["contentText"] as? Int ?? 0
                    let children = self.popupWindows.filter { !beforePopups.contains($0.key) }.compactMap { $0.value.contentView as? WKWebView }
                    fsmLog("[FSM INTERACTION] OBSERVED %@ %@", label,String(describing:state))
                    if let error=error { self.interactionResult("FAIL",label+" probe: "+error.localizedDescription) }
                    else if action=="content" { self.interactionResult(content>0 ? "PASS":"FAIL",label+" main text length \(content)") }
                    else if action=="Select date" {
                        self.interactionResult(state["dateSelected"] as? Bool == true ? "PASS":"FAIL",label+" production date selection")
                    } else if action=="Brake" {
                        let frames=state["categoryFrames"] as? Int ?? 0
                        let errors=state["categoryErrors"] as? Int ?? 0
                        let ok=frames>=2 && errors==0
                        self.interactionResult(ok ? "PASS":"FAIL",label+" category frames \(frames), error frames \(errors)")
                        if !ok { self.captureFailure(self.web,label:label) { self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1) }; return }
                    }
                    else if action=="sidebar" {
                        if before["active"] as? Bool != true { self.interactionResult("SKIP",label+" no open reference to dismiss") }
                        else { self.interactionResult(!active && content>0 ? "PASS":"FAIL",label+" reference dismissal and main content") }
                    } else if ["Preparation","Parts Location","Note"].contains(action) {
                        if let alert=self.interactionAlert { self.interactionResult("SKIP",label+" Toyota notice: "+alert) }
                        else {
                            let expected = action=="Preparation" ? "ppr_frame.html" : action=="Note" ? "note_frame.html" : "pts_frame.html"
                            let url=state["referenceURL"] as? String ?? ""
                            self.interactionResult(active && visible && text>0 && url.contains(expected) ? "PASS":"FAIL",label+" visible expected reference with text")
                        }
                    } else if action=="HTML procedure" {
                        let expected = before["expectedProcedure"] as? String ?? ""
                        if let child = children.first {
                            self.inspectTestPopup(child,label:label,token:token,attempt:0) { self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1) }; return
                        }
                        self.inspectHTMLProcedure(expected:expected,label:label,token:token,attempt:0) { self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1) }; return
                    } else if action=="EWD" {
                        if active { self.interactionResult("FAIL",label+" stale reference remains") }
                        else if !children.isEmpty { self.inspectTestPopup(children[0], label:label, token:token, attempt:0) { self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1) }; return }
                        else if state["dropdown"] as? Bool == true { self.interactionResult("PASS",label+" dropdown visible; destination untested") }
                        else { self.interactionResult("SKIP",label+" dropdown not observed; applicability or timing unverified") }
                    } else if !children.isEmpty { self.inspectTestPopup(children[0], label:label, token:token, attempt:0) { self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1) }; return }
                    else if action=="Search" { self.interactionResult("FAIL",label+" no search window: "+(self.interactionAlert ?? "no Toyota notice")) }
                    else { self.interactionResult("SKIP",label+" no new secondary window observed") }
                    self.interactionAction(cases,index:index,token:token,actions:actions,step:step+1)
                }
            }
        }
    }

    private func waitBookmarkAway(url: URL, item: InteractionCase, token: UUID, attempt: Int, done: @escaping (Bool) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now()+1) {
            guard self.smokeToken == token else { return }
            if self.web.url?.path != url.path && !self.web.isLoading && self.web.url?.port == url.port {
                let relative = String(url.path.dropFirst()) + (url.query.map { "?" + $0 } ?? "") + (url.fragment.map { "#" + $0 } ?? "")
                self.open(item.publication, relative: relative)
                self.waitBookmarkReturn(url: url, token: token, attempt: 0, done: done)
            } else if attempt < 15 { self.waitBookmarkAway(url:url,item:item,token:token,attempt:attempt+1,done:done) }
            else { self.open(item.publication,relative:item.path); done(false) }
        }
    }
    private func waitBookmarkReturn(url: URL, token: UUID, attempt: Int, done: @escaping (Bool) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now()+1) {
            guard self.smokeToken == token else { return }
            self.web.evaluateJavaScript(Self.interactionProbe+"('probe')") { value,error in
                guard self.smokeToken == token else { return }
                let state = value as? [String:Any] ?? [:]
                if !self.web.isLoading && self.web.url?.path == url.path && self.web.url?.query == url.query && error == nil && (state["contentText"] as? Int ?? 0)>0 { done(true) }
                else if attempt < 15 { self.waitBookmarkReturn(url:url,token:token,attempt:attempt+1,done:done) }
                else { done(false) }
            }
        }
    }
    private func inspectHTMLProcedure(expected: String, label: String, token: UUID, attempt: Int, done: @escaping () -> Void) {
        guard smokeToken == token else { return }
        web.evaluateJavaScript(Self.popupProbe) { value,error in
            guard self.smokeToken == token else { return }
            let state = value as? [String:Any] ?? [:]
            let urls = state["urls"] as? [String] ?? []
            let errors = state["errors"] as? [String] ?? []
            let documents = state["documents"] as? [[String:Any]] ?? []
            let expectedSeen = !expected.isEmpty && urls.contains { URL(string:$0)?.path == expected }
            let contentSeen = documents.contains { entry in
                let path = URL(string:entry["url"] as? String ?? "")?.path ?? ""
                return path.contains("/repair2/html/") && !path.contains("/toc/") && (entry["text"] as? Int ?? 0)>100
            }
            let ok = error == nil && expectedSeen && contentSeen && errors.isEmpty && (state["pending"] as? Int ?? 1)==0
            if !ok && attempt<8 { DispatchQueue.main.asyncAfter(deadline:.now()+1) { self.inspectHTMLProcedure(expected:expected,label:label,token:token,attempt:attempt+1,done:done) }; return }
            fsmLog("[FSM HTML PROCEDURE] %@ expected=%@ %@",label,expected,String(describing:state))
            self.interactionResult(ok ? "PASS":"FAIL",label+" expected frame and repair content observed: \(ok)")
            if ok { done() } else { self.captureFailure(self.web,label:label,done:done) }
        }
    }

    private static let popupProbe = #"""
    (function(){
      var result={frames:0, pending:0, errors:[], text:0, svg:0, images:0, urls:[], documents:[]};
      function walk(w){try{var d=w.document,u=w.location.href;result.frames++;result.urls.push(u);
        if(d.readyState!=='complete')result.pending++;
        var t=d.body?(d.body.innerText||'').trim():'';
        result.documents.push({url:u,text:t.length});
        if(/^Missing local file:/i.test(t))result.errors.push(u);
        else if(d.body&&d.body.tagName!=='FRAMESET')result.text+=t.length;
        if(d.documentElement&&d.documentElement.localName==='svg'&&d.documentElement.querySelector('path,line,polyline,polygon,text,g')){var r=w.frameElement?w.frameElement.getBoundingClientRect():{width:w.innerWidth,height:w.innerHeight};if(r.width>0&&r.height>0)result.svg++;}
        Array.from(d.images||[]).forEach(function(i){if(i.complete&&i.naturalWidth>0)result.images++;});
        for(var i=0;i<w.frames.length;i++)walk(w.frames[i]);
      }catch(e){result.errors.push(String(e));}}
      walk(window);return result;
    })()
    """#
    private func captureFailure(_ view: WKWebView, label: String, done: @escaping () -> Void) {
        view.takeSnapshot(with: nil) { image, error in
            if let tiff=image?.tiffRepresentation, let bitmap=NSBitmapImageRep(data:tiff), let data=bitmap.representation(using:.png,properties:[:]) {
                let name=UUID().uuidString+".png"
                FSMLogBuffer.shared.addScreenshot(name,data)
                fsmLog("[FSM SCREENSHOT] %@ %@",label,name)
            } else { fsmLog("[FSM SCREENSHOT] Unavailable %@",label) }
            done()
        }
    }
    private func inspectTestPopup(_ child: WKWebView, label: String, token: UUID, attempt: Int, done: @escaping () -> Void) {
        guard smokeToken == token else { return }
        child.evaluateJavaScript(Self.popupProbe) { value,error in
            guard self.smokeToken == token else { return }
            let state=value as? [String:Any] ?? [:]
            let errors=state["errors"] as? [String] ?? []
            let text=state["text"] as? Int ?? 0
            let svg=state["svg"] as? Int ?? 0
            let pending=state["pending"] as? Int ?? 0
            let ready = !child.isLoading && child.url?.scheme == "http" && pending == 0 && error == nil
            let isEWD=label.hasSuffix(" EWD")
            let valid = isEWD ? svg>0 : text>0 || svg>0
            if attempt<8 && (!ready || (!valid && errors.isEmpty)) {
                DispatchQueue.main.asyncAfter(deadline:.now()+1) { self.inspectTestPopup(child,label:label,token:token,attempt:attempt+1,done:done) }; return
            }
            fsmLog("[FSM POPUP PROBE] %@ %@",label,String(describing:state))
            if ready && errors.isEmpty && valid {
                self.interactionResult("PASS",label+" destination content observed; SVG frames \(svg)"); done()
            } else {
                self.interactionResult("FAIL",label+" missing, empty or incomplete destination: \(errors)")
                self.captureFailure(child,label:label,done:done)
            }
        }
    }
#endif

    func bookmark(completion: @escaping (SavedPage?) -> Void) {
        guard let url = web.url, let p = selected, url.port == origins[p.id]?.port else { completion(nil); return }
        // Older Toyota frames change paragraph IDs without changing the outer URL.
        let js = #"""
        (function(){var u=new URL(location.href); if (typeof g_paraId !== 'undefined' && g_paraId) {u.searchParams.set('parag',g_paraId); u.searchParams.delete('partId'); u.searchParams.delete('illust'); if(typeof g_s1 !== 'undefined' && g_s1) u.searchParams.set('s1',g_s1); else u.searchParams.delete('s1');} var title=[window.g_sectionName,window.g_titleName,window.g_paragraphName].filter(function(v){return typeof v==='string'&&v;}).join(' > '); return [u.pathname+u.search+u.hash,title||document.title];})()
        """#
        var fallbackPath: String = url.path
        if let query = url.query { fallbackPath += "?" + query }
        if let fragment = url.fragment { fallbackPath += "#" + fragment }
        let defaultPath: String = fallbackPath
        let publicationID: String = p.id
        let handler: (Any?, Error?) -> Void = { value, _ in
            let parts: [String]? = value as? [String]
            let path: String = parts?.first ?? defaultPath
            let fallbackTitle: String = self.web.title ?? publicationID
            let title: String = parts?.last ?? fallbackTitle
            let relative: String = String(path.drop(while: { $0 == "/" }))
            let page = SavedPage(publication: publicationID, relative: relative, title: title)
            completion(page)
        }
        web.evaluateJavaScript(js, completionHandler: handler)
    }

    func closeTab(){ for window in Array(popupWindows.values) { window.close() }; home() }
    func home(){
#if DEBUG
        if smokeTesting { fsmLog("[FSM TEST] Cancelled"); smokeToken=nil;smokeTesting=false }
#endif
        notice=nil;selected=nil;web.stopLoading();status="Choose a publication to begin."}
    func printPage(){let op=web.printOperation(with:NSPrintInfo.shared);op.showsPrintPanel=true;op.run()}
    func find(_ text:String){guard !text.isEmpty else{return};web.find(text,configuration:WKFindConfiguration()){ _ in }}
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        let url=action.request.url
        if url?.host == "127.0.0.1",url?.scheme == "http", origins.values.contains(where:{$0.port == url?.port}) {decisionHandler(.allow)}
        else if url?.scheme == "about" || url?.scheme == "blob" || url?.scheme == "data" {decisionHandler(.allow)}
        else {status="External navigation blocked: \(url?.absoluteString ?? "unknown")";decisionHandler(.cancel)}
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!){status=webView.title ?? selected?.id ?? "Ready"
#if DEBUG
        fsmLog("[FSM LOAD] Finished %@", webView.url?.absoluteString ?? "unknown")
#endif
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error){status=error.localizedDescription
#if DEBUG
        fsmLog("[FSM LOAD] %@", error.localizedDescription)
#endif
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){status=error.localizedDescription
#if DEBUG
        fsmLog("[FSM LOAD] %@", error.localizedDescription)
#endif
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard action.targetFrame == nil else { return nil }
        // All Toyota publications can request real secondary windows. Preserve opener and named-window semantics.
        if let url = action.request.url, url.scheme != "about", url.scheme != "data", url.scheme != "blob" {
            guard url.scheme == "http", url.host == "127.0.0.1", origins.values.contains(where: { $0.port == url.port }) else {
#if DEBUG
                fsmLog("[FSM POPUP] Blocked external request: %@", url.absoluteString)
#endif
                return nil }
        }
        // Use the exact configuration provided by WebKit. Do not manually load the request:
        // WebKit must create the opener relationship and initiate navigation itself.
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.navigationDelegate = self
        child.uiDelegate = self
#if DEBUG
        if #available(macOS 13.3, *) { child.isInspectable = true }
#endif
        let width = min(1400, max(400, windowFeatures.width?.doubleValue ?? 1100))
        let height = min(1000, max(300, windowFeatures.height?.doubleValue ?? 760))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Toyota Service Information"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = child
        popupWindows[ObjectIdentifier(child)] = window
        window.center()
        window.makeKeyAndOrderFront(nil)
#if DEBUG
        fsmLog("[FSM POPUP] Created child window: %@", action.request.url?.absoluteString ?? "blank")
#endif
        return child
    }
    func webViewDidClose(_ webView: WKWebView) {
        popupWindows[ObjectIdentifier(webView)]?.close()
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let child = window.contentView as? WKWebView else { return }
        let key = ObjectIdentifier(child)
        guard popupWindows[key] != nil else { return }
        popupWindows.removeValue(forKey: key)
        child.stopLoading()
        child.navigationDelegate = nil
        child.uiDelegate = nil
#if DEBUG
        fsmLog("[FSM POPUP] Closed child window")
#endif
    }
}
struct WebPane:NSViewRepresentable {
    let web:WKWebView
    func makeNSView(context:Context)->WKWebView{web}
    func updateNSView(_ view:WKWebView,context:Context){}
}
struct SavedPage: Codable, Identifiable {
    let publication: String
    let relative: String
    let title: String
    var id: String { publication + "|" + relative }
}
final class BookmarkStore: ObservableObject {
    @Published private(set) var pages: [SavedPage] = []
    init() { if let data = UserDefaults.standard.data(forKey:"fsmBookmarks"), let saved = try? JSONDecoder().decode([SavedPage].self,from:data) { pages = saved } }
    func add(_ page: SavedPage) { if !pages.contains(where:{$0.id == page.id}) { pages.append(page); save() } }
    func remove(_ page: SavedPage) { pages.removeAll{$0.id == page.id}; save() }
    private func save() { if let data = try? JSONEncoder().encode(pages) { UserDefaults.standard.set(data,forKey:"fsmBookmarks") } }
}
struct WorkspaceTab: Identifiable {
    let id = UUID()
    let browser = Browser()
}
struct TabWorkspace: View {
    @State private var manageLibrary = false
    @State private var prompted = false
    @State private var tabs = [WorkspaceTab()]
    @State private var active: UUID?
    @StateObject private var bookmarks = BookmarkStore()
    private var current: UUID? { active ?? tabs.first?.id }
    private func add() { let tab=WorkspaceTab(); tabs.append(tab); active=tab.id }
    private func close(_ id:UUID) {
        guard tabs.count>1, let i=tabs.firstIndex(where:{$0.id == id}) else { return }
        tabs[i].browser.closeTab(); tabs.remove(at:i)
        if current == id { active=tabs[min(i,tabs.count-1)].id }
    }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:6) {
                ScrollView(.horizontal,showsIndicators:false) { HStack(spacing:6) {
                    ForEach(tabs) { tab in
                        HStack(spacing:6) {
                            Button { active=tab.id } label:{ TabCaption(browser:tab.browser).frame(minWidth:100,maxWidth:200) }.buttonStyle(.plain)
                            if tabs.count>1 { Button { close(tab.id) } label:{Image(systemName:"xmark").font(.caption)}.buttonStyle(.plain) }
                        }.padding(8).background(current == tab.id ? Color.accentColor.opacity(0.18) : Color.clear).cornerRadius(6)
                    }
                }}
                Button("Library…") { manageLibrary = true }
                Button(action:add){Image(systemName:"plus")}.keyboardShortcut("t",modifiers:.command).help("New tab")
            }.padding(8)
            Divider()
            ZStack { ForEach(tabs) { tab in
                MainView(browser:tab.browser,bookmarks:bookmarks,isActive:current == tab.id).opacity(current == tab.id ? 1:0).allowsHitTesting(current == tab.id).accessibilityHidden(current != tab.id)
            }}
        }
        .onAppear {
            if !prompted {
                prompted = true
                manageLibrary = tabs.first?.browser.available.isEmpty == true
            }
        }
        .sheet(isPresented: $manageLibrary, onDismiss: {
            for tab in tabs { tab.browser.scan() }
        }) { LibrarySetup() }
    }
}
struct TabCaption: View {
    @ObservedObject var browser: Browser
    var body: some View { Text(browser.selected.map { $0.id + " · " + (browser.web.title ?? "Manual") } ?? "Library").lineLimit(1) }
}
struct MainView:View {
    @ObservedObject var browser: Browser
    @ObservedObject var bookmarks: BookmarkStore
    let isActive: Bool
    @State private var showBookmarks = false
    @State private var bookmarkMessage = ""
    @State private var showBookmarkMessage = false
    @State private var query=""
    @AppStorage("fsmEngine") private var engine = "1UR-FE"
    @AppStorage("fsmYear") private var year = 2013
    @AppStorage("fsmMonth") private var month = 1
    private let engines = ["All engines","1GR-FE","2UZ-FE","1UR-FE","3UR-FE","1VD-FTV"]
    private var matches: [Publication] { Publication.all.filter { p in
        (engine == "All engines" || p.engines.contains(engine)) && (p.bounds?.contains(year * 100 + month) ?? false)
    }}
    private func manualRow(_ p: Publication) -> some View {
        HStack { VStack(alignment:.leading,spacing:4) {
            Text(p.coverage).font(.headline)
            Text("\(p.id) · \(p.detail)").foregroundStyle(.secondary)
            Text(p.engines.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
        }; Spacer(); if browser.available.contains(p.id) { Button("Open manual") { browser.open(p) } } else { Text("Not installed").foregroundStyle(.secondary) } }
        .padding(12).background(Color(nsColor:.controlBackgroundColor)).cornerRadius(8)
    }
    private var navigationBar: some View {
        HStack(spacing:16){Button(action:{browser.home()}){Label("Library",systemImage:"house")};Button(action:{browser.web.goBack()}){Image(systemName:"chevron.left")};Button(action:{browser.web.goForward()}){Image(systemName:"chevron.right")};Button(action:{browser.web.reload()}){Image(systemName:"arrow.clockwise")};Spacer();TextField("Find on page",text:$query).frame(width:180).onSubmit{browser.find(query)};Button("Find"){browser.find(query)};Button(action:{browser.printPage()}){Label("Print / PDF",systemImage:"printer")}.disabled(browser.selected == nil)}.padding(12)
    }
    private var featureBar: some View {
        HStack(spacing:12) {
                Button { browser.bookmark { page in
                    if let page = page { bookmarks.add(page); bookmarkMessage = "Saved: " + page.title } else { bookmarkMessage = "Open a manual page first." }; showBookmarkMessage = true
                }} label: { Label("Bookmark page",systemImage:"bookmark") }.disabled(browser.selected == nil).modifier(ActiveShortcut(active: isActive, key: "d"))
                Button { showBookmarks = true } label: { Label("Bookmarks",systemImage:"book") }
#if DEBUG
                Button(action: exportFSMDiagnostics) { Label("Export diagnostics",systemImage:"doc.text") }
                Button { browser.runSmokeTests() } label: { Label("Test library",systemImage:"checkmark.circle") }.disabled(browser.selected != nil || browser.smokeTesting)
                Button { browser.runInteractionTests() } label: { Label("Test interactions",systemImage:"checklist") }.disabled(browser.selected != nil || browser.smokeTesting)
#endif
                Spacer()
            }.padding(.horizontal,12).padding(.bottom,8)
    }
    private var landingPage: some View {
        ScrollView { VStack(alignment:.leading,spacing:20){
                    VStack(spacing:12) {
                        Image("ToyotaLogo").resizable().scaledToFit().frame(height:82)
                        Image("LandCruiserLogo").resizable().scaledToFit().frame(width:300).padding(10).background(Color.white).cornerRadius(6)
                        Text("200 SERIES · FACTORY SERVICE MANUAL").font(.headline).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity).padding(.vertical,10)
                    Divider()
                    Text("Select your vehicle").font(.title2.bold())
                    HStack(spacing:20) {
                        Picker("Engine",selection:$engine) { ForEach(engines,id:\.self) { Text($0).tag($0) } }
                        Picker("Production year",selection:$year) { ForEach(2007...2021,id:\.self) { Text(String($0)).tag($0) } }
                        Picker("Month",selection:$month) { ForEach(1...12,id:\.self) { Text(Calendar.current.monthSymbols[$0-1]).tag($0) } }
                    }
                    Text("\(browser.available.count) of 6 publications installed").foregroundStyle(.secondary)
                    Text("Matching published date ranges").font(.headline)
                    if matches.isEmpty { Text("No confirmed date-range match in this collection. Browse all publications below.").foregroundStyle(.secondary) }
                    ForEach(matches) { p in manualRow(p) }
                    Divider()
                    Text("All publications").font(.headline)
                    ForEach(Publication.all) { p in manualRow(p) }
                    Text("Date and engine metadata from the archive index, not verified vehicle applicability. Some editions have incomplete date ranges. Japan-market coverage is not established; confirm the original Toyota procedure and production date before use. Later years are not fully covered by the supplied archive index.").font(.callout).foregroundStyle(.secondary)
                }.padding(32).frame(maxWidth:850).frame(maxWidth:.infinity,alignment:.center) }
    }
    private var bookmarksPanel: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text("Bookmarks").font(.title2.bold()); Spacer(); Button("Done") { showBookmarks = false } }
            if bookmarks.pages.isEmpty { Text("No bookmarks yet.").foregroundStyle(.secondary) }
            List(bookmarks.pages) { page in
                HStack { VStack(alignment:.leading) { Text(page.title); Text(page.publication + " · " + page.relative).font(.caption).foregroundStyle(.secondary).lineLimit(1) }; Spacer(); Button("Open") { showBookmarks = false; if let p = Publication.all.first(where:{$0.id == page.publication}) { browser.open(p,relative:page.relative) } }; Button { bookmarks.remove(page) } label: { Image(systemName:"trash") } }
            }
        }.padding(20).frame(minWidth:650,minHeight:400)
    }
    @ViewBuilder private var noticeOverlay: some View {
            if let message = browser.notice {
                ZStack {
                    Color.black.opacity(0.30)
                    VStack(alignment:.leading,spacing:16) {
                        Label("Toyota Service Information",systemImage:"info.circle").font(.headline)
                        Text(message).fixedSize(horizontal:false,vertical:true)
                        HStack { Spacer(); Button("Close") { browser.notice=nil }.keyboardShortcut(.cancelAction) }
                    }.padding(24).frame(width:420).background(Color(nsColor:.windowBackgroundColor)).cornerRadius(12).shadow(radius:16)
                }
            }
    }
    @ViewBuilder private var documentArea: some View {
        if browser.selected != nil { WebPane(web: browser.web) }
        else { landingPage }
    }
    private var workspace: some View {
        VStack(spacing: 0) {
            navigationBar
            featureBar
            Divider()
            documentArea
            Divider()
            HStack { Text(browser.status).lineLimit(1); Spacer() }.font(.caption).padding(8)
        }.frame(minWidth: 900, minHeight: 650)
    }
    var body: some View {
        workspace
            .sheet(isPresented: $showBookmarks) { bookmarksPanel }
            .alert("Bookmark", isPresented: $showBookmarkMessage) {
                Button("OK", role: .cancel) {}
            } message: { Text(bookmarkMessage) }
            .overlay { noticeOverlay }
    }
}
private struct ActiveShortcut: ViewModifier {
    let active: Bool
    let key: KeyEquivalent
    @ViewBuilder func body(content: Content) -> some View {
        if active { content.keyboardShortcut(key, modifiers: .command) }
        else { content }
    }
}
@main struct J200FSMApp:App {var body:some Scene{WindowGroup("J200FSM"){TabWorkspace()}}}

// The release catalog ships with the app. Changing the remote assets alone
// cannot change the expected checksums.
private enum LibraryStore {
    static let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LC200-FSM", isDirectory: true)
    static let manuals = home.appendingPathComponent("Manuals", isDirectory: true)
    static let key = "LC200LocalManuals"
    static let savedKey = "LC200ManualRootsV2"
    static var saved: [String:String] {
        UserDefaults.standard.dictionary(forKey: savedKey) as? [String:String] ?? [:]
    }
    static func discover(_ urls: [URL]) throws -> [String:String] {
        guard let script = Bundle.main.url(forResource: "Discover", withExtension: "sh") else {
            throw NSError(domain: "Library", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing Discover.sh. Clean the build folder and rebuild this project."])
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path] + Publication.all.map { $0.entry } + ["--"] + urls.map { $0.path }
        process.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "HOME":NSHomeDirectory()]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let fields = Array(data).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        guard process.terminationStatus == 0, fields.count.isMultiple(of: 2) else {
            throw NSError(domain:"Library", code:2, userInfo:[NSLocalizedDescriptionKey:"Folder scan failed. Check permissions and try again."])
        }
        var matches = [String:String]()
        for i in stride(from: 0, to: fields.count, by: 2) {
            if let p = Publication.all.first(where: { $0.entry == fields[i] }), matches[p.id] == nil {
                matches[p.id] = fields[i+1]
            }
        }
        return matches
    }
    static var local: URL? {
        guard let path = UserDefaults.standard.string(forKey: key) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    static let catalog = Bundle.main.url(forResource: "Library", withExtension: "catalog")
    static let script = Bundle.main.url(forResource: "Install", withExtension: "sh")
    static let parts: [(String, Int64)] = {
        guard let url = catalog, let data = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return data.split(separator: "\n").dropFirst(2).compactMap { line -> (String, Int64)? in
            let fields = line.split(separator: " ")
            guard fields.count == 3, let bytes = Int64(fields[1]), bytes > 0 else { return nil }
            return (String(fields[2]), bytes)
        }
    }()
    static var total: Int64 { parts.reduce(Int64(0)) { $0 + $1.1 } }
    static func count(_ base: URL) -> Int {
        Publication.all.filter { p in
            FileManager.default.fileExists(atPath: base.appendingPathComponent(p.folder).appendingPathComponent(p.entry).path)
        }.count
    }
    static func run() -> String? {
        guard let catalog = catalog, let script = script else { return "Missing installer resources." }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [script.path, catalog.path, home.path]
        task.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "HOME":NSHomeDirectory()]
        let pipe = Pipe()
        task.standardError = pipe
        do { try task.run() } catch { return error.localizedDescription }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            let detail = String(decoding: data.suffix(500), as: UTF8.self)
            return detail.isEmpty ? "Installation stopped. Check disk space and retry." : detail
        }
        return count(manuals) > 0 ? nil : "No recognized manuals found in the extracted folder."
    }
}

private struct LibrarySetup: View {
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var saved = LibraryStore.saved
    @State private var report = ""
    @State private var running = false
    @State private var received: Int64 = 0
    @State private var problem = ""
    @State private var installed = LibraryStore.count(LibraryStore.manuals)
    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    private func refresh() {
        let folder = LibraryStore.home.appendingPathComponent("parts")
        var sum: Int64 = 0
        for (file, size) in LibraryStore.parts {
            for suffix in ["", ".partial"] {
                let url = folder.appendingPathComponent(file + suffix)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                   let bytes = attrs[.size] as? NSNumber {
                    sum += min(bytes.int64Value, size)
                    break
                }
            }
        }
        received = max(received, sum)
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add Folders"
        panel.message = "Choose Manuals, its parent, or individual publication folders. Command-click to select several."
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        scanning = true
        problem = ""
        report = ""
        Task { @MainActor in
            defer { scanning = false }
            do {
                let matches = try await Task.detached(priority: .userInitiated) {
                    try LibraryStore.discover(urls)
                }.value
                if matches.isEmpty {
                    problem = "No supported opening pages found in \(urls.map { $0.lastPathComponent }.joined(separator: ", ")). Select an extracted publication folder, or its parent. Expected paths include xmlweb/rm0814e/index.html and N00244/pgm/top.html."
                    return
                }
                var updated = saved
                updated.merge(matches) { _, new in new }
                UserDefaults.standard.set(updated, forKey: LibraryStore.savedKey)
                saved = updated
                report = "Found \(matches.count) of \(Publication.all.count) publications in this selection. Choose Done to open the library."
            } catch { problem = error.localizedDescription }
        }
    }
    private func start() {
        problem = ""
        received = 0
        running = true
        Task { @MainActor in
            let result = await Task.detached(priority: .utility) { LibraryStore.run() }.value
            running = false
            if let error = result { problem = error }
            else {
                UserDefaults.standard.removeObject(forKey: LibraryStore.key)
                UserDefaults.standard.removeObject(forKey: LibraryStore.savedKey)
                dismiss()
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("J200FSM Manual Library", systemImage: "books.vertical").font(.title2.bold())
            if scanning {
                ProgressView("Looking for manual opening pages…")
            } else if running {
                ProgressView(value: Double(received), total: Double(LibraryStore.total))
                Text(received >= LibraryStore.total ? "Verifying and extracting manuals…" :
                    "\(format(received)) of \(format(LibraryStore.total)) · Downloading and verifying")
                Text("Keep the app open. Verified parts are reused if you retry.").foregroundStyle(.secondary)
            } else {
                if installed > 0 {
                    Text("\(installed) publications installed on this Mac.")
                } else if LibraryStore.parts.isEmpty {
                    Text("This build has no download catalog. Choose your existing Manuals folder.")
                } else {
                    Text("Download \(format(LibraryStore.total)) from GitHub once, then read the manuals offline. Allow space for both the download and the extracted library.")
                    Button("Download Library", action: start).buttonStyle(.borderedProminent)
                }
                if let local = LibraryStore.local { Text(local.path).font(.caption).textSelection(.enabled) }
                Text("Choose a parent folder or Command-click several manual folders. Files stay where they are.").font(.callout)
                if !report.isEmpty { Text(report).foregroundStyle(.secondary) }
                if !saved.isEmpty {
                    ForEach(Publication.all.filter { saved[$0.id] != nil }) { p in
                        HStack {
                            Text(p.id).font(.caption.bold())
                            let path = saved[p.id] ?? ""
                            Text(path).font(.caption).lineLimit(1).truncationMode(.middle).help(path)
                            Spacer()
                            Button("Forget") {
                                saved.removeValue(forKey: p.id)
                                UserDefaults.standard.set(saved, forKey: LibraryStore.savedKey)
                                report = ""
                            }.font(.caption).help("Remove this link only. Files stay on disk.")
                        }
                    }
                }
                if !problem.isEmpty { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
                Divider()
                HStack {
                    Button("Add Manual Folders…", action: choose)
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(26).frame(width: 490).fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(running || scanning)
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            if running { refresh() }
        }
    }
}
