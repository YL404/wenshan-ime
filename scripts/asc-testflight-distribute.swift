#!/usr/bin/env swift
// 等待刚刚上传到 App Store Connect 的 TestFlight Build 处理完成，
// 自动写入中文更新说明（可选）并加入指定内测组（未指定时默认首个内部测试组）。
// 凭据优先从环境变量 ASC_KEY_FILE / ASC_KEY_ID / ASC_ISSUER_ID 读取，
// 否则按 ASC_KEYCHAIN_ITEM / ASC_KEYCHAIN_ACCOUNT 从 macOS 登录钥匙串读取，不落盘明文、不打印密钥。

import CryptoKit
import Foundation

struct Credentials {
    let keyID: String
    let issuerID: String
    let privateKeyPEM: String
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("错误: \(message)\n".utf8))
    exit(1)
}

func info(_ message: String) {
    print(message)
    fflush(stdout)
}

func loadCredentials() -> Credentials {
    let env = ProcessInfo.processInfo.environment
    if let path = env["ASC_KEY_FILE"], !path.isEmpty,
       let keyID = env["ASC_KEY_ID"], !keyID.isEmpty,
       let issuerID = env["ASC_ISSUER_ID"], !issuerID.isEmpty,
       let pem = try? String(contentsOfFile: path, encoding: .utf8), !pem.isEmpty
    {
        return Credentials(keyID: keyID, issuerID: issuerID, privateKeyPEM: pem)
    }

    guard let account = env["ASC_KEYCHAIN_ACCOUNT"], !account.isEmpty,
          let service = env["ASC_KEYCHAIN_ITEM"], !service.isEmpty
    else {
        fail("缺少 App Store Connect 凭据：请设置 ASC_KEY_FILE / ASC_KEY_ID / ASC_ISSUER_ID，或在 signing.local.env 中配置 ASC_KEYCHAIN_ITEM / ASC_KEYCHAIN_ACCOUNT")
    }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    proc.arguments = ["find-generic-password", "-a", account, "-s", service, "-w"]
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = Pipe()
    do {
        try proc.run()
        proc.waitUntilExit()
    } catch {
        fail("读取钥匙串失败: \(error)")
    }
    guard proc.terminationStatus == 0 else {
        fail("找不到钥匙串条目 \(service)")
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    guard let dict = try? JSONDecoder().decode([String: String].self, from: data),
          let keyID = dict["keyID"], !keyID.isEmpty,
          let issuerID = dict["issuerID"], !issuerID.isEmpty,
          let pem = dict["privateKeyPEM"], !pem.isEmpty
    else {
        fail("钥匙串条目 \(service) 缺少 keyID / issuerID / privateKeyPEM")
    }
    return Credentials(keyID: keyID, issuerID: issuerID, privateKeyPEM: pem)
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func makeJWT(credentials: Credentials) -> String {
    let now = Int(Date().timeIntervalSince1970)
    guard let header = try? JSONSerialization.data(withJSONObject: [
        "alg": "ES256",
        "kid": credentials.keyID,
        "typ": "JWT",
    ]),
          let claims = try? JSONSerialization.data(withJSONObject: [
        "iss": credentials.issuerID,
        "iat": now - 10,
        "exp": now + 600,
        "aud": "appstoreconnect-v1",
    ]),
          let key = try? P256.Signing.PrivateKey(pemRepresentation: credentials.privateKeyPEM),
          let signature = try? key.signature(for: Data("\(base64URL(header)).\(base64URL(claims))".utf8))
    else {
        fail("无法签发 App Store Connect JWT")
    }
    let signingInput = "\(base64URL(header)).\(base64URL(claims))"
    return "\(signingInput).\(base64URL(signature.rawRepresentation))"
}

struct HTTPResult {
    let status: Int
    let body: Data
}

func ascRequest(
    method: String,
    path: String,
    body: [String: Any]? = nil,
    credentials: Credentials
) -> HTTPResult {
    guard let url = URL(string: "https://api.appstoreconnect.apple.com" + path) else {
        fail("无效路径: \(path)")
    }
    var req = URLRequest(url: url)
    req.httpMethod = method
    req.setValue("Bearer \(makeJWT(credentials: credentials))", forHTTPHeaderField: "Authorization")
    if let body {
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    }

    let sema = DispatchSemaphore(value: 0)
    var outStatus = 0
    var outData = Data()
    var outError: Error?

    URLSession.shared.dataTask(with: req) { data, response, error in
        outData = data ?? Data()
        outStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
        outError = error
        sema.signal()
    }.resume()
    sema.wait()

    if let outError {
        fail("网络请求失败 (\(method) \(path)): \(outError.localizedDescription)")
    }
    return HTTPResult(status: outStatus, body: outData)
}

func jsonDict(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

// MARK: - 参数解析

let env = ProcessInfo.processInfo.environment
var bundleID = env["IOS_BUNDLE_ID"] ?? ""
var buildNumber = ""
var groupName = env["TESTFLIGHT_GROUP"] ?? ""
var whatsNew = ""
var timeoutSeconds = 600

var args = Array(CommandLine.arguments.dropFirst())
var i = 0
while i < args.count {
    let arg = args[i]
    func nextValue() -> String {
        guard i + 1 < args.count else { fail("\(arg) 缺少参数值") }
        i += 1
        return args[i]
    }
    switch arg {
    case "--bundle-id": bundleID = nextValue()
    case "--build-number": buildNumber = nextValue()
    case "--group": groupName = nextValue()
    case "--whats-new": whatsNew = nextValue()
    case "--timeout": timeoutSeconds = Int(nextValue()) ?? 600
    default: fail("未知参数: \(arg)")
    }
    i += 1
}

guard !bundleID.isEmpty else {
    fail("必须传入 --bundle-id（或在环境变量中设置 IOS_BUNDLE_ID）")
}

guard !buildNumber.isEmpty else {
    fail("必须传入 --build-number")
}

let credentials = loadCredentials()

// 1. 查找 App ID
let appRes = ascRequest(
    method: "GET",
    path: "/v1/apps?filter[bundleId]=\(bundleID)",
    credentials: credentials
)
guard (200..<300).contains(appRes.status),
      let appData = (jsonDict(appRes.body)["data"] as? [[String: Any]])?.first,
      let appID = appData["id"] as? String
else {
    fail("找不到 Bundle ID 为 \(bundleID) 的 App (HTTP \(appRes.status))")
}

// 2. 查找目标 Beta Group
let groupRes = ascRequest(
    method: "GET",
    path: "/v1/apps/\(appID)/betaGroups",
    credentials: credentials
)
guard (200..<300).contains(groupRes.status),
      let groups = jsonDict(groupRes.body)["data"] as? [[String: Any]],
      !groups.isEmpty
else {
    fail("未找到 TestFlight 测试组，请先在 App Store Connect 创建至少一个内部测试组")
}

let selectedGroup = groups.first {
    (($0["attributes"] as? [String: Any])?["name"] as? String) == groupName
} ?? groups.first {
    (($0["attributes"] as? [String: Any])?["isInternalGroup"] as? Bool) == true
} ?? groups[0]

let groupID = selectedGroup["id"] as! String
let groupAttrs = selectedGroup["attributes"] as? [String: Any]
let resolvedGroupName = (groupAttrs?["name"] as? String) ?? groupID
let isInternalGroup = (groupAttrs?["isInternalGroup"] as? Bool) ?? false
let hasAccessToAllBuilds = (groupAttrs?["hasAccessToAllBuilds"] as? Bool) ?? false
info("目标测试组: \(resolvedGroupName) (\(groupID), internal=\(isInternalGroup), autoDistribute=\(hasAccessToAllBuilds))")

// 3. 轮询等待 Build 处理完成（PROCESSING -> VALID）
let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
var buildID: String?

while Date() < deadline {
    let buildsRes = ascRequest(
        method: "GET",
        path: "/v1/builds?filter[app]=\(appID)&filter[version]=\(buildNumber)&limit=5",
        credentials: credentials
    )
    if (200..<300).contains(buildsRes.status),
       let list = jsonDict(buildsRes.body)["data"] as? [[String: Any]],
       let found = list.first,
       let id = found["id"] as? String
    {
        let attrs = found["attributes"] as? [String: Any]
        let state = (attrs?["processingState"] as? String) ?? "UNKNOWN"
        if state == "VALID" {
            buildID = id
            info("Build \(buildNumber) 已处理完成 (VALID)")
            break
        }
        if state == "FAILED" || state == "INVALID" {
            fail("Build \(buildNumber) 在 App Store Connect 处理失败 (\(state))")
        }
        info("Build \(buildNumber) 处理中 (\(state))，10 秒后重试…")
    } else {
        info("等待 Build \(buildNumber) 出现在 App Store Connect，10 秒后重试…")
    }
    Thread.sleep(forTimeInterval: 10)
}

guard let buildID else {
    fail("等待 Build \(buildNumber) 处理超时（\(timeoutSeconds)s）")
}

// 4. 可选写入中文测试说明（What to Test）
if !whatsNew.isEmpty {
    let locRes = ascRequest(
        method: "GET",
        path: "/v1/builds/\(buildID)/betaBuildLocalizations",
        credentials: credentials
    )
    let existingLocs = (jsonDict(locRes.body)["data"] as? [[String: Any]]) ?? []
    if let zh = existingLocs.first(where: {
        (($0["attributes"] as? [String: Any])?["locale"] as? String) == "zh-Hans"
    }), let locID = zh["id"] as? String {
        let patchRes = ascRequest(
            method: "PATCH",
            path: "/v1/betaBuildLocalizations/\(locID)",
            body: [
                "data": [
                    "type": "betaBuildLocalizations",
                    "id": locID,
                    "attributes": ["whatsNew": whatsNew],
                ]
            ],
            credentials: credentials
        )
        if (200..<300).contains(patchRes.status) {
            info("已更新中文测试说明")
        }
    } else {
        let postRes = ascRequest(
            method: "POST",
            path: "/v1/betaBuildLocalizations",
            body: [
                "data": [
                    "type": "betaBuildLocalizations",
                    "attributes": [
                        "locale": "zh-Hans",
                        "whatsNew": whatsNew,
                    ],
                    "relationships": [
                        "build": [
                            "data": [
                                "type": "builds",
                                "id": buildID,
                            ]
                        ]
                    ],
                ]
            ],
            credentials: credentials
        )
        if (200..<300).contains(postRes.status) {
            info("已写入中文测试说明")
        }
    }
}

// 5. 将 Build 加入指定测试组（已开启自动分发的内部测试组会自动获取所有有效构建，无需重复绑定）
if isInternalGroup && hasAccessToAllBuilds {
    info("内部测试组「\(resolvedGroupName)」已开启自动分发，Build \(buildNumber) 已自动可用")
    exit(0)
}

let addRes = ascRequest(
    method: "POST",
    path: "/v1/betaGroups/\(groupID)/relationships/builds",
    body: [
        "data": [
            ["type": "builds", "id": buildID]
        ]
    ],
    credentials: credentials
)

if (200..<300).contains(addRes.status) || addRes.status == 409 {
    info("已将 Build \(buildNumber) 分发至 TestFlight 测试组「\(resolvedGroupName)」")
    exit(0)
}

let errBody = String(data: addRes.body, encoding: .utf8) ?? ""
fail("加入测试组失败 (HTTP \(addRes.status)): \(errBody)")
