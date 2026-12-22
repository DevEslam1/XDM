import Flutter
import UIKit
import WebKit

@available(iOS 11.0, *)
public class SwiftWebviewCookieManagerPlugin: NSObject, FlutterPlugin {
    static var httpCookieStore: WKHTTPCookieStore?
    
  public static func register(with registrar: FlutterPluginRegistrar) {
    httpCookieStore = WKWebsiteDataStore.default().httpCookieStore
    
    let channel = FlutterMethodChannel(name: "webview_cookie_manager", binaryMessenger: registrar.messenger())
    let instance = SwiftWebviewCookieManagerPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
        case "getCookies":
            guard let arguments = call.arguments as? NSDictionary else {
                result(FlutterError(code: "INVALID_ARG", message: "Expected dictionary for getCookies", details: nil))
                return
            }
            let url = arguments["url"] as? String
            SwiftWebviewCookieManagerPlugin.getCookies(urlString: url, result: result)
            break
        case "setCookies":
            guard let cookies = call.arguments as? [NSDictionary] else {
                result(FlutterError(code: "INVALID_ARG", message: "Expected array for setCookies", details: nil))
                return
            }
            SwiftWebviewCookieManagerPlugin.setCookies(cookies: cookies, result: result)
            break
        case "hasCookies":
            SwiftWebviewCookieManagerPlugin.hasCookies(result: result)
            break
        case "clearCookies":
            SwiftWebviewCookieManagerPlugin.clearCookies(result: result)
            break
        default:
            result(FlutterMethodNotImplemented)
            break
    }
  }
    
    public static func setCookies(cookies: Array<NSDictionary>, result: @escaping FlutterResult) {
        for cookie in cookies {
            _setCookie(cookie: cookie, result: result)
        }
        result(true)
    }
    
    public static func clearCookies(result: @escaping FlutterResult) {

        guard let store = httpCookieStore else {
            if let cookies = HTTPCookieStorage.shared.cookies {
                for cookie in cookies { HTTPCookieStorage.shared.deleteCookie(cookie) }
            }
            result(nil)
            return
        }
        store.getAllCookies { (cookies) in
            for cookie in cookies {
                store.delete(cookie, completionHandler: nil)
            }
            // delete HTTPCookieStorage all cookies
            if let cookies = HTTPCookieStorage.shared.cookies {
                for cookie in cookies {
                    HTTPCookieStorage.shared.deleteCookie(cookie)
                }
            }
            result(nil)
        }
    }
    
    public static func hasCookies(result: @escaping FlutterResult) {
        guard let store = httpCookieStore else {
            let isEmpty = HTTPCookieStorage.shared.cookies?.isEmpty ?? true
            result(!isEmpty)
            return
        }
        store.getAllCookies { (cookies) in
            var isEmpty = cookies.isEmpty
            if isEmpty {
                // If it is empty, check whether the HTTPCookieStorage cookie is also empty.
                isEmpty = HTTPCookieStorage.shared.cookies?.isEmpty ?? true
            }
            result(!isEmpty)
        }
    }
    
    private static func _setCookie(cookie: NSDictionary, result: @escaping FlutterResult) {
        guard let name = cookie["name"] as? String,
              let value = cookie["value"] as? String,
              let store = httpCookieStore else {
            return
        }
        let domain = cookie["domain"] as? String
        let expiresDate = cookie["expires"] as? Double
        let isSecure = cookie["secure"] as? Bool
        let isHttpOnly = cookie["httpOnly"] as? Bool
        let origin = cookie["origin"] as? String
        
        var properties: [HTTPCookiePropertyKey: Any] = [:]
        properties[.name] = name
        properties[.value] = value
        properties[.path] = cookie["path"] as? String ?? "/"
        if let domain = domain {
            properties[.domain] = domain
        }
        if let origin = origin {
            properties[.originURL] = origin
        }
        if let expiresDate = expiresDate {
            properties[.expires] = Date(timeIntervalSince1970: expiresDate)
        }
        if isSecure == true {
            properties[.secure] = "TRUE"
        }
        if isHttpOnly == true {
            properties[.init("HttpOnly")] = "YES"
        }
        
        guard let httpCookie = HTTPCookie(properties: properties) else {
            return
        }
        
        store.setCookie(httpCookie)
    }
    
    public static func getCookies(urlString: String?, result: @escaping FlutterResult) {
        // map empty string and nil to "", indicating that no filter should be applied
        let url = urlString.map{ $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""

        // ensure passed in url is parseable, and extract the host
        let host = URL(string: url)?.host

        guard let store = httpCookieStore else {
            result(NSMutableArray())
            return
        }
       
        // fetch and filter cookies from WKHTTPCookieStore
        store.getAllCookies { (wkCookies) in
                    
            func matches(cookie: HTTPCookie) -> Bool {
                if url == "" {
                    return true
                }
                guard let rawHost = host else {
                    return false
                }
                let cleanHost = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let cleanDomain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if cleanHost.isEmpty || cleanDomain.isEmpty {
                    return false
                }
                // RFC 6265 domain-suffix matching
                return cleanHost == cleanDomain || cleanHost.hasSuffix("." + cleanDomain)
            }
                                        
            var cookies = wkCookies.filter{ matches(cookie: $0) }
    
            // If the cookie value is empty in WKHTTPCookieStore,
            // get the cookie value from HTTPCookieStorage
            if cookies.count == 0 {
                if let httpCookies = HTTPCookieStorage.shared.cookies {
                    cookies = httpCookies.filter{ matches(cookie: $0) }
                }
            } 
            let cookieList: NSMutableArray = NSMutableArray()
            cookies.forEach{ cookie in 
                cookieList.add(_cookieToDictionary(cookie: cookie))
            }
            result(cookieList)
        }
    }
    
    public static func _cookieToDictionary(cookie: HTTPCookie) -> NSDictionary {
        let result : NSMutableDictionary =  NSMutableDictionary()
        
        result.setValue(cookie.name, forKey: "name")
        result.setValue(cookie.value, forKey: "value")
        result.setValue(cookie.domain, forKey: "domain")
        result.setValue(cookie.path, forKey: "path")
        result.setValue(cookie.isSecure, forKey: "secure")
        result.setValue(cookie.isHTTPOnly, forKey: "httpOnly")
        
        if let expiredDate = cookie.expiresDate?.timeIntervalSince1970 {
            result.setValue(Int(expiredDate), forKey: "expires")
        }
        
        return result;
    }
}
