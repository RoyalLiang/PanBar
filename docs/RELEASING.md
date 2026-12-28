# 发布流程 Release Guide

> PanBar 走开源 + 公证签名分发路线。本文档覆盖从打 tag 到用户能装上为止的全部步骤。

---

## 0. 一次性准备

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
VERSION=0.2.0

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

## 2. 自动发布(推荐)

把代码 push 到 `main`,然后:

```bash
git tag 0.2.0
git push origin 0.2.0
```

GitHub Actions `.github/workflows/release.yml` 会自动:
1. 构建 Release
2. 用 secrets 里的证书签名
3. 公证 + staple
4. 打 DMG + ZIP
5. 创建 GitHub Release 并上传产物

## 3. 用户安装路径

- DMG:用户双击挂载 → 拖 PanBar.app 到 Applications
- 第一次启动 macOS 可能提示"无法打开",右键 → 打开 → 信任(只需一次)
- 公证后通常没这一步

---

## 4. 常见问题

### codesign 报 "no identity found"

Developer ID 证书没装上,或 `DEV_ID` 串写错。用 `security find-identity -p codesigning -v` 看实际证书名。

### 公证一直 In Progress

`xcrun notarytool log <submission-id> --keychain-profile panbar-notary` 查看具体错误,常见是 entitlements 不匹配或漏签了内嵌的 framework。
