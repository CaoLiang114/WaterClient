# U易 Android 3.2.0 水控协议规格

分析日期：2026-12-09。目标：以 Swift、URLSession、CoreBluetooth 实现短信登录、选择水表、开水、关水及云端结算的极简客户端。

**适用样本**：工作区原本没有 `uy.apk`，本次将用户指定的 `D:\下载\com.zdtc.ue.school.apk` 原样复制为 `uy.apk`。包名 `com.zdtc.ue.school`，`versionName=3.2.0`，`versionCode=101`，141,305,290 字节，SHA-256：

```text
7faeb867abd0bbe840c7bb01d7b3ec6aba6c27af18d659a019d25e78e6fa11a4
```

**证据等级**：本文的接口、字段、算法及分支来自该 APK 的静态代码；“待验证”表示缺少服务端响应或实体水表证据。未登录业务服务器、未发送验证码、未下单扣费、未操作水表。示例中的手机号、时间和帧是合成测试数据。

**还原边界**：已还原 Android 客户端执行的主链路及恢复分支。设备命令由云端生成，客户端只透传 Hex；APK 不包含其内部金额编码、服务器密钥或完整设备固件协议。实现 iOS 可以沿用这套透传方式，但不能据此声称已恢复云端命令内部每个字节，也不能保证未实测的服务端/iOS 兼容性。

## 1. 架构概览

### 1.1 原生水控，另有通用 WebView

主链路：

```mermaid
flowchart LR
    UI[原生 Compose 页面] --> API[Api / ApiClient]
    API --> S[HTTPS 云端：鉴权、生成命令、订单、结算]
    UI --> F[HnhBleFlow / XnBleFlow / HotWaterBleSession]
    F --> B[DeviceBleManager → BleBridge]
    B --> U[UTS Bluetooth 模块 → Android GATT]
    U --> M[BLE 水表]
    W[通用 WebView] --> J[UYNativeBridge：授权码、扫码、页面等]
```

`BleBridge` 的名称容易误导：它是 Kotlin 调用 `uts.sdk.modules.utsBluetooth.BleManager` 的适配层，不是 JavaScript 蓝牙桥。水控页面直接调用原生 BLE 流程。通用 WebView 暴露的 8 个业务命令里没有蓝牙扫描、连接或写指令命令。

依据：[DevicePagesKt](decompiled_src/sources/com/zdtc/ue/nativepreview/pages/impl/DevicePagesKt.java)、[BleBridge](decompiled_src/sources/com/zdtc/ue/nativepreview/ble/BleBridge.java)、[WebPageScreenKt](decompiled_src/sources/com/zdtc/ue/nativepreview/ui/WebPageScreenKt.java)。

### 1.2 域名与版本差异

| Origin | 本样本用途 |
| --- | --- |
| `https://uyschool.uyxy.xin` | 本文登录、设备、订单、结算及增强签名 API 的主站 |
| `https://h5.uyxy.xin:9000` | ApiClient 将 `/ue/app/study`、`/ue/app/sport` 及其子路径路由至此；域名含 h5 并不意味着水控由 H5 执行 |
| `https://uyschool.uyxy.xin:9091/` | 隐私、协议及第三方 SDK 说明等 HTML |
| `http://ddns.uyxy.xin:247` | `WasherEnvironment`、`WashingBleFlow` 的洗衣设备测试环境常量 |
| `ddns.uyxy.xin:10007` | 用户抓包线索；未在本次 7 个 DEX 字符串中发现该 URL/端口组合，不能替换成本文水控 API 地址 |

水控主站路径由 `ApiClient.execute` 选择；未发现要求添加 `Authorization: Bearer`、`Token` 或 `Sign` HTTP 头。常规 `token`、`userId`、`sign` 是表单字段，增强签名另有 `X-UE-*` 头。

### 1.3 加固及资源检查

- Manifest Application 为 `com.zdtc.ue.nativepreview.NativePreviewApp`，入口为同包 `MainActivity`，`allowBackup=false`、`usesCleartextTraffic=false`。
- 7 个标准 `dex\n037\0` DEX；业务类名、字符串、方法体可读取。未发现 `libjiagu*`、`libshell*`、`libexec*`、`libDexHelper*`、`libsecneo*`、`libprotect*`、乐固 Stub 等常见壳证据，**没有依据认定使用了腾讯乐固、360、梆梆或爱加密强壳**。
- 原生库主要与广告、安全 SDK、扫描及语音识别有关；`libadscope_security.so`、`libpanglearmor.so` 等单独存在不足以判定业务 DEX 加壳。
- `assets/` 有 130 项，以广告素材、Lottie、语音模型为主；未发现完整未加密的业务 HTML/JS 前端包。广告 `omsdk-v1.js` 不是水控前端。资源与 DEX 的域名检索已完成。
- 本次使用 [JADX 官方发布](https://github.com/skylot/jadx/releases/tag/v1.5.7) 1.5.7。CLI 无包排除选项，实际通过 JADX Java API 的 `setClassFilter` 导出 `com.zdtc.*`，关闭依赖导出，再定向补导 `com.ue.security.*`、`uts.sdk.modules.utsBluetooth.*`；无关 AndroidX、Kotlin、Google 和广告包不作为源码导出主体。
- 正常反编译输出：`decompiled_src/`。全局错误数 180，包含协程/Compose/依赖处理错误；不是壳证据。关键方法另导出 SIMPLE 形式至 `analysis/simple_src/`，并保存 6 个关键类的原始 Smali 至 `analysis/smali/`。SIMPLE 仍有 5 个错误计数，不能直接编译其伪 Java；`EnhancedRequests.bind` 应以保留的指令转储/Smali 为准。

原始清单：[apk_inventory.json](analysis/apk_inventory.json)、[apk_entries.txt](analysis/apk_entries.txt)、[AndroidManifest.xml](decompiled_src/resources/AndroidManifest.xml)。

## 2. HTTP API 与签名

### 2.1 公共传输契约

以下表格路径均相对于 `https://uyschool.uyxy.xin`，均为 **POST**，无业务 Query，Body 为 UTF-8 `application/x-www-form-urlencoded; charset=UTF-8`，`Accept: application/json`。字段值统一是字符串。所有请求都先执行下述 `signedFields`，然后编码 Body，再计算可选的增强 HTTP 头。

连接超时 10 秒；普通读取超时 15 秒；`useDeviceInitInfo`、`uesDeviceQueryNoSettlement`、`useEquipment`、`endEquipment`、`blefHandleReq`、`hnhClearOrder` 读取超时 30 秒。Android 禁止自动跟随 HTTP 重定向。水控普通请求实际使用 `HttpURLConnection`；OkHttp 在此类中主要用于音频上传，未发现水控依赖 OkHttp Interceptor 的实现。

公共表单：

| 字段 | 规则 |
| --- | --- |
| `dateTime` | 本地 Unix 毫秒十进制字符串，每次请求重建 |
| `platform` | 本 APK 固定 `Android`；`iOS` 值是否被服务器接受待验证 |
| `nversion` | 本 APK 固定 `3.2.0` |
| `token`、`userId` | 已登录时添加；短信发送和初次登录不添加 |
| `sign` | 64 位小写十六进制 SHA-256，见下文 |

没有发现登录密码的 AES/MD5 预处理；本版 UI 的主要登录是短信验证码。不能从接口名称 `register` 推断这是仅新用户注册。

响应通常为 `{"code":0,"msg":"...","data":{...}}`。必须保留外层 `code` 和原始响应，不能只解析 `data`。`Api.post` 对 `2001/123/1234` 返回原始外层对象，其余通常返回 `data`；`postAllowing` 返回 `(code, data对象)`。`data` 若是数组或标量，Api 将其包在 `{"data":原值}`。

| code | 客户端行为 |
| --- | --- |
| `0` | 成功；`DeviceUseApi.requireSuccess` 只接受此成功码 |
| `111` | 登录完成但需选学校；给 data 增加 `selectSch=true` |
| `119` | 通用 Api 允许返回，不能将其自动当作设备操作成功 |
| `107` | 会话过期，清理活动任务并重新登录；退出接口可专门容忍它 |
| `112` | 转实名认证流程 |
| `199` | 签名错误 |
| `299` | `data.jump_address` 要求打开网页；不是水控成功 |
| `2001` | 查询水表未结账状态时表示被占用/正在使用；提取 `errMsg`、`errImrUrl` 并停止开阀 |
| `4601`–`4606` | 使增强签名 binding 缓存失效；具体服务端原因按响应处理 |

依据：[Api](analysis/simple_src/sources/com/zdtc/ue/nativepreview/network/Api.java)、[DeviceUseApi](decompiled_src/sources/com/zdtc/ue/nativepreview/ble/DeviceUseApi.java)、[ApiClient](decompiled_src/sources/com/zdtc/ue/nativepreview/network/ApiClient.java)。

### 2.2 API 清单

表中“公共字段”指 2.1 中的签名及会话字段，不重复列出。响应字段是客户端读取的最小集合，不表示服务端完整 schema 或必然每次出现。

| 路径 | 业务表单（另加公共字段） | 使用方式/响应 |
| --- | --- | --- |
| `/ue/app/user/sendRegisterMsg` | `tel`；语音验证码额外 `voiceTel=123` | `data.flag == "register_true"` 得到 registered 布尔值 |
| `/ue/app/user/register` | `tel`、`code`、`type`、`deviceName`、`deviceModel`；可选 `enrollmentKeyFingerprint`、`queryWxOpenId` | 已注册且验证码发送手机号未变时 `type=5`，否则 `type=4`。返回 `token`、`userId`；111 或 `selectSch` 要求学校选择 |
| `/ue/app/user/hethirdPartyLogin` | `code`、`type`，以及同样的 device/enrollment 字段 | 第三方登录，默认 type=1；若返回 `queryWxOpenId`，继续手机绑定。第三方 code 获取机制不属于最小短信客户端 |
| `/ue/app/school/querySchoolAddress` | 根层 `pingyinsort=1`；子层 `deptId=父节点ID` | 层级学校/地址选项 |
| `/ue/app/user/perfectInformation` | `deptId=选中路径ID以逗号连接` | 完成账号学校绑定 |
| `/ue/app/user/logOut` | 无额外字段 | 退出并清理本地会话 |
| `/ue/app/device/findDeviceCommonlyByUserId` | 无额外字段 | `data.listDeviceCommonly[]`：常用设备 |
| `/ue/app/device/scanTheCode` | `qrCode=扫码原文` | 读取 `deviceInfo` 等结果；不要自行假设二维码就是 MAC |
| `/ue/app/device/batchQueryDeviceInfo` | `deviceNum`、`type` | `listDeviceInf`，代码兼容 `list`、`rows` 别名；type 由调用场景传入 |
| `/ue/app/device/queryDeviceWay` | 无额外字段 | 设备业务类型列表，供添加设备使用 |
| `/ue/app/device/queryDeviceInfo` | 已证实的按地址入口：`type=4`、`deviceNum=地址节点ID`、`schId`、`deviceWayId` | 得到 `deviceInfId`、`deviceTypeId`、`deviceName`；这里 deviceNum 并非必然是印在水表上的编号 |
| `/ue/app/device/operationDeviceCommonly` | 已证实删除入口：`commonlyId`、`type=2` | 管理常用设备；开水链路可不调用 |
| `/ue/app/device/useDeviceInitInfo` | `type=5`、`deviceInfId`、`fromMinAppOrderPlace=1` | 初始化水控信息与握手命令；详见 2.3 |
| `/ue/app/device/perfectDeviceInfo` | `deviceInfId`、`diMac=扫描得到的地址` | Android 补全地址信息。iOS 不能把 CBPeripheral UUID 当成 diMac 上传 |
| `/ue/app/device/uesDeviceQueryNoSettlement` | `type=1`、`deviceInfId`、`linkOrder=握手回包`、`fromMinAppOrderPlace=1`、`theConnectionMethod=1` | 查未结账单，返回命令集及 `listBillingDetailSettlement[]`；2001 被占用 |
| `/ue/app/device/useEquipment` | `deviceInfId`、`billType=deviceWayId`、`lackBalance=lackBalance`、`linkOrder=握手回包`、`fromMinAppOrderPlace=1`、`theConnectionMethod=1` | 预扣/下单阶段，返回开阀命令、计费配置命令和订单标识；没有客户端自填金额字段 |
| `/ue/app/device/blefHandleReq` | `deviceInfId`、`fromMinAppOrderPlace=1`、`resultOrder=开阀BLE回包`、`linkOrder=关联握手回包` | 云端验证开阀回包；成功后客户端才置 active/inUse |
| `/ue/app/device/endEquipment` | `fromMinAppOrderPlace=1`、`preBalanceByte=结账BLE回包全文`、`linkOrder=关联握手回包`、`theConnectionMethod=1`、`tableName`、`orderNum` | 云端结算及余款处理；不能用本地估算余额替代 preBalanceByte |
| `/ue/app/device/hnhClearOrder` | `deviceInfId`、`linkOrder=当前握手回包`、`preBalanceByte=回包全文`、`theConnectionMethod=1`；有值时添加 `tableName`、`orderNum` | HNH 获取新清零命令 `linkOrder_7`；要求回包以 `A80808` 或 `A80410` 开头 |
| `/ue/app/bill/myBillList` | `type`、`years`、`month`、`billType`、`begin`、`limit=20` | 账单列表；筛选值由页面选项决定，不能凭名称假设 type 的枚举 |
| `/ue/app/bill/myBillListInfo` | `queryId` | 账单详情、结算入口及关联消费/退费展示，见 2.5 |
| `/ue/app/device/saveDeviceFailLog` | `deviceInfId`、`stage`、`failType`、`errorCode`、`errorMsg`、`appVersion=3.2.0`、`sessionId`、`content`，可附设备上下文 | 故障记录，不是退款或结算成功凭证；最小客户端可省略 |
| `/ue/app/wallet/refundBalance` | 已证实入口 `refundWhat=1`、`refundAmount=十进制金额`；另一入口只有 `refundWhat=payWhat` | 钱包主动退款。**不是每次关水后自动差额退费要另调的 API** |

`querySysDeptDeviceType` 另见 DEX 路径字符串 `/ue/app/device/querySysDeptDeviceType`；没有从已还原的水控主链路定位到参数完整的调用，故不编造 Body，也不把它列为最小客户端前置步骤。

### 2.3 初始化及订单数据模型

`listDeviceCommonly[]` 的客户端模型字段：

```text
deviceInfId         设备业务ID（保留字符串表示）
deviceWayId         业务类型，作为下单 billType；不要硬编码“热水=某数字”
deviceName          显示名
deviceNum          设备编号
wayName/deviceWayName
commonlyId         常用设备记录ID
warm_prompt_text
theConnectionMethod 1=BLE，2=联网设备
```

`useDeviceInitInfo` 返回数据中读取：

```text
deviceInfId / deviceWayId / deviceName
vendorNum
diMac               Android BLE 地址，可为空
diNum               设备识别编号，diMac 缺失时的重要后备
linkOrder           服务器生成的握手 Hex
theConnectionMethod 2 时走联网分支，其他在本版入口进入 BLE 分支
balanceFlag         "-1" 禁止开水；"0" 携带余额提示；onlyClose 不被余额限制
balanceMsg
connectBleDeviceFailTip
```

命令及订单上下文 `linkOrders` 并非保证为 JSON 中一个同名的嵌套字段。`parseLinkOrders(res)` 浅复制当前业务响应，兼容从嵌套 `data` 补取 `tableName/orderNum`，再优先采用 `listBillingDetailSettlement[0]` 中非空的订单标识。客户端应保留原始命令字段及订单数据，不要只保存开阀指令。

| 数据 | 作用 |
| --- | --- |
| `handshakeOrder` | 初始化得到的 `linkOrder`，向 BLE 写入的命令 |
| `handshakeOrderBack` | 最近握手得到的回包；提交云端时也叫 `linkOrder` |
| `firstHandshakeBack` | 欣纳流程另存的首次握手回包，开阀结果验证使用它 |
| `linkOrder_2` 等 | 云端生成的后续命令；键后缀不能跨厂商理解为相同语义 |
| `tableName`、`orderNum` | 云端订单定位字段，结算必需 |
| `settlementState` | `listBillingDetailSettlement` 是否非空，表示查到未结账单 |
| `queryId` | 账单详情使用的 ID，不能默认等于 orderNum |

### 2.4 第一层：表单 sign

来源：[AuthRepositoryKt.signedFields](decompiled_src/sources/com/zdtc/ue/nativepreview/auth/AuthRepositoryKt.java)，通过 [Api$request$body$1](decompiled_src/sources/com/zdtc/ue/nativepreview/network/Api$request$body$1.java) 在 API 请求前调用。

精确规则：

1. 复制业务字段；覆盖/补入 dateTime、platform、nversion，有会话时覆盖/补入 token、userId。
2. 签名集合排除键名**精确等于** `sign` 的项，排除值为 `""` 的项。空值仍留在实际 Body 中。
3. 按键名转 `Locale.ROOT` 小写后的字典序稳定排序；拼接时保留原键名与原值，**不做 URL 编码**。
4. 每项拼成 `key=value&`，末项也有 `&`。
5. 后接有会话时的 token，否则 dateTime；再接固定盐 `&df4b6acc-3950-4e5a-95db-b0b5b86db60c&`，再接版本删点后的 `320`。
6. UTF-8 → SHA-256 → 小写 Hex，作为 `sign`。

```python
selected = [(k,v) for k,v in fields.items() if k != "sign" and v != ""]
selected.sort(key=lambda item: item[0].lower())
plain = "".join(k + "=" + v + "&" for k,v in selected)
plain += token if session_exists else fields["dateTime"]
plain += "&df4b6acc-3950-4e5a-95db-b0b5b86db60c&320"
fields["sign"] = sha256(plain.encode("utf-8")).hexdigest()
```

实际 Body 的 component 编码相当于 JS `encodeURIComponent`：保留 `A-Z a-z 0-9 - _ . ! ~ * ' ( )`，空格 `%20`，加号 `%2B`，UTF-8 百分号编码。不要直接用空格变 `+` 的编码替代后再计算增强签名。Body 字段顺序本身无需按 sign 顺序排列，但增强签名必须哈希**最终发送的同一份 Body 字节**。

可运行实现：[analysis/protocol_reference.py](analysis/protocol_reference.py)。合成向量：业务字段 `tel=13800138000`，无会话，dateTime=`1700000000000`，得到：

```text
sign = 13694e4b28e82c213b9bf83b055b50eac8899881133f50255e240c2889e56589
```

### 2.5 结算/退费响应不能擅自解释

本 APK 不本地计算“预扣 − 实用 = 应退”金额，也不从 BLE 余额字节本地入账。`endEquipment` 提交水表回包后由服务器处理账务。成功返回是 Android 结算流程的依据；资金实际到账及是否重复结算幂等，必须结合账单与钱包变动实测。

`myBillListInfo` 至少读取 `expAmountStr`、`billInfoDate`、`listData[]`、`prompt`、`listAssociated[]`。`listData[]` 是 `name/text/type/jumpUrl` 展示行，消费/退款字段可能通过动态行名表达，不能杜撰固定 `refundAmount` 字段。`listAssociated[]` 展示关联账单的 `expAmountStr`、`payTypeStr` 等。不要将客户端自行生成的 `{"code":0,"msg":"结算成功"}` 当成服务器原始退款凭证。

### 2.6 第二层：增强设备签名、公钥登记

来源：[EnhancedRequests](decompiled_src/sources/com/zdtc/ue/nativepreview/network/EnhancedRequests.java)、[bind 指令转储](analysis/simple_src/sources/com/zdtc/ue/nativepreview/network/EnhancedRequests.java)、[EnhancedSigner](decompiled_src/sources/com/ue/security/EnhancedSigner.java)。这是 Java 中的 EC 签名，不是 JNI 隐藏密钥算法。

算法：P-256 / secp256r1，`SHA256withECDSA`。私钥按设备本地生成并保存于 AndroidKeyStore，没有可从 APK 提取的统一私钥或额外固定 HMAC 密钥。iOS 应生成自己的密钥并按服务端登记流程注册，保存在 Keychain。

编码规则：

- `H(x)`：UTF-8 或传入原始字节的 SHA-256，小写 Hex。
- `canonical(s0,...)`：每个字符串依次编码成 `UInt32BE(UTF8字节数) || UTF8字节`，**没有整体数量前缀、换行符或 NUL 分隔符**。
- `publicKey`：X.509 SubjectPublicKeyInfo DER 的标准 Base64，无换行，可有 `=`。不要使用裸 65 字节 EC 点替代。
- `proof`：ECDSA 的 ASN.1 DER 签名，Base64URL，无填充，无换行。不是固定 64 字节 r||s。
- `nonce` 与 `requestId`：分别取 24 个安全随机字节，Base64URL 无填充，通常各 32 个字符。
- `timestamp`：本地 Unix 毫秒 + `timeOffset`。`timeOffset=serverTime - 本地毫秒`，绝对值不得超过 86,400,000。

注册成功路径：

1. **登录前**生成 enrollment 密钥，其 owner 固定为 `ue-app-enrollment-v1`。`enrollmentKeyFingerprint=H(enrollmentPublicKeyBase64字符串)`，随登录表单提交。生成失败时 Android 会省略 fingerprint，不能因此推定服务器允许省略。
2. 登录获得 token/userId 后，生成该 userId 的请求签名密钥。Android 别名为 `ue.request.sign.v1.` + `H(origin + ":" + owner)`；origin 为 `https://uyschool.uyxy.xin`。
3. POST `/ue/app/security/enhanced/policy`：只有已登录公共字段。读取 `enabled`、`keyId`、`serverTime`、`legacyAllowed`、`deferBinding`、`keyRevoked`。
4. enabled=false 时不添加增强头。已有本地记录且 scope、公钥、keyId 与 policy 一致时可复用。keyRevoked 或绑定失效应重新登记，不要继续用旧 keyId。
5. POST `/ue/app/security/enhanced/challenge`：已登录公共字段，读取 `challenge`、`serverTime`。
6. 请求密钥签名下列注册消息；POST `/ue/app/security/enhanced/register`，业务字段为 `publicKey`、`challenge`、`timestamp`、`nonce`、`proof`。
7. 本版还尝试添加 enrollment 证明：令 `E=H("UE-ENROLL-1|" + userId + "|" + challenge + "|" + H(publicKey))`，用 enrollment 密钥签下面的注册消息，但 owner 改为 `ue-app-enrollment-v1`、challenge 改为 E；增加 `enrollmentPublicKey`、`enrollmentTimestamp`、`enrollmentNonce`、`enrollmentProof`。这里第二个 H 的输入是请求公钥的 Base64 文本。
8. 从 register 响应取得 `keyId`，持久化公钥及 binding scope，依据 serverTime 更新时间偏移。内存 binding 缓存约 30 秒；账号/token 变化使缓存失效。

注册签名内容（两种密钥共用此格式）：

```text
canonical(
  "UE-REGISTER-1", owner, H(token), publicKeyBase64,
  challenge, timestamp, nonce
)
```

上述 3 个 security 接口仍带第一层表单 sign，但不递归添加增强 HTTP 头。`policy` 的 deferBinding/legacyAllowed、绑定失败回退以及 `V2_` token 条件在客户端存在兼容分支；服务端当前策略无法从 APK 保证，iOS 不应把“省略签名也能用”作为实现前提。

普通请求签名内容：

```text
canonical(
  "UE-REQUEST-1",
  H(token), keyId, uppercase(method), rawPath,
  H(rawQueryWithoutQuestionMarkOrEmpty),
  "application/x-www-form-urlencoded",
  timestamp, nonce, requestId,
  "",                         # 当前调用没有设置 idempotencyKey
  H(exactEncodedBodyBytes)
)
```

生成以下 Headers：

```http
X-UE-Sign-Version: 1
X-UE-Key-Id: <server keyId>
X-UE-Timestamp: <timestamp>
X-UE-Nonce: <nonce>
X-UE-Request-Id: <requestId>
X-UE-Signature: <Base64URL(ECDSA DER signature)>
```

签名器要求 URL 同 origin、无 fragment，rawPath 以 `/ue/app/` 开头，不含 `%`、`;`、`//`，且路径已规范化。客户端当前没有传幂等键，即使签名格式保留了该字段，也不能据此宣称下单/退费自动幂等。

登录、退出、验证码、queryUserInfo、homeTopInfo、学校 queryIndexTips 等 bootstrap 路径免增强头。其余水控 API 不能因为“登录已经成功”而省略增强签名。

### 2.7 Swift 签名与 URLSession 最小片段

以下是移植用参考片段；不是已经联调的成品客户端。iOS 端需将 enrollment 与请求密钥持久化，并自行编排 policy/challenge/register，随后传入 active keyId/timeOffset。

```swift
import Foundation
import CryptoKit
import Security

enum ProtocolError: Error { case invalid, randomFailed, http(Int) }

func shaHex(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}
func H(_ text: String) -> String { shaHex(Data(text.utf8)) }
func b64url(_ bytes: Data) -> String {
    bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}
func randomId() throws -> String {
    var bytes = [UInt8](repeating: 0, count: 24)
    let status = bytes.withUnsafeMutableBytes {
        SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
    }
    guard status == errSecSuccess else { throw ProtocolError.randomFailed }
    return b64url(Data(bytes))
}
func canonical(_ strings: [String]) throws -> Data {
    var result = Data()
    for string in strings {
        let bytes = Data(string.utf8)
        guard bytes.count <= Int(UInt32.max) else { throw ProtocolError.invalid }
        var size = UInt32(bytes.count).bigEndian
        withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
        result.append(bytes)
    }
    return result
}
func proof(_ strings: [String], key: P256.Signing.PrivateKey) throws -> String {
    b64url(try key.signature(for: canonical(strings)).derRepresentation)
}
// publicKey 文本：key.publicKey.derRepresentation.base64EncodedString()

// 业务键是 ASCII；稳定排序保留 lowercased 相等项的原始顺序。
func signedFields(_ business: [(String, String)], nowMs: Int64,
                  token: String?, userId: String?) throws -> [(String, String)] {
    guard Set(business.map { $0.0 }).count == business.count else {
        throw ProtocolError.invalid
    }
    var pairs = business
    func put(_ k: String, _ v: String) {
        if let index = pairs.firstIndex(where: { $0.0 == k }) { pairs[index].1 = v }
        else { pairs.append((k, v)) }
    }
    put("dateTime", String(nowMs)); put("platform", "Android"); put("nversion", "3.2.0")
    if let token {
        guard !token.isEmpty, let userId, !userId.isEmpty else { throw ProtocolError.invalid }
        put("token", token); put("userId", userId)
    } else if userId != nil { throw ProtocolError.invalid }
    let selected = pairs.enumerated().filter { $0.element.0 != "sign" && !$0.element.1.isEmpty }
        .sorted {
            let a = $0.element.0.lowercased(), b = $1.element.0.lowercased()
            return a == b ? $0.offset < $1.offset : a < b
        }
    let prefix = selected.map { "\($0.element.0)=\($0.element.1)&" }.joined()
    put("sign", H(prefix + (token ?? String(nowMs))
        + "&df4b6acc-3950-4e5a-95db-b0b5b86db60c&320"))
    return pairs
}
func formBody(_ pairs: [(String, String)]) -> Data {
    let safe = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    func esc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: safe)! }
    return Data(pairs.map { esc($0.0) + "=" + esc($0.1) }.joined(separator: "&").utf8)
}
func waterRequest(path: String, body: Data, token: String, keyId: String,
                  offsetMs: Int64, key: P256.Signing.PrivateKey) throws -> URLRequest {
    guard path.hasPrefix("/ue/app/"), !path.contains("%"), !path.contains(";"),
          !path.contains("//"), !path.contains("?"), !path.contains("#"),
          !path.contains("\\"), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
          offsetMs >= -86_400_000, offsetMs <= 86_400_000 else { throw ProtocolError.invalid }
    guard let url = URL(string: "https://uyschool.uyxy.xin" + path) else {
        throw ProtocolError.invalid
    }
    let timestamp = String(Int64(Date().timeIntervalSince1970 * 1000) + offsetMs)
    let nonce = try randomId(), requestId = try randomId()
    let fields = ["UE-REQUEST-1", H(token), keyId, "POST", path, H(""),
                  "application/x-www-form-urlencoded", timestamp, nonce, requestId,
                  "", shaHex(body)]
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.httpMethod = "POST"; request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("application/x-www-form-urlencoded; charset=UTF-8",
                     forHTTPHeaderField: "Content-Type")
    let headers = ["X-UE-Sign-Version":"1", "X-UE-Key-Id":keyId,
                   "X-UE-Timestamp":timestamp, "X-UE-Nonce":nonce,
                   "X-UE-Request-Id":requestId,
                   "X-UE-Signature":try proof(fields, key: key)]
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    return request
}
```

发送时用 URLSession `data(for:)`，先检查 HTTP 2xx，再解析 JSON 的业务 code。使用 URLSessionTaskDelegate 的 `willPerformHTTPRedirection` 并回调 `completionHandler(nil)` 以匹配 Android；不要无条件允许带签名请求跨域跳转。bootstrap 请求使用同样的表单编码和 Content-Type，不调用 `waterRequest` 增加增强头。

## 3. BLE 蓝牙规范

### 3.1 厂商与 GATT UUID

`vendorNum` 是服务端给的业务标识，不是 Service UUID。

| vendorNum / 类型 | Service | Write | Notify | 默认写模式 |
| --- | --- | --- | --- | --- |
| `72d79a04-b44a-483c-bbf9-2f87c14318a8` HNH | `0000FEE9-0000-1000-8000-00805F9B34FB` | `D44BC439-ABFD-45A2-B575-925416129600` | `D44BC439-ABFD-45A2-B575-925416129601` | withoutResponse |
| `9d7b8706-035b-468c-a92e-a13748cd6939` HNH 2.0 | 同上 | 同上 | 同上 | withoutResponse |
| `43d79a04-b44a-483c-bbf9-2f87c14318a8` 欣纳/xndz | `0000FF12-0000-1000-8000-00805F9B34FB` | `0000FF01-0000-1000-8000-00805F9B34FB` | `0000FF02-0000-1000-8000-00805F9B34FB` | withResponse |
| `1056c707-bea3-4325-b4f3-1c2e0d8dbcf4` YQ | `0000FFF0-0000-1000-8000-00805F9B34FB` | `0000FFF2-0000-1000-8000-00805F9B34FB` | `0000FFF1-0000-1000-8000-00805F9B34FB` | withoutResponse |

CCCD：`00002902-0000-1000-8000-00805f9b34fb`。

**范围差别**：DeviceBleManager 有 YQ 配置，但本版热水 `DeviceScreen.startBluetooth` 的白名单只允许前 3 个 vendorNum；YQ 配置还被洗衣流程使用。不能仅凭 UUID 表就认定本版热水支持 YQ。最小热水客户端应同样拒绝未知厂商。

依据：[DeviceBleManager](decompiled_src/sources/com/zdtc/ue/nativepreview/ble/DeviceBleManager.java)、[热水厂商白名单](analysis/simple_src/sources/com/zdtc/ue/nativepreview/pages/impl/DevicePagesKt.java)。

### 3.2 扫描、识别和连接

Android 有有效 diMac 时尝试直连，并可同时预扫描、缓存结果，直连失败后改用扫描结果；diMac 不可用时依据 diNum 扫描。MAC 接受 12 位 Hex、冒号或短横线分隔，统一为大写冒号格式。

业务 `BleBridge.startScan` 传空 Service 过滤数组；原生扫描器支持 Service UUID/exact deviceName 过滤，但**当前水控调用不固定按某个服务或统一名称前缀过滤**。扫描使用低延迟模式。DeviceBleManager 在结果中按以下方式匹配（已用 Smali 核对，普通 JADX 此方法的布尔逻辑有误）：

1. exactAddress 模式：结果 MAC 与规范化目标 MAC 精确一致。
2. 一般模式：identity 去 `:`、`-` 并转小写；结果规范化 MAC 去冒号后包含 identity 即匹配。
3. name/localName 小写后等于 identity，或以 `0x` 开头且以 identity 结尾。
4. identity 长度至少 6 时，name/localName 的后 6 字符与 identity 后 6 字符一致。
5. identity 长度至少 6 时，`advertisDataHex` 或 `advertRawText` 忽略大小写包含 identity。

APK 没有固定 Manufacturer Company ID 或水表专用 ManufacturerData 字段偏移。单次扫描回调主要暴露 deviceId/name/localName/RSSI/serviceUUIDs，批量回调另补广播 Hex；不能凭兜底匹配代码声称广播字段在每种回调里都存在。

Android 扫描约 10 秒超时；30 秒内累计 4 次后延迟至扫描配额恢复；整个连接包装超时约 35 秒。连接后发现 Service/Characteristics，确认 write 与 notify 存在，订阅 Notify；Android 订阅成功后先等约 400ms，再等约 500ms 才调用业务已连接回调。

**iOS 移植的硬限制**：CoreBluetooth 不提供外设 MAC，`CBPeripheral.identifier` 是系统 UUID，不能按 Android diMac 直接连接，也不能上传它替代 MAC。先扫描，再以广播 localName/设备编号识别，连接后核对 GATT UUID，并让云端握手校验确定设备。若现场水表只有 MAC 可识别、广播不含编号/名称对应关系，则仅靠本 APK 无法确定 iOS 外设映射；需要实测广播或服务端提供 iOS 可用标识。这是客户端能否可用的主要待验证项。

### 3.3 命令传输与已知字节结构

所有 `linkOrder*` 均为 Hex 字符串，按每两个 Hex 字符转换一个字节后写入特征值；**不是 UTF-8 Hex 文本，也不是 Base64**。客户端不额外追加 MAC、金额、时间、CRC、帧头或 AES/RSA 加密。通知逐次转大写 Hex；未发现热水通道的通用多通知拼帧器。

| 数据族 | 已证实字节/前缀 | 客户端能证明的含义 |
| --- | --- | --- |
| HNH 握手回包 | byte[0]=`A8`，byte[1]=`01` | 需以 `A801` 开头；后续 payload 原样交云端 |
| HNH 正常结账回包 | byte[0..2]=`A8 04 10` | 被视为结账数据帧；从 byte[3] 起的长度、金额/水量字段布局在客户端未解码 |
| HNH 特殊回包 | byte[0..2]=`A8 08 08` | startBleSettle 单独处理：有 settlementState 时尝试云结算，无待结账数据时进入清零/无结算数据分支；不是通用成功码 |
| HNH 清零响应 | byte[0..1]=`A8 07` | 检查前两字节；异常会记录故障，部分清零故障不推翻已完成的云结算 |
| 欣纳主动结账通知 | byte[0..2] 为 `10 0A 04` / `10 0A 06` / `10 0A 41` / `10 0A 42` | 由 acceptsSettlement 判断可触发主动结账；完整回包交云端 |
| 心跳 | `31 32 33 33 32 31` | ASCII `123321`，仅命令队列空闲时发送，不是开/关水命令 |

这些是**前缀布局，不是全帧 schema**。`10` 不应直接解释为长度，`08` 不应直接解释为状态码；没有源码依据就不推断。全帧总长、字节序、金额单位、水量单位、CRC 多项式、设备密钥/AES 模式均未在热水客户端找到定义，也没有可提供的本地设备解密实现。iOS 的可实现契约是“保留云端每帧字节和设备回包”，而不是自行构造财务命令。

命令集语义按厂商区分：

| 字段 | HNH | 欣纳 |
| --- | --- | --- |
| `linkOrder` | 初始握手 | 初始握手 |
| `linkOrder_2` | 开阀 | 处理既有未结账单时读结账数据 |
| `linkOrder_3` | 本主链路未用作开阀 | 开阀 |
| `linkOrder_4` | 使用中主动关阀/结账命令 | 使用中主动关阀/结账命令 |
| `linkOrder_5` | 下单后的第一条费率/参数配置命令 | 结算后收尾命令；其内部具体动作未本地解析 |
| `linkOrder_6` | 非空时发送的第二条费率/参数配置命令 | 本主链路未证明其用途 |
| `linkOrder_7` | 清零；应通过 hnhClearOrder 刷新 | 不用于欣纳正常收尾 |
| `linkOrder_8` | 开水前检查/读取结账状态 | 本主链路未证明其用途 |

### 3.4 XOR 头部恢复规则

本地唯一明确的热水校验相关算法，是 HNH 握手丢失首字节的修复：回包以 `01` 开头、至少 4 个 Hex 字符、其逐字节 XOR 等于 `0xA8` 时，前置 `A8`。这只证明修复后整串 XOR 为 0，**不足以证明所有 HNH 命令都具有相同末字节校验位置，也不能推广为全部帧的 CRC 定义**。

```python
def recover_handshake(frame):
    if len(frame) >= 4 and frame.startswith("01"):
        values = [int(frame[i:i+2], 16) for i in range(0, len(frame), 2)]
        if xor_reduce(values) == 0xA8:
            return "A8" + frame
    return frame
```

Android 原函数使用 chunked(2)，最后奇数半字节也可能被解析；参考 Python 的 `recover_hnh_head` 保留该行为。发送指令的 `hex_bytes` 则严格拒绝奇数长度及非法字符。不要利用“补头规则”修改结算数据或生成假帧。

### 3.5 写入、通知和重试

- 单连接严格串行，一个 pending task；Notify 为该 task 提供业务回包。GATT 写成功只表示写传输成功，不能替代水表回包/HTTP 验证。
- `sendHeartbeat` 方法存在，但本次业务源码检索没有发现调用点；不能证明实际启用了周期心跳，也不能给它编造发送周期。
- HNH 默认无响应写；欣纳默认带响应写。若特征明确不支持当前模式，则切换并记住协商模式；iOS 应直接检查 characteristic.properties。
- 待发 Hex 的第二个字节为 `02/04/05/06/07` 时，业务回包超时 1 秒，最多发 4 次（首发+3次重发）；其他指令等待 6 秒。日志文本固定含“6000ms”，不能用日志文案推断实际每次等待。
- 底层写启动失败还有最多 3 次重试，间隔约 600ms；与上层等待水表回包的重试是两层。不要把全部重试叠成无限循环。
- HNH 握手异常前缀另按 800ms、2000ms、4000ms 延迟重发。普通断连不表示水已停止或账已结清。
- 本版上层 `onDeviceBack` 会用下一条匹配连接/特征的通知完成 pending，未按交易号或 opcode 做严格关联。iOS 应保存上下文、排除已知不相关通知，并以云校验为准；不能把任意 Notify 当成成功。
- 未找到热水链路统一的 MTU 分片/重组协议。若命令超过 `maximumWriteValueLength`，不要未经实测就切成 20 字节；分片方式与多通知边界需实测后定义。

CoreBluetooth 步骤：`poweredOn → scan → connect → discoverServices → discoverCharacteristics → setNotifyValue(true) → didUpdateNotificationState成功 → 串行writeValue → didUpdateValueFor接收业务回包`。CCCD 由 CoreBluetooth 管理，无需在 iOS 手动找 2902 写描述符。

```swift
func decodeHex(_ text: String) throws -> Data {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: " ", with: "")
    let bytes = Array(clean.utf8)
    guard !bytes.isEmpty, bytes.count % 2 == 0 else { throw ProtocolError.invalid }
    func nibble(_ c: UInt8) throws -> UInt8 {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: throw ProtocolError.invalid
        }
    }
    var result = Data()
    for i in stride(from: 0, to: bytes.count, by: 2) {
        let hi = try nibble(bytes[i]), lo = try nibble(bytes[i + 1])
        result.append((hi << 4) | lo)
    }
    return result
}
// 订阅成功后，在串行队列中：
// let frame = try decodeHex(serverCommand)
// peripheral.writeValue(frame, for: writeCharacteristic, type: negotiatedWriteType)
// didUpdateValueFor 中将 characteristic.value 原样保存并转大写 Hex 后提交云端。
```

## 4. 状态机、正常时序及补单

### 4.1 持久状态

客户端至少保存：account token/userId、两套本地签名密钥和 keyId、deviceInfId/deviceWayId/vendorNum/diNum、当前握手命令及回包、firstHandshakeBack、命令集、tableName/orderNum、当前阶段、尚未确认的结算回包。

Android 部分流程状态只保存在内存；iOS 若要支持崩溃后恢复，应在预扣成功后先落盘订单上下文，再开阀。该持久化是移植建议，不是声称 Android 已实现跨进程交易日志。

```mermaid
stateDiagram-v2
    [*] --> LoggedOut
    LoggedOut --> Authenticated: 短信验证获得token/userId
    Authenticated --> SchoolSelection: code=111或selectSch
    SchoolSelection --> Ready: perfectInformation成功
    Authenticated --> Ready: 无需选学校
    Ready --> Connecting: 选设备+useDeviceInitInfo
    Connecting --> Handshake: GATT订阅就绪
    Handshake --> Occupied: 未结查询code=2001
    Handshake --> RecoverOldBill: 有未结账单
    RecoverOldBill --> Handshake: 云结算和设备收尾
    Handshake --> Ordering: 无未结账单
    Ordering --> Opening: useEquipment成功并持有开阀命令
    Opening --> InUse: BLE回包且blefHandleReq成功
    InUse --> Closing: 点击关水或主动结账通知
    InUse --> Reconnecting: 断连
    Reconnecting --> Closing: 重握手+刷新未结账单
    Closing --> Settling: 取得结账回包
    Settling --> Cleanup: endEquipment成功
    Cleanup --> Settled: 清零/收尾完成或记录清零失败
    Settling --> RecoveryPending: 超时或结算结果不确定
    RecoveryPending --> Reconnecting: 保留订单和回包重试恢复
    Settled --> Ready: 刷新账单与钱包
```

### 4.2 HNH 完整顺序

HNH 即上述两个 vendorNum；服务器订单结算与设备清零是不同动作。

```mermaid
sequenceDiagram
    actor User as 用户
    participant I as iOS客户端
    participant S as 云端
    participant M as HNH水表
    User->>I: 手机号+验证码
    I->>S: sendRegisterMsg / register（表单sign）
    S-->>I: token,userId,selectSch
    I->>S: policy → challenge → register（公钥登记）
    S-->>I: keyId,serverTime
    I->>S: findDeviceCommonlyByUserId
    S-->>I: listDeviceCommonly
    User->>I: 选择设备/点击开水
    I->>S: useDeviceInitInfo(type=5)
    S-->>I: vendorNum,diMac,diNum,linkOrder
    I->>M: 扫描、连接、发现特征、订阅Notify
    I->>M: HEX(linkOrder) 握手
    M-->>I: A801...（必要时XOR补A8）
    I->>S: uesDeviceQueryNoSettlement(linkOrder=握手回包)
    S-->>I: 命令集、listBillingDetailSettlement、订单标识
    Note over I,S: code=2001立即停止开阀
    I->>M: linkOrder_8（检查/读取结账状态）
    M-->>I: 回包全文
    opt 有既有未结账单
        I->>S: endEquipment(preBalanceByte=回包全文,订单标识)
        S-->>I: 结算结果
    end
    I->>S: hnhClearOrder(preBalanceByte,当前握手回包)
    S-->>I: 新linkOrder_7
    I->>M: 新linkOrder_7
    M-->>I: A807...
    I->>M: 再次握手
    M-->>I: 新握手回包
    Note over I,S: 有旧账时再自检；仍有未结账单继续有限循环
    I->>S: useEquipment(linkOrder=当前握手回包)
    S-->>I: tableName,orderNum,linkOrder_2,linkOrder_5,可选linkOrder_6
    I->>M: linkOrder_5
    M-->>I: 配置回包
    opt linkOrder_6非空
        I->>M: linkOrder_6
        M-->>I: 配置回包
    end
    I->>M: linkOrder_2（开阀）
    M-->>I: 开阀回包
    I->>S: blefHandleReq(resultOrder=回包,linkOrder=当前握手回包)
    S-->>I: code=0
    I-->>User: 使用中
    User->>I: 关水
    I->>M: linkOrder_4
    M-->>I: A80410...结账帧
    I->>S: endEquipment(preBalanceByte=完整帧,linkOrder,tableName,orderNum)
    S-->>I: code=0及业务结果
    opt 存在清零命令路径
        I->>S: hnhClearOrder(本次完整结账帧)
        S-->>I: 新linkOrder_7
        I->>M: 新linkOrder_7
        M-->>I: A807...
    end
    I->>S: myBillListInfo(queryId)，刷新钱包/关联账单
    S-->>I: 最终消费及退费展示
```

若 hnhClearOrder 返回新命令，应写入新 `linkOrder_7`，不能永远重放下单时缓存的旧清零帧。若 `useEquipment` 未给出非空开阀 `linkOrder_2`，代码将重新查询、处理旧账、重握手、自检再下单；上限控制为最多 5 轮恢复，超过后报错。不要无限自动下单。

### 4.3 欣纳完整顺序差异

```mermaid
sequenceDiagram
    participant I as iOS客户端
    participant S as 云端
    participant M as 欣纳水表
    I->>M: 初始化linkOrder握手
    M-->>I: 首次握手回包，保存firstHandshakeBack
    I->>S: uesDeviceQueryNoSettlement(握手回包)
    S-->>I: 命令集及未结列表
    loop 存在未结账单，最多5轮
        I->>M: linkOrder_2
        M-->>I: 结账数据回包
        I->>S: endEquipment(preBalanceByte=完整回包)
        S-->>I: 云结算结果
        I->>S: uesDeviceQueryNoSettlement
        S-->>I: 更新命令集和未结列表
    end
    I->>S: useEquipment(linkOrder=firstHandshakeBack)
    S-->>I: linkOrder_3等
    I->>M: linkOrder_3（开阀）
    M-->>I: 开阀回包
    I->>S: blefHandleReq(resultOrder=回包,linkOrder=firstHandshakeBack)
    S-->>I: code=0
    Note over I,M: 使用中，保留通知监听
    I->>M: 点击关水时写linkOrder_4
    M-->>I: 结账回包，或主动发100A04/06/41/42...
    I->>S: endEquipment(preBalanceByte=完整回包)
    S-->>I: 云结算成功
    opt linkOrder_5非空
        I->>M: linkOrder_5（收尾）
        M-->>I: 回包
    end
    I->>S: 读取账单并核对金额
```

“仅关水/结清旧账”入口不重新下单；欣纳走处理旧账及收尾后返回结算成功。HNH 同样在旧账清理后直接退出，不能因复用 openDevice 名称误发开阀。

### 4.4 断连、主动结账、异常补单

| 情形 | 已还原处理 |
| --- | --- |
| 使用中断连 | 保留活动账单；重连、重新订阅、发握手、更新 handshakeOrderBack，重新查询未结账单，之后继续关水结算。不要将断连显示为已退费 |
| 水表主动结账通知 | `HotWaterBleSession.acceptsSettlement` 匹配已知前缀；`settle(frame)` 走主动结账分支，先查询未结状态，再将这份完整通知提交 endEquipment |
| 点击关水但连接已失效 | `ensureBleSessionForSettle` 调 recoverConnection；无法恢复则 BleTransportException。成功后刷新命令上下文，不继续盲发旧命令 |
| 手动关阀回包不符合 HNH A80410 | 记录 SETTLE_DEV_REFUSED，转 fresh-session 恢复：重新握手、查未结、获取当前 linkOrder_4、再次读结账帧及结算 |
| A80808 | 有 settlementState 时提交 endEquipment；否则获取清零命令并清理后报无结算数据。不能只看前缀判退款成功 |
| 查不到未结账单 | NoSettlement；应读取账单确认此前是否已结算。客户端本地成功字符串不足以确认资金到账 |
| 下单返回缺失开阀指令 | 可能仍有旧账，有限循环查询/结算再下单；HNH 期待_2、欣纳期待_3。不是构造固定帧绕过 |
| 欣纳 ISN 异常 | XnBleFlow 的错误恢复包含重新握手、重新查账、重连回调；无需也不能本地伪造 ISN |
| endEquipment 快速网络失败 | settleBleBill 对消息包含“网络开小差”、耗时<15秒、前两次失败的情况等待1500ms重试，最多3次请求；其他失败抛出并记录。请求本身读超时30秒 |
| 云结算成功但清零失败 | 记录 CLEAR_ORDER_SEND_FAILED/CLEAR_ORDER_BAD_RESP。保留已结算状态与待清零状态，之后重查账单；不可为了清零再次无条件扣费 |
| 返回2001占用 | BleOccupiedException，保留 errMsg/errImrUrl 展示并结束当前控制；不要继续写开/关阀指令 |
| 登出/账号切换 | 取消旧账号请求，增强签名 generation 改变；不能把旧 token 订单状态绑定到新账号 |

订单页也有重新进入设备控制的补结入口：`myBillListInfo` → `billInfoDate` 的设备/订单上下文 → BLE 连接握手 → 查未结 → 结账。`tableName/orderNum/queryId` 必须按各自字段保留。

### 4.5 联网设备分支与极简范围

若初始化返回 `theConnectionMethod=2`，Android 不走本文 BLE 协议：联网下单使用 `fromMinAppOrderPlace=2`、`theConnectionMethod=2`，结算时 `endEquipment` 带 `preBalanceByte=""`、`linkOrder=""`、`tableName/orderNum`。联网查未结仍用 `type=1`、`deviceInfId`、空 linkOrder、`fromMinAppOrderPlace=1`、`theConnectionMethod=2`。

`/ue/app/deviceLiveSession/queryBySessionId(sessionId)` 是另一个实时会话查看入口；不能拿它代替 BLE 回包结算。最小热水 BLE 客户端应识别联网模式并提示暂不支持，避免套用错误的结算字段。

### 4.6 实机验收所需的最小补充证据

以下数据无法由 APK 静态分析补齐，应在自己的账号与授权水表上验证：

1. 短信登录、policy/challenge/register 的脱敏完整响应，确认服务端是否强制 enrollment、平台和版本值。
2. 同一水表的 iOS 广播名称/ManufacturerData/ServiceData，确认 diNum 与扫描结果的映射；不要依赖 MAC。
3. 一次成功开水的 init、未结查询、下单、开阀验证、对应全部 BLE Write/Notify。
4. 一次关水 endEquipment 响应、最终账单及钱包变动，确认预扣金额、实际消费、差额退回时间与状态。
5. 一次关水中断网/断蓝牙后的恢复，确认服务器幂等和重试策略；同时验证硬件是否保持开阀。
6. 每个厂商实际帧长、通知边界、写模式及有效心跳需求。若只需透传客户端，不必先破解服务器帧内加密。

这些是当前规格的验证缺口，不是已执行的测试结果。

## 5. 关键源码与分析文件索引

普通源码位于 `decompiled_src/sources/`；`analysis/simple_src/sources/` 是辅助控制流输出；Smali 反映原始指令，更适合核对 JADX 的缺失/倒置分支。

| 文件 | 重点 |
| --- | --- |
| [AndroidManifest.xml](decompiled_src/resources/AndroidManifest.xml) | 包名、版本、Application、BLE权限、明文HTTP设置 |
| [AuthRepositoryKt.java](decompiled_src/sources/com/zdtc/ue/nativepreview/auth/AuthRepositoryKt.java) | signedFields、盐、排序和SHA-256 |
| [AuthRepository SIMPLE](analysis/simple_src/sources/com/zdtc/ue/nativepreview/auth/AuthRepository.java) | sendCode、signIn(type4/5)、loginDeviceFields、学校选择 |
| [登录调用者](decompiled_src/sources/com/zdtc/ue/nativepreview/MainActivityKt$LoginScreen$6$1$1$2$8$1$1.java) | registered及手机号一致条件 |
| [ApiClient.java](decompiled_src/sources/com/zdtc/ue/nativepreview/network/ApiClient.java) | origin路由、表单编码、超时、Headers注入 |
| [Api SIMPLE](analysis/simple_src/sources/com/zdtc/ue/nativepreview/network/Api.java) | code/data处理、过期/实名/网页分支 |
| [EnhancedRequests.java](decompiled_src/sources/com/zdtc/ue/nativepreview/network/EnhancedRequests.java) | 设备登记、policy、增强Headers |
| [EnhancedRequests Smali](analysis/smali/com.zdtc.ue.nativepreview.network.EnhancedRequests.smali) | bind、enrollment证明及兼容分支最终依据 |
| [EnhancedSigner.java](decompiled_src/sources/com/ue/security/EnhancedSigner.java) | P-256、DER/Base64、canonical、请求签名格式 |
| [HomeRepository.java](decompiled_src/sources/com/zdtc/ue/nativepreview/home/HomeRepository.java) | 常用设备、扫码及设备模型 |
| [设备初始化协程 SIMPLE](analysis/simple_src/sources/com/zdtc/ue/nativepreview/pages/impl/DevicePagesKt$DeviceScreen$6$1$job$1.java) | useDeviceInitInfo(type5)、余额限制、BLE/联网路由 |
| [DevicePagesKt SIMPLE](analysis/simple_src/sources/com/zdtc/ue/nativepreview/pages/impl/DevicePagesKt.java) | 热水vendor白名单、状态机、连接及异常处理 |
| [DeviceBleManager.java](decompiled_src/sources/com/zdtc/ue/nativepreview/ble/DeviceBleManager.java) | UUID、扫描匹配、串行命令、重试、心跳 |
| [DeviceBleManager Smali](analysis/smali/com.zdtc.ue.nativepreview.ble.DeviceBleManager.smali) | matches的正确布尔分支；普通Java还原有失真 |
| [BleBridge.java](decompiled_src/sources/com/zdtc/ue/nativepreview/ble/BleBridge.java) | Kotlin到UTS的适配、batchQueryDeviceInfo |
| [BleManager.java](decompiled_src/sources/uts/sdk/modules/utsBluetooth/BleManager.java) | 实际Android扫描、GATT写入、CCCD和属性检查 |
| [GATT回调](decompiled_src/sources/uts/sdk/modules/utsBluetooth/BleManager$gattCallback$1.java) | 通知转Hex、服务发现、写回调 |
| [扫描回调](decompiled_src/sources/uts/sdk/modules/utsBluetooth/BleManager$scanCallback$1.java) | name/localName、广播字段实际可见性 |
| [BleFlowShared SIMPLE](analysis/simple_src/sources/com/zdtc/ue/nativepreview/ble/BleFlowShared.java) | 未结查询、parseLinkOrders、下单、endEquipment字段 |
| [HnhBleFlow SIMPLE](analysis/simple_src/sources/com/zdtc/ue/nativepreview/ble/HnhBleFlow.java) | HNH握手、补A8、命令8/7、费率5/6、开阀2 |
| [XnBleFlow SIMPLE](analysis/simple_src/sources/com/zdtc/ue/nativepreview/ble/XnBleFlow.java) | 欣纳首次握手、旧账命令2、开阀3、收尾5 |
| [HotWaterBleSession SIMPLE](analysis/simple_src/sources/com/zdtc/ue/nativepreview/ble/HotWaterBleSession.java) | 关水4、主动通知、云结算、清零和fresh-session恢复 |
| [HotWaterBleSession Smali](analysis/smali/com.zdtc.ue.nativepreview.ble.HotWaterBleSession.smali) | 关水复杂异常分支核对 |
| [账单加载 SIMPLE](analysis/simple_src/sources/com/zdtc/ue/nativepreview/pages/impl/BillsDetailPageKt$BillDetailScreen$loadBillDetail$1.java) | myBillListInfo、动态账单展示/关联账单 |
| [WebBridgeJsInterface.java](decompiled_src/sources/com/zdtc/ue/nativepreview/ui/WebBridgeJsInterface.java) | 仅两个JavascriptInterface入口 |
| [WebPageScreenKt.java](decompiled_src/sources/com/zdtc/ue/nativepreview/ui/WebPageScreenKt.java) | 8个JS命令、输入封装与回调格式 |
| [WasherEnvironment.java](decompiled_src/sources/uts/sdk/modules/utsBluetooth/WasherEnvironment.java) | ddns:247实际来源，区分洗衣/热水协议 |
| [protocol_reference.py](analysis/protocol_reference.py) | 纯离线sign、编码、canonical、Hex、握手修复与自检 |
| [Decompile.java](analysis/Decompile.java)、[DumpSmali.java](analysis/DumpSmali.java) | 本次JADX筛选导出与关键类Smali导出脚本 |

### 5.1 JSBridge 完整业务面

JS 对象 `window.UYNativeBridge`；Java 类 `com.zdtc.ue.nativepreview.ui.WebBridgeJsInterface`：

```text
@JavascriptInterface void postMessage(String json)
@JavascriptInterface void postMessageToService(String json)
```

二者进入同一个 JSON handler，没有不同的 BLE 权限。注入别名 `window.__uniapp_x_.postMessage(...)`、`postMessageToService(...)` 接受对象或 JSON 字符串后转发；`window.USER_AGENT_TAG='UYSCHOOL'`，WebView UA 增加 ` UYSCHOOL`。

请求格式（外层 data 包装可选）：

```json
{"data":{"command":"getAuth","requestId":"req_1","callback":"onNative","origin":"<页面来源>"}}
```

| command | 业务参数 | 行为/结果 |
| --- | --- | --- |
| `getAuth` | `origin` | 调 `/ue/app/user/getUserCode`，Body含token/userId/origin及公共字段；成功回data.userCode，不直接回token |
| `scan` | 无 | 调原生二维码扫描；不是BLE扫描 |
| `chooseImage` | `count`（1–9，默认1）、`sizeType`（original或compressed）、`sourceType`（album/camera或选择） | 回图片数组等信息，非水控 |
| `openBrowser` | `url` | 打开系统浏览器；tel:走电话确认逻辑 |
| `close` | 无 | 关闭网页 |
| `goBillDetail` | `queryId`、`closePage`（true或1） | 打开账单详情，可替换当前页 |
| `launchWeChatMiniProgram` | `targetAppId`、`path`、`miniProgramType`（默认0） | 调微信小程序 |
| `showInterstitialAd` | `spaceId`、`timeout`（默认5000ms） | 广告显示 |

回调名匹配 `^[A-Za-z0-9_$]+$`，通过 `window[callback](resultObject)` 调用，格式：

```json
{"requestId":"req_1","success":true,"code":"SUCCESS","message":"获取用户编码成功","data":{"userCode":"..."}}
```

失败也用同一结构，code为 `UNSUPPORTED_COMMAND`、`USER_CODE_FAILED`、`USER_CODE_EMPTY` 等字符串。非所有 UI 动作都保证立即返回回调（例如关闭页）；BLE 原生层的 UTS 回调 JSON 不属于这个 JavaScript 接口。

### 5.2 可复核命令与离线检查

```powershell
$env:JADX_CONFIG_DIR = "$PWD\.analysis-tools\config"
$env:JADX_CACHE_DIR = "$PWD\.analysis-tools\cache"
$env:JADX_TMP_DIR = "$PWD\.analysis-tools\tmp"
javac -encoding UTF-8 -classpath '.analysis-tools\jadx\lib\*' analysis\Decompile.java
java -Xmx6g -classpath '.analysis-tools\jadx\lib\*;analysis' Decompile uy.apk decompiled_src
java -Xmx6g -classpath '.analysis-tools\jadx\lib\*;analysis' Decompile uy.apk decompiled_src modules
java -Xmx6g -classpath '.analysis-tools\jadx\lib\*;analysis' Decompile uy.apk analysis\simple_src simple
python -X utf8 analysis\protocol_reference.py
```

已执行离线自检：SHA-256向量、UTF-8字节长度canonical、表单特殊字符编码、空字段签名排除、严格Hex解析、HNH补头及两种主动结账前缀。另将 APK 的 EnhancedSigner 原样提取出的 canonical/hash 基础方法在 JVM 执行，与 Python 结果交叉核对，结果一致；文档中所有本地链接目标检查通过。结果记录见 [verification.json](analysis/verification.json)。**未编译 Swift、未进行 URLSession/CoreBluetooth 实机联调、未验证真实扣费/退费到账**；文档中的流程成功条件来自 Android 客户端，账务最终状态由服务端响应决定。

## 6. Android 10 实机 bugreport 补充证据（2026-12-09）

用户提供 `D:\Desktop\bugreport-2026-12-09-214801.zip`。外层 17 项，内嵌 Android bugreport ZIP 共 472 项，主文本约 43.7 MB。设备 Android 10 / SDK 29，机型属性 `M2007J22C`，蓝牙设备名显示 Redmi Note 9。安装包记录为 `com.zdtc.ue.school`、3.2.0 / 101，与本规格样本同包同版本；日志本身不能验证已安装 APK 与本地 APK 的完整文件哈希一致。

原始文件校验及 ZIP 清单：[source.json](analysis/bugreport-2026-12-09/source.json)、[inner_inventory.json](analysis/bugreport-2026-12-09/inner_inventory.json)。以下行号均对应解出的 [bugreport.txt](analysis/bugreport-2026-12-09/bugreport.txt)。仅目标水控证据摘录见 [ble_evidence.log](analysis/bugreport-2026-12-09/ble_evidence.log)，结构化统计见 [findings.json](analysis/bugreport-2026-12-09/findings.json)。

### 6.1 可以升级为实机观察的结论

| 观察 | 证据位置 | 对 iOS 的价值/边界 |
| --- | --- | --- |
| 目标 BLE MAC 为 `B8:7C:6F:90:12:61`，扫描得到 name=`901261` | 原始行 103945、105228 | `901261` 恰等于去冒号 MAC 的末 6 个 Hex 字符；这台设备可尝试按广播名识别，随后核对服务和握手。不能推广成所有厂商/水表的通用命名规则；iOS 仍需亲测是否收到此名 |
| Notify 为 `D44BC439-ABFD-45A2-B575-925416129601`，Write 为结尾 `9600` 的同组 UUID | 104044、104111，后续多次重复 | 与 HNH/HNH 2.0 配置吻合。能确认这一 UUID 家族，无法区分两个 HNH vendorNum；日志没有打印 Service UUID，FEE9 仍来自 APK |
| 服务发现 status=0，发现 4 个服务；应用记录通知已就绪 | 104040–104074、108733–108743 | 扫描、连接及服务发现阶段完成；没有完整特征列表/CCCD 原始值 |
| 写模式 `type=1, noResponse=true`，18 次目标写回调均 status=0 | 104110–104111 等 | 实机使用无响应写，支持 iOS 优先选择 `.withoutResponse`。该回调不是设备业务应答，更不代表开阀/云结算成功 |
| 前期有握手阶段 BleTransportException | 104317、105369、106067 | 失败已定位到服务就绪后的设备握手阶段，不能仅凭它确定水表固件、指令、通知接收或超时的根因 |

### 6.2 操作时间线

时间为报告记录的 2026-12-09 当地时间；UID 10228 是 Android 应用 UID，不是云端 userId。

| 初始化时间 | PID | 目标写回调数 | 随后可见结果 |
| --- | --- | --- | --- |
| 21:46:05.872 | 12864 | 1 | 21:46:08.171 写回调成功，21:46:14.189 在握手阶段失败，间隔约 6.018 秒 |
| 21:46:17.648 | 12864 | 2 | 21:46:19.053、20.566 写回调，之后断开；没有可见业务成功结论 |
| 21:46:25.317 | 12864 | 1 | 21:46:28.058 写回调成功，21:46:34.060 握手失败，间隔约 6.002 秒 |
| 21:46:37.666 | 12864 | 1 | 21:46:39.324 写回调成功，21:46:41.467 握手失败；其前已开始取消连接，不能简单归类为同一 6 秒超时 |
| 21:46:51.757 | 18776 | 13 | PID 已变化；21:46:54.288–58.349 有连续 10 次写回调，21:47:13.351、27.642、28.802 另有 3 次，随后取消连接 |

前两处约 6 秒等待与 APK 的普通命令等待时长相符。最后一轮连续写入说明行为与最初的单次写入后超时不同，但缺少帧内容，**不能将这 13 次写入逐条命名为握手、开水、心跳或关水，也不能据此证明已退款**。

### 6.3 这不是完整的 BLE/HTTP 抓包

主文本记录了：

```text
[persist.bluetooth.btsnooplogmode]: [full]
--- BEGIN:BTSNOOP_LOG_SUMMARY (0 bytes in) ---
AgAAAAAAAAAA
--- END:BTSNOOP_LOG_SUMMARY ---
```

位置为 230558、290602–290604。Base64 内容解码为 9 字节 `02 00 00 00 00 00 00 00 00`，摘要没有输入包数据。内层 ZIP 未包含 `btsnoop_hci.log` 等文件，也未检出 `btsnoop\0` 二进制头。MTK 蓝牙日志模块的启动、属性查询和 socket watcher 日志存在，但不能用它们证明厂商日志已保存或包含在本次 ZIP 中。

21:45:52–54 已有关闭/开启蓝牙的记录。因此仅从这份报告，不应把问题归结为“忘记开 HCI 抓包或没有重启蓝牙”；现有证据是开关属性为 full，而导出的附件没有包数据。

本次没有找到云端 URL、HTTP 请求/响应 Body、`linkOrder*` 内容、BLE Write/Notify payload 或可确认为业务帧的 `A801...` / `A80410...` 数据。无法新增金额偏移、帧长、校验向量、订单字段实值或退款到账证据。

ATT 栈中可见发现/写响应的 opcode 日志，但没有打印通知 payload。**不能把“没有 opcode 27/29 日志”当成设备没有通知**；AOSP 同系实现会将 Notify/Indicate 提前转入单独处理分支。[AOSP gatt_cl.cc](https://android.googlesource.com/platform/system/bt/+/1f118853c585488577a1d929014973a6a9a04064/stack/gatt/gatt_cl.cc)

### 6.4 下一份数据应补什么

最有价值的是同一次“连接 → 成功开水 → 关水 → 查看结算”的**实际 HCI 文件**，以及对应的 HTTP 抓包。抓包前先确认手机确实生成了可导出的非空 `btsnoop_hci.log`；不要仅再次导出相同类型的普通日志并假设它必然包含 HCI。

AOSP 官方说明多数设备将 HCI 日志放在 `/data/misc/bluetooth/logs`，并要求启用 HCI snoop 后重启蓝牙；也提供 `btsnooz.py` 提取 bugreport 内的摘要。厂商可改变存储和导出方式，本次 MTK/MIUI 报告的空摘要无法用提取脚本还原出不存在的数据。[AOSP 蓝牙调试说明](https://source.android.com/docs/core/connect/bluetooth/verifying_debugging)

当前协议变化仅为新增这台水表的名称识别线索、HNH 特征及无响应写的实机佐证；帧内容、服务端签名响应与真实结算结果仍保持“未实测”。
