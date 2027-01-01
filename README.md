<p align="center">
  <img src="wloc.jpg" width="144" />
</p>

# Apple WLOC 定位修改

修改 Apple 网络定位服务 (WiFi/基站) 返回的坐标，实现 iOS 网络定位虚拟定位。打开在线选点页面选位置即可生效，无需手动填经纬度。

> ✅ **`wloc` 原生巨魔伴侣 App（v1.8.2 · 已实机验证 iPhone 13 mini / iOS 16.6.1）**
>
> 本仓库在 [`ios/`](ios/) 下提供原生 TrollStore 伴侣 App **`wloc`**（含 WidgetKit 桌面小组件），与 **Shadowrocket（小火箭）** 配合使用（无需重写 VPN/MITM，永久免签）：
>
> - **实机验证通过（iPhone 13 mini · iOS 16.6.1 · TrollStore）**：`trustd` 路径/存储权限正常、helper `uid=0`、`Live DB open(O_RDWR): OK`、`journal_mode=delete`、`content=131; schema=3`、`Target rule: present`。
> - **核心功能（全屏毛玻璃卡片交互，底层对接小火箭 WLOC）**：
>   - **全屏地图首页**：Apple 标准/卫星/混合 + OSM/Esri 纯 WGS-84 全球图层切换；大陆点选自动 GCJ-02 ↔ WGS-84 双向纠偏（港澳台与海外零偏移）；蓝色选点/绿色已生效双标记点（点击绿色标记点自动聚焦当前生效位置）与 `CLGeocoder` 反向地址解析；实时锁定/漂移检测与 2.5s 自动复检。
>   - **顶部悬浮组件**：毛玻璃搜索栏（地名联想下拉、粘贴苹果/高德/百度/Google 地图链接及短链展开、手动输入坐标）、左上实时连接与漂移状态胶囊（`已锁定` / `已漂移` / `就绪` / `VPN 断开` / `待移除规则` / `待重启生效`，支持一键连接小火箭或打开配置页）、右上 3 键悬浮工具条（配置与诊断 / 图层 / 定位）。
>   - **底部可折叠悬浮卡片（`定位 / 收藏` 2-Tab）**：「定位」页含精度/扰动胶囊、点击复制坐标、统一主按钮（开始定位 / 更新定位 / 刷新定位 / 一键连 VPN）及生效后的「停止并恢复」；「收藏」页支持点击定位并同步恢复保存的精度/扰动、长按重命名收藏、左右滑快速收藏/取消收藏、左滑删除与分类清空。
>   - **配置与诊断页（右上角齿轮 / 左上状态胶囊进入）**：提供 **`① trustd 证书锁定规则`**（自动体检 + 一键备份移除/恢复 + 弹窗重启/关机 + 可折叠原始日志）、**`② 小火箭联动配置`**（4 步 PiP 画中画实时指引）、**`③ 偏好设置`**（大陆地图自动纠偏开关、写入/清除后自动弹小窗开关），以及底部 **`一键恢复原厂配置（PiP 指引）`**。
>   - **原生 WidgetKit 桌面小组件**：支持小号/中号地图缩略图卡片，三态显示（`已生效` / `已漂移` / `真实定位`，自动跟随系统简中/英文），写入或刷新后通过 App Group 后台同步更新。
> - **配套模块（已内置防热更规则）**：[`modules/wloc.module`](modules/wloc.module)（Shadowrocket）、`wloc.sgmodule`（Surge）、`wloc.lpx`（Loon）、`wloc.stoverride`（Stash）均已内置 3 条防热更规则（`gdmf.apple.com`、`gdmf-ados.apple.com`、`updates-http.cdn-apple.com` → `REJECT`）。
> - **免 Mac 自动打包**：推送代码到 GitHub 后，[`.github/workflows/build-ios.yml`](.github/workflows/build-ios.yml) 会在 `macos-15-intel` 上自动跑单元测试、编译主 App / Root Helper / WidgetKit 扩展、`ldid` 签名（含 XML + DER entitlements），并在 Actions **Artifacts** 中产出 `wloc-v*.ipa` 与 `SHA256SUMS`。
> - **使用步骤**：① 用 TrollStore 安装 `wloc.ipa` → ② 点右上角齿轮进入「配置与诊断」移除 `trustd` 规则并**完整重启手机** → ③ 小火箭订阅 `wloc.module`（已含防热更规则）→ ④ 开启 MITM 并信任小火箭 CA → ⑤ 回 `wloc` 选点生效。

> ⚠️ **2026-11-04 更新：iOS 26 上也开始出现同样的情况，iOS 18 上也有反馈。**
>
> 2026-11-04 起，多位用户在 Issues 反馈，对 `gs-loc.apple.com` / `gs-loc-cn.apple.com` 的 MITM 拦截突然失效，提示「此服务器的证书无效」或「未受信任」：
>
> - iOS 26.2.1、26.5、26.7、26.7.2：[#121](https://github.com/Yu9191/wloc/issues/121)、[#123](https://github.com/Yu9191/wloc/issues/123)
> - iOS 18.5、18.7.1、18.7.7：[#122](https://github.com/Yu9191/wloc/issues/122)
>
> 有设备并没有更新过系统（[#123](https://github.com/Yu9191/wloc/issues/123)），也有用户反馈是**重启设备之后**才失效的。另有用户反馈，同一张 CA 拦截 `example.com` 等非 Apple 域名仍然正常，只有 `*.apple.com` 被拒（[#123](https://github.com/Yu9191/wloc/issues/123)），现象和下面 iOS 27 beta 6 起的限制相似。
>
> **原因还没有被证实，但已经有一份调查：** 有用户在越狱的 iOS 16.6 设备上查到，系统在 11 月 4 日自动更新了证书校验规则库（`trustd` 的 `pinningrules`），给这两个域名加了「必须由 Apple 签发」的校验，非 Apple 根签发的证书会被直接拒绝（详见 [#130](https://github.com/Yu9191/wloc/issues/130)）。这是越狱用户在自己设备上查到的，我们没有自己验证。目前收到的反馈绝大部分都是同样的现象。
>
> **在查清楚之前：** 现在还能用的设备，建议先不要重启，也不要升级系统。已经失效的设备，请把精确到小数点后的系统版本、代理工具及版本、有没有更新或重启过、报错截图补充到上面的 Issue 里，不要重复开新的。

> ⚠️ **iOS 27 beta 6 起，系统已禁止对 `gs-loc.apple.com` / `gs-loc-cn.apple.com` 进行 MITM 拦截，本项目在这些版本上无法使用。**
>
> 实测（beta 8）确认限制发生在 **TLS 证书校验层**：`locationd` 仍然正常走系统代理，请求确实到得了中间人，但它会拒绝任何非 Apple CA 签发的证书 —— 即使该 CA 已在「证书信任设置」里打开完全信任（同一台设备、同一张 CA 拦截其他域名是成功的）。
>
> 由于校验发生在设备内部的 `locationd` 进程中，**改用软路由 / 网关侧透明代理 / 换其他 MITM 工具同样无效** —— 这些方案改变的只是流量路径，而问题出在路径终点。完整测试数据见 [#113](https://github.com/Yu9191/wloc/issues/113)。
>
> 目前只能停留在受影响版本之前的系统。

---

## 当前状态与替代方案

> 最后更新：2026-11-17。一句话结论：**MITM 通道被 Apple 从系统信任层封堵，已收到规则更新的设备没有无损修复方案**，只剩「提前拦住规则下发」「替换设备里的规则文件」「绕开网络层」三类办法，且各有硬前提。

### 为什么「什么都没做」也会失效

规则不随系统升级下发，走的是独立的后台资产通道：

```mermaid
flowchart LR
    A["Apple PKITrustSupplementals<br/>（后台资产）"] --> B["mobileassetd<br/>静默下载"]
    B --> C["trustd 重写<br/>pinningrules.sqlite3"]
    C --> D["gs-loc 必须 Apple 签发证书"]
    D --> E["用户 CA 被拒<br/>-67880"]
```

- 规则文件：`/private/var/protected/trustd/pinningrules.sqlite3`
- 版本号在不同分支上叫法不一（131 / 1013 / 1014，以及 20 / 31 / 33 这套），社区口径也不统一：有人按「需低于 1014」判断（[#204](https://github.com/Yu9191/wloc/issues/204)），也有人报告版本 33 同样失效（[#192](https://github.com/Yu9191/wloc/issues/192)）。**别盯数字，以「这台设备的 `gs-loc` 还能不能被 MITM」为准。**

### 影响范围（社区已反馈，与设备型号无关）

| 系统版本 | 状态 |
|----------|------|
| iOS 15.4 / 16.4 / 16.6 / 16.7.14 | 失效 |
| iOS 18.3.1 / 18.5 / 18.7.1 / 18.7.8 | 失效 |
| iOS 26.0 – 26.6.2 | 失效 |
| iOS 27 beta | 失效（另有 `locationd` 层同类限制） |

### 如何判断是这个原因

同一台设备、同一张 CA：普通域名能正常 MITM，只有 `gs-loc*` 在 **TLS 握手阶段**就被拒（脚本日志里根本看不到请求）——这就是证书固定规则，而不是证书没装好或模块没启用。

### 上游 issue 索引

一手信息在 [Yu9191/wloc/issues](https://github.com/Yu9191/wloc/issues)：

| Issue | 内容 | 参考价值 |
|-------|------|----------|
| [#204](https://github.com/Yu9191/wloc/issues/204) | iOS 16.7.14 失效；称屏蔽域名「亲测可用」 | 最新数据点（11-17） |
| [#200](https://github.com/Yu9191/wloc/issues/200) | iPadOS 26.6.1 被热更到 1014 | 确认后台静默下发 |
| [#199](https://github.com/Yu9191/wloc/issues/199) | 越狱机替换旧 sqlite，重启后被改回 | 证明**只改文件不够**，还要拦住下发 |
| [#198](https://github.com/Yu9191/wloc/issues/198) | 「版本 33 昨天还可以用今天就不行了」 | 典型体感，与版本无关 |
| [#196](https://github.com/Yu9191/wloc/issues/196) | iOS 26.5 报证书无效 | 与本文档描述的现象一致 |
| [#195](https://github.com/Yu9191/wloc/issues/195) | Reject 域名 + PKI 描述文件阻止资产更新 | 唯一有多日存活记录的方向，含副作用 |
| [#193](https://github.com/Yu9191/wloc/issues/193) | 恢复出厂后维持 1013 | 已被作者关闭（`not_planned`），成功率不稳 |
| [#192](https://github.com/Yu9191/wloc/issues/192) | iPhone 7P 版本 33 也不行 | 老系统同样中招 |
| [#191](https://github.com/Yu9191/wloc/issues/191) | 18.7.1 与 26.5 同时失效 | 「前一秒 1012，下一秒 1014」 |
| [#173](https://github.com/Yu9191/wloc/issues/173) | TrollStore 修改 `pinningrules.sqlite3` | **有现成工具**，但受 TrollStore 版本窗口限制 |
| [#130](https://github.com/Yu9191/wloc/issues/130) | 规则库与 `-67880` 的调查 | 根因排查的起点 |
| [#113](https://github.com/Yu9191/wloc/issues/113) | 网关侧 MITM 是否可行 | 实测不可行，附完整握手日志 |

上游代码最后一次提交是 2026-11-07，只改 README，没有脚本层修复——维护者认为根因在 Apple 侧。

### 三条替代路线

| 路线 | 前提 | 效果 | 主要代价 |
|------|------|------|----------|
| **A. 拦住资产下发** | 抹机回到固件自带版本，或设备尚未更新 | 可继续用本项目 | 代理闪断一次即前功尽弃；相册消除等功能可能失效 |
| **B. 替换规则文件** | TrollStore（iOS ≤ 16.6.1 或 17.0）或越狱 | 可继续用本项目 | 版本窗口极窄；系统可能重新写回 |
| **C. USB 开发者通道** | 数据线 + 开发者模式 + 电脑 | 能改定位，**但带模拟标记** | 需插线；重启/拔线失效；可能被 App 识别 |

三者互斥，按手头条件选。

#### A. 拦住资产下发

最小域名集合（来自 #193 / #195 / #204 的实测）：

```
HOST-SUFFIX,gdmf.apple.com,REJECT
HOST-SUFFIX,gdmf-ados.apple.com,REJECT
HOST-SUFFIX,updates-http.cdn-apple.com,REJECT
```

再加一份只含以下内容的配置描述文件做双保险：

```xml
<key>allowOTAPKIUpdates</key>
<false/>
```

- `gdmf` 负责**检测更新**，`updates-http` 是下载渠道，两者都要拦；
- 不要再加 `updates.cdn-apple.com`（App Store 无法下载）和 `mesu.apple.com`（钱包绑卡失败）；
- **代理不能断**——有实例是「拦了域名 + 装描述文件，断开一会儿代理后立刻被热更到 1014」；
- 会顺带挡掉 OTA（正是想要的效果），但可能影响天气 App 分钟级推送等其他 Apple 服务；
- **验证状态**：同一用户在 11-10 至 11-17（约一周）维持可用（#195 / #204）。属于「值得一试」，不是「已证实稳定」，且必须从**尚未被更新的设备**（或抹机后）开始。

#### B. 替换规则文件（TrollStore / 越狱）

都是删掉 `pinningrules.sqlite3` 里 `gs-loc` 的两条规则，再重启让 `trustd` 重新加载：

| 工具 | 说明 |
|------|------|
| [`spirit-n/WLOCRules`](https://github.com/spirit-n/WLOCRules) | 开源（C），检查 / 移除 / 恢复，带备份与事务；在 iOS 15.8 + 版本 33 上验证过 |
| [`DKJone/OSPinOverload`](https://github.com/DKJone/OSPinOverload/releases) | 闭源 .tipa，流程更简单：安装 → 检查 → 启用定位兼容 → 重启 |

`WLOCRules` 流程：检查（`Target rule: present`）→ 应用修改（备份到 `/private/var/root/wloc-pinning-v131.sqlite3`）→ 重启 → 再检查应为 `absent`。恢复时点「恢复规则」再重启。

版本窗口（硬限制）：

| 工具 | 支持范围 |
|------|----------|
| TrollStore | iOS 14.0 – 16.6.1、17.0 |
| Dopamine | iOS 15.0 – 18.7.1；26.0 – 26.0.1（仅 A12/A13） |
| palera1n | A8–A11（iPhone 6s ~ X），checkm8 硬件漏洞 |

> 例：iOS 26.5 三条都不满足——没有 TrollStore、不在 Dopamine 列表内、也不是 A11 及更早机型。这类设备只能走 A 或 C。

**安全提示：** 删掉证书固定等于允许任意 CA 对 `gs-loc.apple.com` 做中间人。这是方案的目的，也意味着其他软件或恶意证书同样能拦这两个域名。备份在 `/private/var/root/`，可随时恢复。

#### C. USB 开发者定位通道

手机开启「设置 → 隐私与安全性 → 开发者模式」并连接数据线，电脑上：

```bash
# iOS 17+ 必须先建隧道（另开窗口保持不关；Windows 需管理员权限）
sudo python3 -m pymobiledevice3 remote tunneld

# 设置位置（纬度在前）
python3 -m pymobiledevice3 developer dvt simulate-location set -- 22.544577 113.94114

# 恢复
python3 -m pymobiledevice3 developer dvt simulate-location clear
```

这是 Xcode 定位模拟所用的同一套机制，坐标在设备内部注入，**完全不经过网络**，因此不涉及 `gs-loc` 的证书校验。

**限制：**

- 拔线 / 重启即失效；
- iOS 17+ 的 RemoteXPC 隧道在 Windows 上需要额外网络驱动且要管理员权限，是最容易卡住的一步；
- **会被识别**：iOS 15+ 的目标 App 可读取 `CLLocation.sourceInformation.isSimulatedBySoftware`（以及 `isProducedByAccessory`），Apple 文档明确建议 App 在非调试场景下据此拒绝该位置；此外还有开发者模式痕迹、坐标与 Wi-Fi/基站不一致、位置完全静止等启发式判断。

即：这条路解决「能不能改」，不解决「会不会被发现」。

### 仍在维护的开源工具（USB 通道）

| 项目 | 最近提交 | Star | 平台 |
|------|----------|------|------|
| [`doronz88/pymobiledevice3`](https://github.com/doronz88/pymobiledevice3) | 2026-11-12 | 3031 | 全平台 CLI，生态基础 |
| [`Schlaubischlump/LocationSimulator`](https://github.com/Schlaubischlump/LocationSimulator) | 2026-11-05 | 3178 | macOS GUI，地图选点 / 路线 |
| [`cashwu/iphoneLocationMove`](https://github.com/cashwu/iphoneLocationMove) | 2026-11-05 | 63 | macOS GUI，A→B 步行路线 |
| [`lvalen91/Location-Simulator`](https://github.com/lvalen91/Location-Simulator) | 2026-10-08 | 13 | macOS GUI |

**Windows 侧目前没有成熟的开源 GUI**，只有命令行；macOS 上开箱可用。

### 恢复真实定位

- 用过 C：`simulate-location clear`，或直接拔线重启；
- 用过 B：在工具里点「恢复规则」并重启；
- 用过 A：解除域名拦截并删除描述文件，等资产自然更新；
- 模块仍在但坐标已清空：脚本进入透传模式，不修改响应（见下方「取消虚拟定位」）。

---

## 订阅地址

**Surge:**
https://raw.githubusercontent.com/odddouglas/wloc-location/refs/heads/main/modules/wloc.sgmodule

**Quantumult X:**
https://raw.githubusercontent.com/odddouglas/wloc-location/refs/heads/main/modules/wloc.conf

**Loon:**
https://raw.githubusercontent.com/odddouglas/wloc-location/refs/heads/main/modules/wloc.lpx

**Stash:**
https://raw.githubusercontent.com/odddouglas/wloc-location/refs/heads/main/modules/wloc.stoverride

**Shadowrocket(小火箭):**
https://raw.githubusercontent.com/odddouglas/wloc-location/refs/heads/main/modules/wloc.module

> Egern 可直接使用 Surge 模块
> Stash 请直接订阅上面的 `.stoverride`，无需用 Script Hub 转换

### 默认扩展域名支持

默认模块已覆盖目前已知的完整 WLOC 域名集合：

- `gsp-ssl.ls.apple.com`
- `bluedot.is.autonavi.com`
- `bluedot.is.autonavi.com.gds.alibabadns.com`


---

## 快捷指令（推荐，最方便）

直接用快捷指令切换 / 清除定位，无需打开选点页面：

- **wloc 设置地理位置**：https://www.icloud.com/shortcuts/a82717d8fdad4e6280866fcf911173f7
- **wloc 清理恢复位置**：https://www.icloud.com/shortcuts/f42632d406504f24a2cd163af4fe012f

**用法**

- **设置位置：** 在地图 App 里选好位置（长按地图选点）→ 共享 → 选「wloc 设置地理位置」即可切换。
  - 苹果地图：选点 → 共享 → 「wloc 设置地理位置」
  - 高德地图：选点 → 分享 → **更多** → 「wloc 设置地理位置」
- **清理位置：** 点「wloc 清理恢复位置」即可恢复真实定位。

支持苹果地图、高德（含短链，自动跟跳转 + GCJ-02→WGS84 坐标换算）。

> 前提：代理已开 + 模块已启用 + 信任 `gs-loc.apple.com`。选点页面（Worker / Pages）方案仍保留，见下方。

---

### 关于地图链接解析（worker）

为了让苹果地图和高德走同一条流程，链接统一发给 `wloc-spoofer.wloc.workers.dev/api/parse` 解析：

- **高德**：分享出来是短链，真实坐标只藏在 302 跳转的 `Location` 头里，且是 GCJ-02 偏移坐标。快捷指令既读不到跳转头、也难做坐标换算，所以由 worker 跟跳转 → 抠坐标 → GCJ-02→WGS84 → 返回经纬度。
- **苹果地图**：链接里直接带 `coordinate=纬度,经度`，但在**中国大陆同样是 GCJ-02 偏移坐标**，所以和高德一样由 worker 做 GCJ-02→WGS84 换算后返回；境外坐标会自动跳过换算（`out_of_china` 判断）原样返回。除了统一坐标系，走同一接口也方便统一处理短链、文本夹链接、名称解码等。

**隐私：** `/api/parse` 是纯转发解析——收到链接 → 跟跳转 → 解析坐标 → 返回 JSON，全程不写任何存储、不记日志、不缓存，处理完即丢（`wrangler.jsonc` 里已显式关闭 observability）。跟跳转时只接受 http/https，单次请求 8 秒超时、只读响应正文前 512 KB。

**不放心可自行部署：** worker 源码完全开源，可自己部署一份替换上面的地址：

- 路由：[`worker/src/index.js`](worker/src/index.js)
- 链接解析与坐标换算：[`worker/src/parse.js`](worker/src/parse.js)
- 选点页面：[`worker/src/page.js`](worker/src/page.js)、[`worker/src/gcj-browser.js`](worker/src/gcj-browser.js)
- 部署后把快捷指令里的 `wloc-spoofer.wloc.workers.dev` 换成你自己的 worker 域名即可。

解析逻辑带一套不联网的回归测试，改动后跑一下：

```bash
cd worker && npm install && npm test
```

**坐标系说明：** 页面内部一律以 WGS84 为准。底图切到「高德」时，瓦片画的是 GCJ-02
地物，与 Leaflet 的 WGS84 像素映射差着一个偏移量（深圳一带约 600 米），页面会在
选点/落点时自动双向换算，所以在任意底图上点选得到的都是同一个 WGS84 坐标。

各家地图的坐标系不同，换算按「来源 × 地区」分派：

| 来源 | 中国大陆 | 港澳台 |
|------|----------|--------|
| 苹果地图 / Google | GCJ-02，需换算 | **WGS84，不换算** |
| 高德 / 百度 | GCJ-02 / BD-09，需换算 | 同左，仍需换算 |

**港澳台建议优先用苹果或高德的链接。** 百度在港澳台的分享短链，坐标要靠网页脚本
带反爬令牌去查，服务端取不到；变通办法是在浏览器打开该链接，等地址栏变成
`map.baidu.com/poi/名称/@数字,数字,19z` 之后复制整条地址再粘贴——但百度的针脚位置
与苹果/高德常有几十到两百米的出入（大陆约 5 米，港澳台可达 240 米），精确定位时
不建议用它。

---

<details>
<summary><b>使用方法</b></summary>

1. 订阅模块并启用 MITM
2. 打开在线选点页面（公共 Worker，建议添加到主屏幕）
3. 地图选位置 / 搜索地名 / 粘贴地图链接
4. 点击「储存到设备」
5. 下次 Apple 定位触发时自动生效

支持 Apple Maps / Google Maps / 高德 / 百度 / 坐标文本 链接解析。

> **iOS 26/27 及更高版本注意：** Apple 从 iOS 26 开始大幅强化了 `locationd` 的定位缓存机制，系统会将之前获取的真实定位结果缓存在内存中并长时间复用。这意味着安装模块或切换目标坐标后，即使脚本已成功修改了 WLOC 响应（日志显示"已修改"），系统仍可能继续使用缓存中的旧坐标，导致定位看起来没有变化。
>
> **解决方法：重启设备。** 重启会清空 `locationd` 的内存缓存，系统重新发起 WLOC 请求时会拿到修改后的坐标。飞行模式开关、关闭定位服务等方式在 iOS 26+ 上**无法**清除此缓存，必须重启。iOS 15~18 通常不需要重启即可生效。
>
> ⚠️ **2026-11-04 起请谨慎重启：** 有用户反馈重启之后无法再拦截 `gs-loc.apple.com`（见页首更新）。重启前请知悉：如果重启后拦截失效，定位修改就不会再生效，系统会回到真实定位。

**高版本系统推荐操作流程（成功率最高）：**

方法一：
1. 先在选点页面选好需要修改的定位并储存到设备
2. 开飞行模式 → 关闭定位服务 → 重启设备
3. 关闭飞行模式（WiFi 也要关）→ 连接代理工具（确认 VPN 图标出现）→ 打开定位服务
4. 打开地图验证

方法二：
1. 关闭定位服务
2. 在选点页面选好位置并储存到设备
3. 打开定位服务 → 弹出「允许访问位置信息」时选择**「下次询问或在我共享时」**
4. 打开地图验证

</details>

<details>
<summary><b>工作原理</b></summary>

```
选点页面 → fetch gs-loc.apple.com/wloc-settings/save?lon=x&lat=y
         → 代理模块拦截 → wloc-settings.js 写入 $persistentStore
         → 下次 WLOC 触发 → wloc.js 读取坐标 → patch protobuf 响应
```

模块包含两条规则：
- `wloc.js` — 拦截 `/clls/wloc` 响应，解析 protobuf 并替换坐标
- `wloc-settings.js` — 拦截 `/wloc-settings/save` 请求，写入持久化存储

</details>

<details>
<summary><b>参数配置</b></summary>

| 参数 | 说明 | 默认值 |
|------|------|--------|
| longitude | 目标经度(在线选点优先) | null (透传) |
| latitude | 目标纬度(在线选点优先) | null (透传) |
| accuracy | 精度(米) | 25 |
| randomRadius | 扰动半径(米)，每次定位在目标点周围随机偏移，0=关闭 | 0 |
| logLevel | 日志级别 | info |

优先级: 在线选点储存 > 模块参数 > 默认值

> **扰动半径说明：** 启用后每次定位响应会在目标坐标周围指定米数内随机偏移，避免每次定位结果完全相同。Surge/Loon/Stash/Shadowrocket 可在模块参数中设置；QX 用户可通过选点页面设置。默认 0（关闭），不影响现有用户。

</details>

<details>
<summary><b>取消虚拟定位 / 恢复真实定位</b></summary>

**方法一：关闭或删除模块**（推荐）

关闭模块后脚本不再拦截 WLOC 请求，系统自动恢复真实定位。iOS 26+ 需要重启设备清除定位缓存。

**方法二：清除持久化数据（透传模式）**

清除已保存的坐标后，脚本进入**透传模式**——不修改 WLOC 响应，直接放行原始数据，系统自动恢复真实 GPS 定位。

**透传模式触发条件：** 持久化数据为空（null）且模块参数为默认值（113.94114, 22.544577）时，脚本判定用户未自定义坐标，自动跳过修改。模块默认参数无需更改，仅清除持久化数据即可触发透传。

在代理工具中删除持久化数据，字段名为 `wloc_settings`：

- **Surge** — 脚本编辑器运行: `$persistentStore.write(null, "wloc_settings")`
- **Quantumult X** — 运行: `$prefs.removeValueForKey("wloc_settings")`
- **Loon** — 运行: `$persistentStore.write(null, "wloc_settings")`

清除后重启设备即可恢复真实定位。无需关闭模块，脚本会自动检测到无自定义坐标并跳过修改。

> **注意：** 如果用户在模块参数中手动修改了经纬度（非默认 113.94114, 22.544577），即使清除持久化数据，脚本仍会使用模块参数中的坐标进行修改。只有保持默认参数不变时，清除持久化数据才会进入透传模式。

</details>

<details>
<summary><b>收藏位置功能</b></summary>

在线选点页面支持收藏多个位置，方便来回切换：

- **添加收藏**：选好位置后点击「收藏位置」→ 输入备注名称（支持中文/英文/数字，最多 30 字）→ 保存
- **快速切换**：点击收藏列表中的位置 → 地图自动跳转 → 点「储存到设备」即可切换
- **当前生效标记**：与设备已保存坐标一致的收藏会显示「✓ 当前生效」
- **删除管理**：单个删除（×按钮）或清空全部
- **当前生效坐标**：页面显示设备端持久化数据（wloc_settings），支持刷新查询和清除

**数据存储说明：**
- **收藏列表** → 保存在浏览器 `localStorage`（仅用于选点页面的 UI 便捷操作）
- **生效坐标** → 保存在代理工具持久化存储 `$persistentStore`（脚本运行时实际读取的数据）

两者独立存储。收藏列表是浏览器端的辅助数据，清除浏览器缓存或换浏览器后需重新收藏，但不影响已储存到设备的生效坐标。

</details>

<details>
<summary><b>自部署 Worker（推荐）</b></summary>

公共选点页面有请求上限，建议部署自己的实例：

- **Workers**: `https://wloc-spoofer.wloc.workers.dev/`
- **Pages**: `https://wloc-pages.pages.dev/`

**一键部署（Workers）：**

[![Deploy to Cloudflare Workers](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/odddouglas/wloc-location/tree/main/worker)

> 一键部署仅支持 Workers 模式，点击按钮后按提示授权即可完成部署。

**手动部署（Workers）：**

```bash
# 1. 克隆仓库
git clone https://github.com/odddouglas/wloc-location.git
cd wloc-location/worker

# 2. 安装依赖
npm install

# 3. 登录 Cloudflare（首次需要）
npx wrangler login

# 4. 部署
npm run deploy
```

部署成功后会得到你自己的 Worker 地址（如 `https://wloc-spoofer.<你的子域名>.workers.dev`），用这个地址选点即可。

> 免费账户每天 10 万次请求，个人使用完全够用。

<details>
<summary>高级：Pages 部署</summary>

Pages 部署不支持一键按钮，需要手动执行：

```bash
git clone https://github.com/odddouglas/wloc-location.git
cd wloc-location/worker
npm install
npm run pages:deploy
```

> 必须走 `npm run pages:deploy`（它带 `-c wrangler.pages.jsonc`）。直接跑
> `wrangler pages deploy dist` 会丢掉配置里的 compatibility 设定。

部署时会提示设置 production branch，输入 `main` 即可。部署成功后得到 `https://<项目名>.pages.dev` 地址。

Pages 和 Workers 功能完全一致，按需选择即可。

</details>

</details>

<details>
<summary><b>注意事项</b></summary>

- 需要 MITM 证书信任 `gs-loc.apple.com` 和 `gs-loc-cn.apple.com`
- 2026-11-04 起，iOS 26、iOS 18 的多个版本上出现这两个域名拦截失效（提示证书无效），原因未确认，详见页首更新
- 仅修改网络定位(WiFi/基站)，不影响 GPS 硬件定位
- iOS 在 GPS 信号强时可能忽略网络定位结果
- 适用于 WiFi 定位为主的室内场景效果最佳
- 选点页面需在代理模式下使用（Safari 走代理才能拦截储存请求）

</details>

---

## 致谢

- [proxypin-wloc-spoofer](https://github.com/FFF686868/proxypin-wloc-spoofer) - 原始 WLOC 定位修改思路 by FFF686868
- [NSNanoCat/Util](https://github.com/NSNanoCat/util) - 跨平台脚本工具框架

### 贡献者

- [@YmlyZA](https://github.com/YmlyZA) - 百度地图支持、港澳台边界处理、GCJ 换算优化、回归测试覆盖 ([#83](https://github.com/Yu9191/wloc/pull/83))
- [@YeTianXingShi](https://github.com/YeTianXingShi) - randomRadius 随机坐标扰动功能原始实现 ([#70](https://github.com/Yu9191/wloc/pull/70))
- [@SajoLuo](https://github.com/SajoLuo) - Stash 响应格式修复 ([#66](https://github.com/Yu9191/wloc/pull/66))
- [@SkywardLab](https://github.com/SkywardLab) - 扩展 WLOC 备用域名拦截 ([#90](https://github.com/Yu9191/wloc/pull/90))
- [@beiming0000](https://github.com/beiming0000) - 逗号小数格式坐标丢失问题报告 ([#96](https://github.com/Yu9191/wloc/issues/96))

---

## 许可证

本项目采用 [AGPL-3.0](LICENSE) 许可证。未经授权，禁止将本项目代码用于商业产品或上架应用商店。
