# 原生热水客户端

iOS 16.0 起，SwiftUI + URLSession + CryptoKit + Keychain + CoreBluetooth，无第三方 App 依赖，无广告、WebView 或统计 SDK。协议依据为仓库根目录的 `PROTOCOL_SPEC.md` 与 `analysis/protocol_reference.py`。BLE 指令逐字节透传服务器下发的 Hex，不推测金额、ISN、帧内密钥或分片规则。

## 构建与运行

直接用 Mac 的 Xcode 打开 `WaterClient.xcodeproj`，选择共享 Scheme **WaterClient**。工程已包含源码、测试资源和最低系统版本，不需要 XcodeGen、CocoaPods 或 Swift Package 下载。真机运行时在 Signing & Capabilities 中选择自己的 Team；如 Bundle ID 冲突，修改为自己的唯一标识。模拟器可验证 UI 和离线测试，BLE 连接需使用真机。

```sh
cd ios_client
xcodebuild build -project WaterClient.xcodeproj -scheme WaterClient \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO

# 自动选择已安装的 iPhone 模拟器，运行全部离线 XCTest
bash tools/ci_test.sh
```

仓库含 `.github/workflows/build-ios.yml`，在 macOS 15 runner 运行全部 XCTest，按测试源码中的用例数量核验通过计数，再执行真机 Release 无签名构建并打包 `WaterClient.ipa`。工作流与工程均固定 Swift 5.0 / minimal 并发检查。CI 不需要服务端账号，不连接真实水表。`project.yml` 是可选的 XcodeGen 描述；也可用 Python 标准库执行 `python3 tools/generate_project.py` 重建已提交的 `.xcodeproj`。添加 Swift 测试或源码后运行该生成器，使工程文件保持同步。

Actions 成功后下载 `WaterClient-ipa` 构件，包含 IPA 和 SHA-256。该 IPA 未签名，需通过侧载工具或自己的 Apple 开发证书重新签名后安装；不能直接安装到普通 iPhone。构件保留 14 天。

## 使用顺序

1. 输入手机号，获取验证码并登录。首次使用按服务端要求选择学校/楼栋/宿舍地址，点击“绑定当前地址”。页面保留业务 `code/msg`。
2. 选择常用设备。没有常用设备时，可输入已知的服务端 `deviceInfId` 和 `deviceWayId`；不能以广播名代替这些 ID。
3. 如需手动绑定，选择目标设备后扫描附近水表，点击对应广播名。列表展示广播名、外设 UUID、RSSI；勾选表示已绑定。绑定保存 `deviceInfId → CBPeripheral.identifier`，下次先直连，8 秒未就绪则转扫描。
4. 点击“开始用水”，保持 App 前台；结束时点击“结束结算”。“异常补单 / 强制结算”仅查询、关闭、结算和清理，不下新订单。可展开实时日志并一键复制 HTTP 状态及 BLE Write/Notify Hex。

自动识别同时检查广播 localName 与 peripheral.name，忽略大小写匹配 `diMac` 去冒号后的最后六位，或匹配 `diNum`。例如 `B8:7C:6F:90:12:61 → 901261`。扫描只监听 FEE9、FF12。iOS 不使用 Android MAC 作为 CoreBluetooth 外设标识。

| 厂商 | Service | Write | Notify | 首选写法 |
|---|---|---|---|---|
| HNH | 0000FEE9-0000-1000-8000-00805F9B34FB | D44BC439-ABFD-45A2-B575-925416129600 | D44BC439-ABFD-45A2-B575-925416129601 | withoutResponse |
| 欣纳 | 0000FF12-0000-1000-8000-00805F9B34FB | 0000FF01-0000-1000-8000-00805F9B34FB | 0000FF02-0000-1000-8000-00805F9B34FB | withResponse |

## 实现索引

| 文件 | 职责 |
|---|---|
| `WaterClient/ProtocolCodec.swift` | 表单 sign、encodeURIComponent 编码、长度前缀 canonical、Hex/XOR 修复、超时策略 |
| `WaterClient/EnhancedSigner.swift` | Keychain P-256 密钥、SPKI 公钥、DER ECDSA 证明和签名头 |
| `WaterClient/NetworkClient.swift` | 登录/学校/业务 API、拒绝重定向、policy/challenge/register、时钟偏移、4601–4606 重绑 |
| `WaterClient/WaterBleManager.swift` | 单连接串行队列、扫描/持久绑定、订阅、写入、背压、重发、原始帧日志 |
| `WaterClient/HotWaterController.swift` | 两家厂商全流程、历史账单、自检、预扣、结算、清零与崩溃恢复 |
| `WaterClient/Storage.swift` | Keychain 会话/私钥、带文件保护的原子交易日志 |
| `WaterClient/Views.swift` | 登录、学校选择、设备/附近水表、控水、账单、复制诊断台 |
| `WaterClientTests/` | Python 向量、真实 CryptoKit 验签、离线 HTTP 编排、模拟 BLE/存储故障测试 |

第一层签名固定 `platform=Android,nversion=3.2.0`；第二层签名哈希实际发送的同一份表单 Body。私钥和 token 不写入诊断日志。登录设备 ID 和水表绑定保存在 UserDefaults；会话、enrollment/request 密钥、增强绑定保存在本机 Keychain。

## 交易恢复约束

同步原子写入 `Application Support/water-transaction.json` 的时点包括：下单前意图、收到订单 ID、开始开阀、收到完整 `preBalanceByte`、云结算成功、清零完成。账号必须与日志中的 userId 一致。重启优先恢复未闭环交易；意外断连自动尝试一次恢复，失败后保留记录，可手动重试。

HNH 正常链为初始化 → 握手 → 查旧账 → `_8` 读状态 → 必要时结旧账 → 请求新 `_7` 清零 → 再握手 → `useEquipment` → `_5`/可选 `_6` → `_2` 开阀 → `blefHandleReq` → `_4` 关阀 → `endEquipment` → 请求新 `_7` 清零 → 账单。欣纳保留首次握手回包，旧账走 `_2`，开阀走 `_3`，正常结束可写 `_5`。

增强签名失效会重新登记公钥；下单/结算请求不会因 4601–4606 自动重放。下单响应缺少开阀帧时，仅在旧订单已确认结清并清理后允许下一轮前台下单，最多五轮。网络超时不代表请求未执行，保留订单意图供查询恢复。结算只对服务器明确返回“网络开小差”且 15 秒内失败的情况按协议最多重试三次；传输超时不盲目重试。

主动结账通知先同步落盘；当前 BLE 会话仍有效时，复用当前握手回包直接查询一次未结账单，再提交保存的结账帧，随后清零/收尾，不调用初始化接口、不重新握手、不重复写 `_4`。重复通知会合并；查询过程中到达的主动结账帧也优先使用。云端订单上下文采用 `listBillingDetailSettlement[0]` 的非空字段，兼容嵌套 `data` 和数值字段，再回退云端顶层字段与本地值，不因订单号变化中断。已保存完整结账帧与订单标识时，即使列表为空，也将该上下文交给 `endEquipment` 确认，不再重复关阀。

只有会话失效或 HNH 拒绝关阀且没有已保存的结账帧时才重建 fresh-session；每轮最多三次，自动恢复共享同一计数，耗尽后停止请求并提示手动检查，用户手动重试才开启新一轮。云端已结算而清零失败时，落盘状态为 `cleanupPending`，恢复只查占用和清零；仅在连接失效时重连，不再次调用 `endEquipment/useEquipment`。若云端返回 2001，立即停止设备指令并保留占用详情。缺少结账帧与可用订单上下文或交易文件损坏时，保留记录并阻止新预扣。账单依据 `queryId` 查询，绝不以 `orderNum` 代替。未闭环交易存在时禁用退出登录。

`endEquipment` 成功与实际到账仍需核对服务器账单；未知的服务端幂等性和不存在的固定 `refundAmount` 字段没有被假定。当前协议没有证明后台心跳、BLE 分片或所有 Notify 的请求关联字段，因此客户端保持前台，使用已还原的串行收发行为；超过 CoreBluetooth 单帧写入上限会停止发送。

## 离线验证与验收边界

```sh
# Windows / macOS 均可运行；不修改 Python 参考实现
python3 tools/protocol_vectors.py --check
```

测试向量包含文档 SHA-256 常量、稳定大小写排序/空值/公共字段覆盖、Unicode 与保留字符表单编码、canonical、完整增强请求签名消息以及 HNH 缺头 XOR 修复。Swift XCTest 还覆盖持久私钥与 DER/SPKI 验签、无真实网络的 enrollment→policy→challenge→register、120 秒时钟校准、4602 重绑、拒绝重定向、HNH/欣纳开关水、落盘失败、结算超时、清零失败、崩溃恢复及占用停止。

已在 GitHub Actions 的 `macos-15` / Xcode 16.4（16F6）环境完成编译：15/15 XCTest 通过，真机 Release 使用 iPhoneOS 18.5 SDK 构建成功，最低系统仍为 iOS 16.0，并生成无签名 IPA。[首次成功的完整 CI 记录](https://github.com/CaoLiang114/WaterClient/actions/runs/48328839346)包含测试与构建结果；后续提交请查看仓库 Actions 的最新运行及构件。

Windows 本地还完成了 Python 参考向量与 Swift 语法检查。用户真机已验证登录、公钥登记、蓝牙名称匹配、历史旧单结算、下单及开阀；本次关水修复新增了主动通知、云端订单覆盖、保存帧复用和三次恢复上限的回归用例。新 IPA 需重新签名安装，并再次验证关水、清零及到账。模拟测试不能替代这些实测。
