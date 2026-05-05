# Nusto 发布前置环境配置（一次性）

> 这是 B1 路径——全脚本打包发布——的前置准备。完成本文档全部步骤后，后续每次发版都是脚本自动跑，无需再访问任何网页。
>
> 预计耗时：30–60 分钟（其中 Apple 后台审批可能要等几分钟到几十分钟）。
>
> 你的 Apple Team ID：**`HGJDNP72M7`**（从 `Developer ID Application: xue min` 证书的 UID/OU 识别出来的，下面会反复用到）。

## 总览

四件事，按顺序做完即可：

1. **生成 CSR**（本地 Keychain Access，2 分钟）
2. **申请 Developer ID Application 证书**（developer.apple.com，5–10 分钟）
3. **生成 App Store Connect API Key**（appstoreconnect.apple.com，5 分钟，只能下载一次注意保存）
4. **把 API Key 存进 keychain profile 给 notarytool 用**（终端，2 分钟）

最后做一个端到端验证。

---

## Step 1：生成 CSR（Certificate Signing Request）

CSR 是你向 Apple 索要证书时附带的"申请书"，里面包含一对公私钥的公钥部分。私钥留在你电脑的 Keychain 里。

### 操作

1. 打开 **Keychain Access**（聚焦搜索 "Keychain Access" / "钥匙串访问" 即可）
2. 顶部菜单栏：**Keychain Access → Certificate Assistant → Request a Certificate From a Certificate Authority…**
   （中文：**钥匙串访问 → 证书助理 → 从证书颁发机构请求证书…**）
3. 弹窗里填：
   - **User Email Address**：你的 Apple ID 邮箱
   - **Common Name**：随意，建议填 `Nusto Developer ID`（仅用于本地辨识，无功能影响）
   - **CA Email Address**：**留空**
   - **Request is**：选 **Saved to disk**（保存到磁盘）
   - 勾上 **Let me specify key pair information**（让我指定密钥对信息）
4. 点 **Continue**
5. 选保存路径，建议 `~/Desktop/nusto.certSigningRequest`
6. 下一页密钥对：
   - **Key Size**：2048 bits
   - **Algorithm**：RSA
7. 点 **Continue**，完成

### 验证

桌面应该有一个 `nusto.certSigningRequest` 文件。Keychain Access 的 **My Certificates** 标签下应该多了一个临时的私钥项（最终签发证书后会自动绑定到这个私钥）。

⚠️ **不要删除桌面这个 CSR 文件**，下一步要上传它。

---

## Step 2：申请 Developer ID Application 证书

这个证书才是公开分发 Mac 应用的"身份"。

### 操作

1. 浏览器打开：<https://developer.apple.com/account/resources/certificates/list>
   - 用你的 Apple ID 登录
   - 如果出现团队选择，选与 Team ID `HGJDNP72M7` 对应的那个
2. 点列表右上角 **蓝色加号 (+) "Create a New Certificate"**
3. 在 **Software** 分组下，选 **Developer ID Application**
   - ⚠️ 不是 "Developer ID Installer"，不是 "Apple Development"，不是 "Apple Distribution"
   - 如果这个选项灰着不能选 → 你在团队里的角色不是 **Account Holder** 或 **Admin**，需要让管理员加权限
4. 点 **Continue**
5. **Profile Type**：选 **G2 Sub-CA (Xcode 11.4.1 or later)**
   - 旧的 G1 别选，2026 年的 macOS 会拒绝
6. 点 **Continue**
7. **Upload a Certificate Signing Request** → 选 Step 1 生成的 `nusto.certSigningRequest`
8. 点 **Continue**
9. 等几秒，页面上出现 **Download** 按钮，点击下载 `developerID_application.cer`
10. 双击 `developerID_application.cer` 文件——会自动打开 Keychain Access 并把证书装进 **login** 钥匙串

### 验证

回到终端跑：

```bash
security find-identity -p codesigning -v | grep "Developer ID Application"
```

应该看到一行类似：

```
1) ABC123...DEF "Developer ID Application: Your Name (HGJDNP72M7)"
```

⚠️ **如果这行没出现**：
- 检查证书是否装进了 **login** 钥匙串（不是 System，不是 iCloud）
- Keychain Access → My Certificates 里有没有展开的小三角，能看到对应的私钥（没有私钥 = 你的 CSR 用错了 Mac 生成的）
- 如果丢了私钥，得回到 Step 1 重新生成 CSR 重新申请

记下证书全名（例如 `Developer ID Application: xue min (HGJDNP72M7)`），后面会写进 `project.yml`。

---

## Step 3：生成 App Store Connect API Key（给 notarytool 用）

公证（notarization）就是把你签名好的 .app 上传给 Apple，Apple 扫描确认无恶意软件后回一张"凭证"贴回 .app。这一步要凭据。

历史上有两种方式：
- **App-specific password**（旧）：用 Apple ID + 一次性密码。手工方便，但脚本里塞密码不优雅
- **API Key**（推荐）：一对密钥文件，能存进 keychain profile，脚本自动调用

我们用 API Key。

### 操作

1. 浏览器打开：<https://appstoreconnect.apple.com/access/integrations/api>
   - 用同一个 Apple ID 登录
2. 顶部 Tab 切到 **Team Keys**（不是 Individual Keys——Individual 绑你个人，团队成员变更会失效；Team Keys 跟团队走，更稳）
   - 如果 Team Keys 标签灰着不能用 → 你的角色权限不够，需要 Admin 帮你
3. 点 **Generate API Key**（或右上角 ➕）
4. 弹窗里填：
   - **Name**：`Nusto Notarization`（自由命名，仅用于辨识）
   - **Access**：选 **Developer**
     - ⚠️ 不需要 App Manager 或 Admin 权限，**Developer 已足够公证用**
5. 点 **Generate**
6. 生成完成后页面会显示：
   - **Issuer ID**（页面上方一长串 UUID，形如 `69a6de70-XXXX-...`）
   - **Key ID**（这条 key 那一行，形如 `2X9ABC4DE5`）
   - **Download API Key** 按钮
7. **立刻** 点 **Download API Key**，下载得到 `AuthKey_<KEY_ID>.p8`
   - 🚨 **这个文件 Apple 只让你下载一次**。下载完后再来这页就没下载按钮了。
   - 如果不小心错过/丢失，得 revoke 这个 key 再生成新的
8. 把 `.p8` 文件移到一个安全位置：

   ```bash
   mkdir -p ~/.appstoreconnect/private_keys
   mv ~/Downloads/AuthKey_*.p8 ~/.appstoreconnect/private_keys/
   chmod 600 ~/.appstoreconnect/private_keys/AuthKey_*.p8
   ```

   （`~/.appstoreconnect/private_keys/` 是 notarytool 默认会查找的位置之一。）

9. **把 Key ID 和 Issuer ID 也复制下来**——下一步要用。可以临时记在便签里，下一步用完就行。

### 验证

```bash
ls -la ~/.appstoreconnect/private_keys/
```

应该看到一个 `AuthKey_<KEY_ID>.p8` 文件，权限 `-rw-------`。

---

## Step 4：把 API Key 存进 keychain profile

`xcrun notarytool` 支持把凭据存进 macOS Keychain，命令行就用一个 profile name 引用，不用每次粘 key 文件路径。

### 操作

替换尖括号里的内容，跑：

```bash
xcrun notarytool store-credentials "nusto-notary" \
  --key ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8 \
  --key-id <KEY_ID> \
  --issuer <ISSUER_ID>
```

参数说明：
- `nusto-notary`：profile 名字，自由起，后续脚本里用这个名字引用。**记牢这个名字**。
- `--key`：Step 3 下载的 `.p8` 文件路径
- `--key-id`：Step 3 页面上的 Key ID
- `--issuer`：Step 3 页面上的 Issuer ID

执行成功会打印 `This process stores your credentials securely in the Keychain.`

### 验证

```bash
xcrun notarytool history --keychain-profile "nusto-notary" | head -20
```

如果凭据有效，会看到（即使空的）历史记录头部，不会报权限错。

如果报 `Unable to authenticate`，最常见原因：
- Key ID 或 Issuer ID 抄错（容易把 Issuer 抄成 Key）
- `.p8` 文件路径错
- API Key 被 revoke 了

---

## Step 5：回到项目，更新签名配置

> 这一步等前 4 步全做完再做。可以让我来改也可以你自己改，先放在这供参考。

`project.yml` 里目前是：

```yaml
CODE_SIGN_STYLE: Automatic
CODE_SIGN_IDENTITY: "-"
DEVELOPMENT_TEAM: ""
```

需要改成：

```yaml
CODE_SIGN_STYLE: Manual
CODE_SIGN_IDENTITY: "Developer ID Application"
DEVELOPMENT_TEAM: "HGJDNP72M7"
```

理由：
- `Manual` 而不是 `Automatic`——脚本环境里 Automatic 容易让 Xcode 去尝试 fetch 描述文件失败，Manual 更确定
- `CODE_SIGN_IDENTITY` 写前缀 `"Developer ID Application"` 即可，Xcode 会自动匹配你 keychain 里那个证书
- `DEVELOPMENT_TEAM` 填上 Team ID

改完后跑 `xcodegen generate` 重新生成 `.xcodeproj`。

⚠️ **Hardened Runtime 已经开启**（`ENABLE_HARDENED_RUNTIME: YES`），公证要求这个，无需变动。

---

## Step 6：端到端验证（可选但强烈建议）

走一遍完整链路确认环境真的能跑通。这一步成功，B1 路径就 100% 可用。

```bash
cd /Users/quying/work/gitlab/nusto

# 1. 重新生成 xcodeproj（前提是改过 project.yml）
xcodegen generate

# 2. Archive
NUSTO_SERVER_BASE_URL=https://api.example.test \
xcodebuild -scheme nusto \
  -configuration Release \
  -archivePath /tmp/nusto-test.xcarchive \
  archive

# 3. Export 一份 Developer ID 分发的 .app
cat > /tmp/ExportOptions.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>HGJDNP72M7</string>
  <key>signingStyle</key><string>manual</string>
</dict>
</plist>
EOF

xcodebuild -exportArchive \
  -archivePath /tmp/nusto-test.xcarchive \
  -exportOptionsPlist /tmp/ExportOptions.plist \
  -exportPath /tmp/nusto-export

# 4. 打 zip 给公证
ditto -c -k --keepParent /tmp/nusto-export/Nusto.app /tmp/nusto-test.zip

# 5. 提交公证（会阻塞直到完成，正常 1–10 分钟）
xcrun notarytool submit /tmp/nusto-test.zip \
  --keychain-profile "nusto-notary" \
  --wait

# 6. 把公证票据贴回 .app
xcrun stapler staple /tmp/nusto-export/Nusto.app

# 7. 验证票据
xcrun stapler validate /tmp/nusto-export/Nusto.app
spctl --assess --type execute -vv /tmp/nusto-export/Nusto.app
```

期望最终输出：
- `stapler validate` 输出 `The validate action worked!`
- `spctl --assess` 输出 `accepted` + `source=Notarized Developer ID`

如果 6 步全过 = B1 环境就绪。

---

## 常见报错速查

| 报错 | 原因 | 处理 |
|---|---|---|
| `errSecInternalComponent` (codesign) | login keychain 锁了 | `security unlock-keychain ~/Library/Keychains/login.keychain-db` |
| `No signing certificate "Developer ID Application" found` | 证书没装在 login keychain，或私钥丢了 | 回 Step 2 检查 |
| `notarytool: Unable to authenticate` | Key ID/Issuer ID 抄错或 .p8 路径错 | 重跑 Step 4 |
| `The signature of the binary is invalid` (notarization) | adhoc 签名 / Hardened Runtime 没开 / 嵌套 framework 没签 | 检查 Step 5 配置；GhosttyKit 需要重新签 |
| `The executable does not have the hardened runtime enabled` | `ENABLE_HARDENED_RUNTIME` 没开 | 已经开了，不应出现，出现就 grep 项目设置 |
| Notarization stuck > 30min | Apple 那边卡了 | `xcrun notarytool log <submission-id> --keychain-profile nusto-notary` 看详情 |

---

## 完成确认

跑完 Step 1–4 后回我"前置已完成"，我就开始写正式的发版 skill 设计文档（spec），里面会包含：
- 版本号管理（project.yml 加字段 + 自动 +1）
- archive → notarize → export 全脚本（用你刚配置好的 nusto-notary profile）
- zip / dmg 打包 + sha256
- toolbox 上传 + 服务端发布
- tag 时机、回滚

如果中间任何一步卡住，把报错原文贴给我即可。
