# AnhePlayer iOS

独立的原生 iPhone 客户端，最低 **iOS 16**。第一版 `0.1.0` 的验收标准是：用 Windows 给自己的 iPhone 安装侧载包，导入自己的洛雪音源，搜索后在锁屏状态连续播放两首歌。它不是安卓版的完整移植，也不需要 App Store、CocoaPods 或第三方 Swift 包。

## 从 Windows 装到 iPhone

1. 将本工程推送到自己的独立 GitHub 仓库的 `main` 分支。打开 **Actions → iPhone 构建与侧载包**，等待该次运行成功；也可在仓库默认分支用 **Run workflow** 手动触发。工作流用 macOS 的 Xcode 编译真机版本，**不使用 Apple 账号、证书或签名密钥**。
2. 在成功运行的 **Artifacts** 下载 `AnhePlayer-iPhone-unsigned`，在 Windows 解压外层 ZIP，得到 `AnhePlayer-unsigned.ipa`。不要解压 IPA 本身，也不要把未签名 IPA 当成可以直接在 Safari 安装的包。
3. 使用 [Sideloadly](https://sideloadly.io/) 的 Windows 版本，按其说明安装相应的 Apple 驱动，通过 USB 连接并信任 iPhone。选择设备和 IPA，在本机用自己的 Apple 账号签名安装。账号不用交给项目、GitHub 或聊天助手。
4. iOS 提示时，在「设置 → 隐私与安全性 → 开发者模式」启用并重启；如仍提示未受信任，在「设置 → 通用 → VPN 与设备管理」信任自己的开发者身份。免费 Apple 账号的签名通常 **7 天**到期，需刷新签名，不必重新编译。也可使用已配置好的 [AltStore Classic](https://faq.altstore.io/altstore-classic/your-altstore) 导入同一个 IPA。

有 Mac 时，用带有 **iOS 26 SDK 的 Xcode** 打开 `AnhePlayer.xcodeproj`，选择 `AnhePlayer` scheme，选自己的 Team 与唯一 Bundle ID 后可真机运行。编译 SDK 不改变 App 的最低系统要求（iOS 16）。仅生成未签名包时，在仓库根目录执行 `bash scripts/build-ipa.sh`，输出为 `build/AnhePlayer-unsigned.ipa`。

## 第一次打开，先验两条独立路径

| 路径 | 操作 | 预期结果 |
| --- | --- | --- |
| 离线播放 | 打开飞行模式，点「连播《晨光》和《暮色》」，第一段开始后锁屏 | 约 12 秒后听到第二段不同的旋律、锁屏曲名变成《暮色》；再过约 12 秒队列结束。这一步不依赖搜索或音源。 |
| 在线播放 | 恢复网络，在「洛雪音源」通过文件或链接导入可信脚本，回首页搜歌，点「按顺序播放」，第一首响起后锁屏 | 能听到搜索结果对应的歌曲，播完后无需点亮屏幕进入下一首。通过控制中心或耳机暂停、恢复和切歌；回到 App 核对队列位置。 |

**验收补充**：未导入音源时应仍可搜索，点在线播放应提示导入。尝试导入不支持网易云的脚本，原音源应保留。重启后应恢复最后一次成功导入的脚本；移除后重启不应重新出现。切换网络、断开耳机及来电中断后检查播放状态。重启后会恢复队列、曲目和上次保存的进度，不会自动播放；点播放后重新取流并尝试续播。

**音源文件点不动？** 建议先在 App 内进入「洛雪音源 → 从『文件』导入 .js」，可从该页底部核对版本。选择器导入系统提供的文件副本，也能接收被标记为普通文本的 `.js`，但仍会拒绝实际扩展名为 `.txt` 的文件。若在系统「文件」中打开或共享 `.js` 时菜单提供 AnhePlayer，选中后还需点「导入并验证」；系统如果直接预览文件，可回 App 内导入。云端文件无法读取时，可先下载到本机再选。

**从链接导入音源（自 `0.1.2` 起）**：在「洛雪音源 → 从链接导入」粘贴可信的 HTTPS 脚本直链，点「下载并验证」。如果脚本在 GitHub，请复制 **Raw** 地址，而不是文件预览页。直链不必以 `.js` 结尾，但必须返回不超过 2 MB 的 UTF-8 洛雪脚本。导入成功后使用本机副本，重启不会重新下载；如需更新，手动再次导入。流程参考 [Coda](https://github.com/Wow-CaiCai/Coda)。

**播放器**：点底部迷你播放器可展开「正在播放」，查看或拖动进度、切歌；右上角可进入播放队列。音频就绪且支持跳转时，控制中心也可以调整进度。长按搜索结果可选择「接下来播放」或「加入播放队列」；在队列中左滑可以移除歌曲。播放中编辑其他条目不会重播当前曲目，空队列加入歌曲时不会自动开始播放。在 iOS 26 使用系统 Liquid Glass，旧系统使用系统模糊材质。迷你条展开方式参考 [AppleMusicStylePlayer](https://github.com/f728743/AppleMusicStylePlayer)，无第三方播放器依赖。

**我的音乐**：首页提供「我的收藏」和「最近播放」。在搜歌结果长按或在「正在播放」点爱心即可收藏。历史只记录实际开始播放的在线曲目，重复曲目会移到最上面，最多保留 100 首；左滑可移除单条，也可在右上角清空历史。收藏和历史均保存在本机，重新播放时按曲目来源重新取流，不保存音频地址。

**封面和歌词**：「正在播放」页会尝试载入网易云专辑封面，也可切到歌词，跟随进度逐行高亮。音频允许调整进度时，点时间轴歌词可跳到对应位置。歌曲资料由目录单独获取，不依赖音源脚本；网络异常时保留占位封面，加载歌词失败可重试，不会打断播放。

## 首版兼容范围

- 目录与取流分开：网易云免登录搜索一次最多 15 首；搜索不解析播放地址。队列条目保留 `source / sourceId / sourceData`；`wy`、`songmid`、`musicId`、`meta.songId` 等字段按 Android 端格式传给脚本，歌曲 ID 使用字符串。
- 音源需要声明 `wy` 的 `musicUrl`、注册 `lx.on('request', …)`，并支持当前目录条目的 `128k`。支持 UTF-8 `.js`（最大 2 MB）、异步 `inited`、Promise、`setTimeout/clearTimeout`、`lx.request` 回调、JSON/文本/表单请求、buffer、MD5 和 AES-128-CBC/ECB。播放地址须是字符串，不能是需另带鉴权头的对象。如果音源返回 `http://` 音频地址，客户端只替换协议为 `https://` 后交给播放器；服务端不支持 HTTPS 时不会回退到 HTTP。脚本下载和 `lx.request` 仍只允许 HTTPS；依赖明文 HTTP、RSA、zlib、二进制网络响应、Node 模块或浏览器 DOM 的脚本不在兼容范围。
- 脚本仅保存在本机应用目录；导入成功前不替换旧脚本。网络使用隔离的临时会话，不共享系统账号或 Cookie，不向日志打印脚本内容、播放地址或请求头。**只导入自己信任的脚本**：它会在本机执行并可联网，超时提示不是对不可信代码的完整隔离。
- 播放使用 `AVQueuePlayer`，提前解析下一首，使用系统后台音频、控制中心及耳机遥控。没有内置第三方取流服务，也不保证所有音源或音频编码都能被 iPhone 播放。用户歌单、登录、下载和本地曲库导入尚不支持。

## 开发与验证

- `AnhePlayer/Core`：目录解析、音源配置、JavaScriptCore 与 HTTPS 传输。`AnhePlayer/Playback`：系统播放会话与队列。`AnhePlayer/UI`：搜索首页、迷你播放器、正在播放、队列、音源管理。
- Windows 可用 `node --test Tests/bridge.test.cjs` 检查脚本协议；此测试使用固定响应，不声称某个外部音源可用。两段原创试听 AAC 已随包提供，不需要安装 ffmpeg；如要重新生成，可运行 `python scripts/make-samples.py`。
- macOS 工作流额外运行 `Tests/ProtocolSmoke.swift`，检查音源文件校验、链接导入及失败保留、JavaScriptCore 取流、本地收藏与队列快照、封面地址及歌词解析。随后进行 Release 真机构建，检查 arm64、后台音频和文档打开声明、必需资源和 IPA 归档结构。**工程语法检查、CI 编译、真机出声是三个不同的验证步骤**。
- 图标取自 [AnhePlayer-Mobile](https://github.com/raclen/AnhePlayer-Mobile) 的 `app_logo.png`，适配为不透明 iOS 图标；协议映射参考同一项目。许可证见 `LICENSE`。
