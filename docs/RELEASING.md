# 发布流程 Release Guide

> 正式版必须使用 Developer ID 签名并完成 Apple 公证。测试版使用临时签名，发布时必须标明未经公证，macOS 可能阻止打开。

---

## 0. 正式版的一次性准备

### 0.1 Apple Developer 账号

- 加入 [Apple Developer Program](https://developer.apple.com/programs/) ($99/年)
- 在 Apple Developer 后台创建 **Developer ID Application** 证书并下载 `.p12`
- 记下 Team ID(在账号 → Membership)

### 0.2 App-specific Password(用于公证)

- 登录 <https://appleid.apple.com>
- Security → App-Specific Passwords → 生成一个,用途填 "PanBar Notarization"

### 0.3 本地凭据(Makefile 用)

创建 `.env`(已被 .gitignore):

```env
DEV_ID="Developer ID Application: Your Name (TEAMID12345)"
NOTARY_KEYCHAIN_PROFILE=panbar-notary
```

把 app-specific 密码存入 Keychain profile,避免明文:

```bash
xcrun notarytool store-credentials panbar-notary \
  --apple-id "you@example.com" \
  --team-id "TEAMID12345" \
  --password "xxxx-xxxx-xxxx-xxxx"
```

### 0.4 GitHub Actions Secrets

打 Tag 自动发布前,在 GitHub 仓库 Settings → Secrets and variables → Actions 添加:

| Secret | 值 |
|---|---|
| `MAC_DEVELOPER_ID_P12_BASE64` | `base64 -i cert.p12` 的输出 |
| `MAC_DEVELOPER_ID_P12_PASSWORD` | p12 的密码 |
| `MAC_KEYCHAIN_PASSWORD` | 临时 keychain 密码(可随便填,只在 runner 里用) |
| `APPLE_ID` | 苹果账号邮箱 |
| `APPLE_APP_SPECIFIC_PASSWORD` | 0.2 生成的 app-specific 密码 |
| `APPLE_TEAM_ID` | 10 位 Team ID |

### 0.5 版本来源

AppVersion.repository 指向 RoyalLiang/PanBar。正式版启动时和手动检查更新时查询 GitHub Releases 的最新公开版本。用户确认后在浏览器中下载，安装由用户完成。Debug 只支持手动检查。

## 1. 本地发布(逐步操作)

```bash
# 1) 更新版本号(MARKETING_VERSION 在 Makefile 里通过 VERSION 传入)
VERSION=0.4.0

# 2) Release 构建
make release-build VERSION=$VERSION

# 3) 签名
make sign

# 4) 公证 + staple
make notarize VERSION=$VERSION

# 5) 打 DMG
make dmg VERSION=$VERSION

# 6) 将公证后的应用重新打包
make zip VERSION=$VERSION
```

如需手动发布，可将 build 下的 DMG 和 ZIP 上传到对应版本的 GitHub Release。已启用以下 tag 工作流时，让工作流创建 Release 即可。

## 2. 在 GitHub Actions 发布

推送到 `release/X.Y.Z` 分支会运行测试，制作 `X.Y.Z-rc.1` 测试包并将其作为构建产物保存。分支推送不会创建 GitHub Release。

在 Actions → Release → Run workflow 选择已验证的分支，填写尚未使用的版本号。也可从该提交推送同名标签触发发布。每个版本只选一种方式。

| 版本格式 | 示例 | 发布行为 |
|---|---|---|
| `X.Y.Z-rc.N` | `0.4.0-rc.1` | 临时签名，在 GitHub 标为预发布版，不作为最新正式版推送 |
| `X.Y.Z` | `0.4.0` | Developer ID 签名并公证，缺少任一凭据时停止 |

要直接发布分支构建中已验证的 `X.Y.Z-rc.1` 安装包，可以在手动运行时填入对应的 `source_run`（Actions 运行编号）。工作流会核对来源仓库、工作流、事件、结果和分支最新提交，使用原提交创建标签。其余情况留空，执行完整构建。

工作流先在 macOS 运行测试，再构建 Apple 芯片和 Intel 通用应用。打包后只读挂载 DMG，检查安装目录、应用标识、版本、架构、许可证和签名。正式版还会检查公证票据和 Gatekeeper。最后核对 SHA-256 并发布 DMG、ZIP 和 `SHA256SUMS`。

## 3. 安装与核验

升级前先导出 JSON 备份。下载同一版本的 DMG 和 `SHA256SUMS`，在下载目录执行以下命令，替换成实际版本号。

```bash
grep '  PanBar-0.4.0-rc.1.dmg$' SHA256SUMS | shasum -a 256 -c -
```

校验通过后，打开 DMG 并将 PanBar.app 拖入 Applications。未公证的测试版可能被 macOS 拦截。仅在信任下载来源且已核对校验值时安装。

## 4. 常见问题

### codesign 报 "no identity found"

Developer ID 证书没装上,或 `DEV_ID` 串写错。用 `security find-identity -p codesigning -v` 看实际证书名。

### 公证一直 In Progress

`xcrun notarytool log <submission-id> --keychain-profile panbar-notary` 查看具体错误,常见是 entitlements 不匹配或漏签了内嵌的 framework。
