# 相对 GitHub 最新版（HEAD `220a8da`）的变更标注与提交指南

> **基线**：`220a8da` · 2026-10-27 · `Add files via upload`（`yips8011/pickside`）
> 本文用于回答「哪些是我这次更新的、哪些是最新版原本就有的」，并给出可安全提交到 GitHub 的精确清单。
> **本文件自身属于【A 新增】，可一并提交。**

---

## 0. 一眼看懂

| 标记 | 含义 | 文件数 | 是否提交 |
|---|---|---|---|
| **【M】** | 相对最新版原本内容**被修改**的功能文件 | 31 | ✅ 提交 |
| **【A】** | 相对最新版**新增**的文件（含本文） | 10 | ✅ 提交 |
| **【X】** | 工具生成的**构建产物 / 本机配置** | ~10 个目录 | ❌ **绝不提交** |
| **【N】** | 工具自动改动、内容无实质变化的**噪音** | 4 | ⚠️ 建议回退 |
| **【U】** | **未改动**，保持最新版原样 | — | 无需处理 |

> 核心结论：**功能改动只涉及【M】+【A】，共 41 个文件**（31 个修改 + 10 个新增）。
> `git diff --name-only` 会列出 32 个文件，其中 `mobile_app/pubspec.lock` 属于【N】噪音；另 3 个 `GeneratedPluginRegistrant.*` 在 `git status` 里显示 `M` 但 `git diff` 为空。
> 【X】合计约 **1.6 GB**，且 `local.properties` 含本机绝对路径，一旦提交既污染仓库又泄露环境信息。

---

## 1. 【M】修改的文件（相对最新版原本内容）

### 1.1 后端（5 个）

| 文件 | 改动要点 | 根因 |
|---|---|---|
| `backend/src/content/content.service.ts` | `update()` 平台白名单、`build` NaN/负数防御；新增 `canUpdate`；**服务端兜底**：`forceUpdate` 必须 `canUpdate`；新增 `isHttpUrl()` | 强制更新死锁 + 脏数据风险 |
| `backend/src/admin/dto.ts` | `UpsertUpdateConfigDto` 加 `@Matches`（版本 `x.y.z`、平台名）、`@Min(1)`、`@MaxLength` | DTO 校验过弱 |
| `backend/src/admin/admin.service.ts` | `saveUpdateConfig()` 拒绝 `forceUpdate=true` + 无效 URL、`minBuild > latestBuild`、非正数 build；删除 `announcements()` 中 `return` 后的不可达代码 | 后台可写入会锁死用户的配置 |
| `backend/src/polls/polls.service.ts` | 重复投票前置查重 + 捕获 Prisma `P2002` → 返回 **409** | 并发重复投票报 500 |
| `backend/test/app.e2e-spec.ts` | 补全局 `ValidationPipe` / `ApiResponseInterceptor` / `HttpExceptionFilter`，断言改为 health 响应 | e2e 断言仍写 `Hello World!`，必然失败 |

### 1.2 前端（1 个主文件 + 静态分析配置 + 清单）

| 文件 | 改动要点 |
|---|---|
| `mobile_app/lib/main.dart` | 15 处精确替换：线上 HTTPS 地址、`appVersionName/appBuildNumber/appPlatform` 编译期常量、`ApiClient` 401 自动 refresh 续期、`showUpdateDialog()` 死锁修复（`parseUpdateUrl`）、`checkForUpdate({force})` 节流与去重、设置页「检查更新」、`syncContent/syncAds/syncAnnouncements`、广告/公告/更新配置真正落库、`aboutText()` 动态版本；另修 4 个 lint |
| `mobile_app/analysis_options.yaml` | 新增 `analyzer.exclude`，排除 6 个不参与编译的 `part of 'main.dart'` 孤儿副本 |
| `mobile_app/android/app/src/main/AndroidManifest.xml` | `android:usesCleartextTraffic` `true` → **`false`**（仅此一行） |

> 新增的 Dart 代码带有中文注释标记，例如 `// 服务端兜底`、`// 先查重：把重复投票从 500 变成明确的 409`、`/// [force] 用于「手动检查更新」…`，可据此在 `git diff` 中快速识别本次改动。

### 1.3 文档（3 个）

| 文件 | 改动要点 |
|---|---|
| `README.md` | 默认 `API_BASE_URL` 改为线上地址、构建脚本与版本注入说明、部署入口新增两篇文档、生产库禁用 `db push` 提示、本次修复摘要 |
| `docs/DEPLOYMENT.md` | 修正第 4 节：上传模块已是 **Blob/本地磁盘自动双实现**，不再需要手工替换代码 |
| `docs/CONFIGURATION.md` | 同上；补充「VPS 保持 `BLOB_READ_WRITE_TOKEN` 未设置」说明 |

### 1.4 图标资源（20 个二进制，像素级替换）

- Android：`mobile_app/android/app/src/main/res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`（5 个）
- iOS：`mobile_app/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-*.png`（15 个）

> 品牌蓝 `#2563EB` + 白色/浅蓝双阵营投票结果条设计；与 APK 内资源像素级一致。

### 逐行查看差异

```bash
git diff -- mobile_app/lib/main.dart
git diff -- backend/src/content/content.service.ts
git diff --stat
```

---

## 2. 【A】新增的文件（最新版原本没有）

| 文件 | 用途 |
|---|---|
| `backend/.env.example` | **最新版仓库缺失**的环境变量模板（占位符，无真实密钥） |
| `backend/prisma/vps_incremental_migration.sql` | VPS 已部署数据库的幂等增量 SQL（单事务、只加不删、可重复执行） |
| `docs/VPS_BACKEND_UPGRADE.md` | **升级 VPS 后端 SOP**：体检 / 备份 / 部署 / 重启 / 冒烟 / 灰度 / 回滚 / 排错 |
| `docs/VPS_INCREMENTAL_DEPLOY.md` | 数据库增量原理、baseline 正规化、发布顺序、回滚 |
| `docs/GIT_COMMIT_GUIDE.md` | 本文 |
| `mobile_app/android/app/src/main/res/drawable/ic_launcher_foreground.xml` | adaptive icon 前景 vector |
| `mobile_app/android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml` | adaptive icon 声明 |
| `mobile_app/android/app/src/main/res/values/ic_launcher_background.xml` | adaptive icon 背景色 `#2563EB` |
| `scripts/build_android_release.ps1` | release 构建脚本（统一注入 4 个 `--dart-define`） |
| `scripts/build_android_debug.ps1` | debug 构建脚本 |

---

## 3. 【X】不要提交：构建产物与本机配置

| 路径 | 体积 | 风险 |
|---|---|---|
| `backend/node_modules/` | 569 MB | 782 个 npm 包，完全不该入库 |
| `mobile_app/build/` | 924 MB | Gradle / Flutter 编译中间产物 |
| `mobile_app/.dart_tool/` | 112 MB | Dart 分析缓存 |
| `outputs/` | 26 MB | `zhandui-release.apk`，见第 7 节 |
| `mobile_app/android/.gradle/`、`mobile_app/android/.kotlin/` | 6 MB | Gradle 缓存 |
| `backend/dist/` | 1.1 MB | `nest build` 产物 |
| `mobile_app/.flutter-plugins-dependencies` | — | 插件解析缓存 |
| `mobile_app/ios/Flutter/ephemeral/` | — | Xcode/Flutter 生成物 |
| **`mobile_app/android/local.properties`** | — | **含本机绝对路径** `E:\CodexTools\android-sdk`、`E:\flutter`，泄露环境信息 |

> ⚠️ **绝对不要 `git add -A` / `git add .`**：仓库原本没有 `.gitignore`，这 1.6 GB 会被全部暂存。

---

## 4. 【N】噪音：工具自动改动，建议回退

| 文件 | 实际情况 | 建议 |
|---|---|---|
| `mobile_app/android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java` | `git diff` **为空**，仅换行符差异 | 回退 |
| `mobile_app/ios/Runner/GeneratedPluginRegistrant.h` | 同上 | 回退 |
| `mobile_app/ios/Runner/GeneratedPluginRegistrant.m` | 同上 | 回退 |
| `mobile_app/pubspec.lock` | `flutter pub get` 重新解析导致 516 行变化，非本次修复意图 | 建议回退（Flutter app 若要锁版本可保留，但需自行确认） |

```bash
# 可选：回退这 4 个噪音文件（会丢弃它们的改动，不影响已构建的 APK）
git checkout -- \
  mobile_app/android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java \
  mobile_app/ios/Runner/GeneratedPluginRegistrant.h \
  mobile_app/ios/Runner/GeneratedPluginRegistrant.m \
  mobile_app/pubspec.lock
```

---

## 5. 建议补一份 `.gitignore`（仓库原本没有）

创建仓库根目录 `.gitignore`：

```gitignore
# Flutter / Dart
**/.dart_tool/
**/.flutter-plugins
**/.flutter-plugins-dependencies
**/build/
**/.gradle/
**/.kotlin/
**/ios/Flutter/ephemeral/
**/ios/Flutter/Generated.xcconfig
**/android/local.properties
**/android/app/.cxx/

# Node / NestJS
node_modules/
dist/
coverage/
*.log

# 环境变量（保留模板）
.env
.env.*
!.env.example

# 构建产物
outputs/
*.apk

# IDE
.idea/
.vscode/
*.iml
```

补完后 `git status --short` 里的【X】会全部消失，之后用 `git add -A` 才安全。

---

## 6. 精确提交命令（不代你执行）

**方案 A（推荐，不依赖 `.gitignore`）**：

```bash
cd E:/workbuddy/2026-12-07-14-27-30/pickside

git add README.md \
  backend/src backend/test \
  backend/.env.example backend/prisma/vps_incremental_migration.sql \
  docs/CONFIGURATION.md docs/DEPLOYMENT.md \
  docs/VPS_BACKEND_UPGRADE.md docs/VPS_INCREMENTAL_DEPLOY.md docs/GIT_COMMIT_GUIDE.md \
  mobile_app/lib/main.dart mobile_app/analysis_options.yaml \
  mobile_app/android/app/src/main/AndroidManifest.xml \
  mobile_app/android/app/src/main/res \
  mobile_app/ios/Runner/Assets.xcassets/AppIcon.appiconset \
  scripts/

# 复核：确认暂存区没有出现 node_modules / build / outputs / local.properties
git status --short

# 说明：复核时【X】类目录仍会显示 `??`、未回退的【N】文件仍显示 ` M`，
# 这是正常的 —— 只要它们没有出现在暂存区（第一列不是 A/M）即可安全提交。
# 若想让它们彻底消失，按第 5 节补 .gitignore、按第 4 节回退噪音。

git commit -m "fix: harden update flow, refresh tokens and VPS migration; refresh app icon

- Flutter: 401 refresh-token replay, force-update deadlock guard,
  throttled update checks, persisted ads/announcements, build-time constants
- Backend: update config validation, canUpdate fallback, duplicate vote 409, e2e fix
- Assets: new brand icon + adaptive icon, disable cleartext traffic
- Docs: VPS incremental SQL, backend upgrade SOP, commit guide"

git push origin main
```

**方案 B**：先按第 5 节创建 `.gitignore`、按第 4 节回退噪音，再 `git add -A`。

> 提交前请确认 `git status --short` 中**没有** `backend/node_modules/`、`mobile_app/build/`、`outputs/`、`local.properties`。

---

## 7. APK 不要提交进 git，走 GitHub Releases

`outputs/zhandui-release.apk`（26 MB）是二进制产物，**不要 commit 进仓库**。正确做法：

1. GitHub 仓库 → **Releases** → **Create a new release**，Tag 用 `v1.0.0+4023` 或 `v4023`。
2. 上传 `zhandui-release.apk` 作为 Release Asset。
3. 复制附件下载地址（形如 `https://github.com/<user>/<repo>/releases/download/v4023/zhandui-release.apk`）。
4. 在管理后台 `POST /admin/update-config` 把该地址填进 `updateUrl`，再 `enabled=true` 灰度。

> 后端现在会拒绝 `forceUpdate=true` + 空/非法 `updateUrl`；前端也有 `parseUpdateUrl` 降级，双重保险。

---

## 8. 【U】未改动，保持最新版原样

以下文件**完全保持 HEAD 内容**，不要误以为需要一起改：

- `backend/src/uploads/uploads.controller.ts` —— 最新版已自带 `memoryStorage` + `isImageMagic()` + `safeFile` 清洗 + `BLOB_READ_WRITE_TOKEN` 自动切换 Blob/本地磁盘，旧备份那套 `sendFile(file,{root})` 补丁**不适用，未套用**。
- `backend/prisma/schema.prisma` 与 7 个 `migrations/*/migration.sql` —— 规范化换行后与旧备份**逐字一致**（24 model / 19 张表），增量 SQL 因此可直接复用。
- `backend/src/main.ts`、`app.module.ts`、`auth/**`、`topics/**` 等其余后端源码。
- `mobile_app/pubspec.yaml`（`version: 1.0.0+4023` 未改）、`mobile_app/lib/models.dart`、`navigation.dart`、`screens.dart`、`services.dart`、`state.dart`、`widgets.dart` 6 个孤儿副本（**未删除**，只从 analyzer 排除）、其余 `lib/` 下独立库文件。
- `docs/API.md`、`docs/RELEASE_NOTES.md`、`docs/screenshots/`、`LICENSE`、`SECURITY.md`。
- `backend/package.json`、`package-lock.json`、`docker-compose.yml`、`vercel.json` 等配置。

> 旧本地备份里存在 `actor.username === 'admin'` 权限放行（`assignUserRole` / `approveEdit` / 匿名查看），那是旧本地版本特有的定制，**本次未移植**，以 GitHub HEAD 为准。

---

## 9. 验证结果（本次改动后已执行）

```
flutter analyze              -> No issues found! (0)
flutter test                 -> 1 passed
npm run build                -> exit 0
npm test                     -> 1 passed
npx prisma generate          -> OK (v6.19.3)
flutter build apk --release  -> 成功，outputs/zhandui-release.apk 26.0MB
```

APK 校验：`com.yips.zhandui` / versionCode 4023 / versionName 1.0.0 / minSdk 24 / targetSdk 36 / label「站队」；3 个 ABI 的 `libapp.so` 均含新域名与修复代码、不含 `10.0.2.2`；`usesCleartextTraffic=false` 生效；adaptive icon 与 5 个品牌图标均已编入。

**已知限制**：release 仍用 debug 签名（上架市场需正式 keystore）；线上 `/search` 401 与源码不一致需按 VPS 实际代码复核。
