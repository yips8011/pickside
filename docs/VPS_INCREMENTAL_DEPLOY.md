# 站队 App — VPS 已部署数据库「增量修改方法」与前后端发布方案（GitHub 最新版 pickside）

> 适用场景：旧版本数据库已经部署在 VPS 上，里面有真实用户数据，不能推倒重建。
> 目标：不丢数据、可回滚地把库补齐到当前 `schema.prisma`，并把本次修复的前后端一起发布。
> 结论先行：**这些问题需要改前端 + 改后端 + 补数据库，三处都已经改完/写好了。**
> 你在 VPS 上只需要执行一份幂等 SQL，不需要导数据、不需要重建库、不需要停机迁移。
> 配套：升级 VPS 后端代码请先读 [VPS_BACKEND_UPGRADE.md](./VPS_BACKEND_UPGRADE.md)。

---

## 0. 交付物清单

| 文件 | 作用 |
| --- | --- |
| `backend/prisma/vps_incremental_migration.sql` | VPS 上要执行的幂等增量 SQL（本次核心） |
| `docs/VPS_INCREMENTAL_DEPLOY.md` | 本文档：步骤、验证、baseline、发布、回滚 |
| `docs/VPS_BACKEND_UPGRADE.md` | **VPS 后端升级 SOP**（备份 / 部署 / 重启 / 冒烟 / 回滚） |
| `mobile_app/lib/main.dart` | 前端修复（已改） |
| `backend/src/**` 5 个文件 + `test/app.e2e-spec.ts` | 后端修复（已改） |
| `scripts/build_android_release.ps1` / `build_android_debug.ps1` | 构建时统一注入版本号（已改） |

---

## 1. 哪些问题改前端、哪些改后端、哪些改数据库

| # | 问题 | 改动位置 | 归属 |
| --- | --- | --- | --- |
| 1 | 强制更新弹窗在 `forceUpdate=true` 且 `updateUrl` 为空/非法时**永久锁死用户** | `main.dart` 的 `showUpdateDialog()` + `backend/src/content/content.service.ts` + `admin.service.ts` + `admin/dto.ts` | **前后端 + 配置**（三层保险） |
| 2 | 线上 `/content/update` 返回 `enabled:false`，更新提示完全不生效 | 后台 `/admin/update-config` 运营配置，不是代码 bug | 配置 |
| 3 | 公告/广告「前端硬编码 + 后台数据库」双源，后台改了不生效 | `main.dart` 新增 `syncContent/syncAds/syncAnnouncements/saveAnnouncement`，改造 `saveAd`、`showAdDialog`、`showAnnouncementDialog`、开关 | **前端为主**（后端 `/content/*`、`/admin/*` 接口本来就有） |
| 4 | 设置页没有「检查更新」入口 | `main.dart` 新增 Tile + `checkUpdateManually()` | 前端 |
| 5 | 每次进首页都请求更新接口，无节流/无并发去重 | `main.dart` 的 `checkForUpdate({force})` | 前端 |
| 6 | 版本号硬编码，改版本要改多处 | `main.dart` 的 `appVersionName/appBuildNumber/appPlatform` + 两个构建脚本 | 前端 |
| 7 | 401 后不自动续期，用户被踢登录 | `main.dart` 的 `ApiClient` 拦截器 + `AppState.onSessionExpired` | **前端**（后端 `/auth/refresh` 本来就有） |
| 8 | `schema.prisma` 有 24 个 model，migrations 只建了 19 张表 | `vps_incremental_migration.sql` | **数据库** |
| 9 | 重复投票撞唯一约束返回 500 | `backend/src/polls/polls.service.ts` | 后端 |
| 10 | `GET /uploads/images/:file` 路径穿越、扩展名未白名单 | **最新版 `uploads.controller.ts` 已自带防护**（magic bytes + 文件名清洗 + Blob/磁盘双实现），本次不再改动 | 无需改动 |
| 11 | `UpsertUpdateConfigDto` 无 URL/范围/长度校验 | `backend/src/admin/dto.ts` | 后端 |
| 12 | `admin.service.ts` 的 `announcements()` 中 `return` 后有不可达重复代码 | `backend/src/admin/admin.service.ts` | 后端 |
| 13 | e2e 断言仍写 `Hello World!`，必然失败 | `backend/test/app.e2e-spec.ts` | 后端 |
| 14 | `platform` 硬编码 `android` 散落各处 | `main.dart` 的 `appPlatform` 常量 | 前端 |

---

## 2. 为什么必须走「增量」，不能直接 migrate / db push

- `prisma migrate deploy`：只会执行 `prisma/migrations/` 里已有的 7 个 migration，补不出后面新增的 5 张表和 8 个列。跑完还是缺。
- `prisma db push`：会按 `schema.prisma` 强行对齐生产库，**可能产生 DROP COLUMN / 数据丢失**，生产环境禁用。
- `prisma migrate dev`：开发命令，可能提示 reset，生产禁用。
- 本次方案：用 Prisma 官方 `migrate diff` 生成权威 DDL，与现有 migrations 取差集，写成**只做补齐**的幂等 SQL。

差异（已用脚本精确比对，并由 `prisma migrate diff --from-empty` 校验类型/默认值/索引名/外键名）：

```
缺表 5：Topic, TopicFollow, PollDraft, AppUpdateConfig, AppFeedback
缺列 8：User.isMuted / mutedUntil / mutedReason / reputation
        Poll.shareCode / topicId / reviewReason
        UserSetting.blockedKeywords
缺索引 10：Poll_shareCode_key, Topic_name_key, Topic_slug_key,
           Topic_heat_pollCount_idx, TopicFollow_topicId_idx,
           TopicFollow_userId_topicId_key, PollDraft_userId_updatedAt_idx,
           AppUpdateConfig_platform_key,
           AppFeedback_userId_createdAt_idx, AppFeedback_category_createdAt_idx
缺外键 5：Poll_topicId_fkey, TopicFollow_userId_fkey,
          TopicFollow_topicId_fkey, PollDraft_userId_fkey, AppFeedback_userId_fkey
```

新增表都不引用枚举类型，所以不需要新建任何 `CREATE TYPE`。

---

## 3. 本次已经落地的代码改动（无需你再动手）

### 前端 `mobile_app/lib/main.dart`

- `ApiClient`：401 时自动调用 `/auth/refresh` 续期并重放原请求；并发刷新合并为一个 Future；刷新失败清 token 并回调 `onSessionExpired`。
- `AppState`：构造函数绑定 `onSessionExpired`，用 microtask 把 `isLoggedIn` 置 false，GoRouter 自动跳 `/login`。
- `showUpdateDialog()`：**核心死锁修复**。只有「服务端要求强制」且「`updateUrl` 是带 host 的 http/https」才真正强制；否则降级为可关闭弹窗。`launchUrl` 包 try-catch，打不开时自动解除强制并允许关闭。
- `checkForUpdate({force})`：10 分钟节流 + 并发请求去重；失败不写时间戳，下次可立即重试。管理后台保存配置后和手动检查都用 `force:true`。
- 设置页新增「检查更新」，有「已是最新版本 / 检查失败」明确反馈。
- `syncContent()`：启动时并发拉取 `/content/ads`、`/content/announcements`，覆盖本地硬编码；失败保留兜底数据，4 秒超时不拖慢启动。
- 广告/公告后台编辑真正调用 `/admin/ads`、`/admin/announcements` 落库；广告开关也落库。
- 版本号/平台改为编译期常量 `APP_VERSION_NAME` / `APP_BUILD_NUMBER` / `APP_PLATFORM`。

### 后端 `backend/src/`

- `content.service.ts`：`update()` 对 `platform` 白名单化、对 `build` 做 NaN/负数防御；返回 `canUpdate`；**服务端兜底**——即使库里存在 `forceUpdate=true` + 空 `updateUrl` 的脏数据，也绝不返回 `forceUpdate:true`。
- `admin/dto.ts`：`UpsertUpdateConfigDto` 加 `@Matches`（版本格式、平台名）、`@Min(1)`、`@MaxLength`。
- `admin/admin.service.ts`：`saveUpdateConfig()` 拒绝 `forceUpdate=true` + 无效 URL、拒绝 `minBuild > latestBuild`、拒绝非正数 build；清理 `announcements()` 不可达代码。
- `polls.service.ts`：重复投票前置查重 + `P2002` 捕获，统一返回 409 而不是 500。
- `uploads.controller.ts`：**本次未改动**。最新版已自带 `memoryStorage` + `isImageMagic()` 文件头校验 + `safeFile` 文件名清洗 + `BLOB_READ_WRITE_TOKEN` 自动切换 Blob/本地磁盘；旧备份那套 `sendFile(file, {root})` 补丁不适用于新版，未套用。
- `test/app.e2e-spec.ts`：补上全局拦截器/管道/过滤器，断言改为 `{success:true,data:{status:'ok'}}`。

### 验证结果（本机已跑）

```
flutter analyze  -> No issues found!（排除 6 个不参与编译的 `part of` 孤儿副本，并修掉 4 个 lint：3 个未使用变量 + 1 个废弃 API）
npm run build    -> BUILD_EXIT=0
npm test         -> 1 passed / 1 total
npx prisma generate -> OK
```

---

## 4. VPS 增量执行 SOP

### Step 0 准备

```bash
# 在 VPS 上确认连接串（与后端 .env 的 DATABASE_URL 一致）
echo "$DATABASE_URL"
psql "$DATABASE_URL" -c "select version();"

# 把 SQL 传到 VPS（本地执行）
scp backend/prisma/vps_incremental_migration.sql user@your-vps:/opt/zhandui/
```

### Step 1 备份（强制，没验证备份不要继续）

```bash
BK=~/zhandui-backup/$(date +%F-%H%M)
mkdir -p "$BK"

pg_dump -Fc --no-owner --no-acl "$DATABASE_URL" > "$BK/before_incremental.dump"
pg_dump --schema-only "$DATABASE_URL"          > "$BK/schema_before.sql"

# 验证备份可读
pg_restore --list "$BK/before_incremental.dump" | head -20
```

把 `$BK` 路径记下来，后面回滚要用。

### Step 2 前置体检（只读，先看清现状）

```sql
-- 2.1 现有表
SELECT tablename FROM pg_tables WHERE schemaname='public' ORDER BY 1;

-- 2.2 关键表的列（确认到底缺哪些列）
SELECT table_name, column_name, data_type
FROM information_schema.columns
WHERE table_schema='public'
  AND table_name IN ('User','Poll','UserSetting')
ORDER BY table_name, ordinal_position;

-- 2.3 是否已有 Prisma migration 历史（决定 Step 5 走哪个分支）
SELECT to_regclass('public."_prisma_migrations"') AS has_history_table;
-- 若不为 null：
SELECT migration_name, finished_at FROM "_prisma_migrations" ORDER BY finished_at;
```

### Step 3 执行增量 SQL

```bash
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f /opt/zhandui/vps_incremental_migration.sql
```

要点：

- 脚本包在 `BEGIN; ... COMMIT;` 里，任一步失败**整体回滚**，不会留下半套结构。
- 全部 `IF NOT EXISTS` / `DO` 块，**可重复执行**，中断后直接再跑一次即可。
- 不 DROP、不 TRUNCATE、不改写已有数据；本次只新增表/列/索引/外键。
- 末尾有事务内自检，缺表或缺列会 `RAISE EXCEPTION` 触发回滚。
- 建议在**低峰期**执行：脚本里的 `CREATE INDEX` 为事务内普通建索引（为了保证能整体回滚，没有用 `CONCURRENTLY`），若 `Poll` / `User` 数据量很大，建索引会短暂阻塞写入；`ADD COLUMN ... NOT NULL DEFAULT` 在 PostgreSQL 11+ 是元数据操作，不会重写表。

### Step 4 验证

```sql
-- 4.1 表数量（应 >= 24；若库里还有别的表，以「5 张新表都存在」为准）
SELECT count(*) FROM pg_tables WHERE schemaname='public';

SELECT tablename FROM pg_tables
WHERE schemaname='public'
  AND tablename IN ('Topic','TopicFollow','PollDraft','AppUpdateConfig','AppFeedback')
ORDER BY 1;   -- 必须返回 5 行

-- 4.2 8 个新列
SELECT table_name, column_name FROM information_schema.columns
WHERE table_schema='public'
  AND ((table_name='User' AND column_name IN ('isMuted','mutedUntil','mutedReason','reputation'))
    OR (table_name='Poll' AND column_name IN ('shareCode','topicId','reviewReason'))
    OR (table_name='UserSetting' AND column_name='blockedKeywords'))
ORDER BY 1,2;   -- 必须返回 8 行

-- 4.3 5 个新外键
SELECT conname FROM pg_constraint
WHERE conname IN ('Poll_topicId_fkey','TopicFollow_userId_fkey',
                  'TopicFollow_topicId_fkey','PollDraft_userId_fkey',
                  'AppFeedback_userId_fkey')
ORDER BY 1;     -- 必须返回 5 行

-- 4.4 默认更新配置（应为关闭状态）
SELECT "platform","enabled","forceUpdate","updateUrl","latestBuild"
FROM "AppUpdateConfig";
```

应用层冒烟（后端部署完成后再跑）：

```bash
curl -s "https://<你的后台>/content/update?platform=android&build=4023"
curl -s "https://<你的后台>/content/ads"
curl -s "https://<你的后台>/content/announcements"
```

`/content/update` 预期：`hasUpdate:false, forceUpdate:false, canUpdate:false`（因为默认 `enabled=false`）。

### Step 5 Prisma migration 历史正规化（推荐，长期必须做）

补完库之后，Prisma 的 migration 历史仍然「不知道」这些表。以后再跑 `migrate deploy` 或新建 migration 会不一致。做一次 baseline 即可。

**本地**（开发机，提交到仓库）：

```bash
cd backend
mkdir -p prisma/migrations/20260616000000_vps_incremental
cp prisma/vps_incremental_migration.sql \
   prisma/migrations/20260616000000_vps_incremental/migration.sql
git add prisma/migrations/20260616000000_vps_incremental && git commit -m "baseline VPS incremental schema"
```

**VPS**（代码更新后，在 backend 目录）：

根据 Step 2.3 的结果分两种：

- **分支 A**：已有 `_prisma_migrations` 且已有 7 条历史记录

```bash
npx prisma migrate resolve --applied 20260616000000_vps_incremental
npx prisma migrate status      # 期望：Database schema is up to date!
```

- **分支 B**：没有 `_prisma_migrations`（当初用 `db push` 建的库）

```bash
for m in 20260612075946_init \
         20260612094517_admin_uploads_roles \
         20260613000000_user_blocks_settings \
         20260613002000_comment_reactions \
         20260613093000_poll_edit_requests \
         20260613102000_announcements \
         20260613112000_poll_dislikes; do
  npx prisma migrate resolve --applied "$m"
done
npx prisma migrate resolve --applied 20260616000000_vps_incremental
npx prisma migrate status
```

`migrate resolve --applied` **只写历史记录、不会执行 SQL**，所以不会重复建表。目录名必须与本地 `prisma/migrations/` 下的名字完全一致。

### Step 6 发布顺序（不可颠倒）

1. **数据库**：执行 Step 3 增量 SQL（旧版后端不依赖新表，可在线执行）。
2. **后端**：部署新代码，`npm ci && npx prisma generate && npm run build`，重启服务。
3. **冒烟**：Step 4 的三个 curl；再测一次登录、投票、上传图片、管理后台保存更新配置。
4. **前端**：构建 release APK（见第 6 节），先小范围分发。
5. **配置**：管理后台 `/admin/update-config` 分三步开启（见第 7 节）。
6. **灰度**：观察 24 小时，看反馈、崩溃、更新弹窗表现，再全量。

---

## 5. 回滚方案

| 情况 | 止血动作 | 耗时 |
| --- | --- | --- |
| 更新弹窗误触发 / 配置填错 | `/admin/update-config` 把 `enabled=false` 保存，**所有客户端立即不再弹窗**，无需发版 | 秒级 |
| 后端新代码有问题 | 回退到上一个镜像/commit，重启；DB 不需要动 | 分钟级 |
| 前端 APK 有问题 | 无法强制降级用户；用更新配置引导安装修复包。所以**不要轻易开 `forceUpdate`** | 依赖发版 |
| 数据库要回滚 | `pg_restore --clean --if-exists -d "$DATABASE_URL" "$BK/before_incremental.dump"`，**仅在尚无新数据写入时**；否则只回滚应用 | 谨慎 |

关键设计：本次增量 SQL **只加不删**，新增表/列对旧版后端完全兼容（旧代码不查询它们也不会报错）。因此绝大多数情况下数据库**不需要回滚**，只要回滚应用即可，这是最安全的部分。

---

## 6. 以后如何发布新版本

### 版本号必须两处一致

- `mobile_app/pubspec.yaml` 的 `version: 1.0.0+4023` 决定 APK 的 `versionName` / `versionCode`。
- `--dart-define=APP_BUILD_NUMBER=4023` 决定 App 上报给 `/content/update` 的 build。

两者不一致会导致更新判断错误。现在两个构建脚本已统一注入，发版**只改脚本顶部三个变量 + pubspec.yaml**：

```powershell
$versionName = "1.0.1"
$buildNumber = "4024"     # 同时把 pubspec.yaml 改成 version: 1.0.1+4024
```

### 发版流程

1. 改 `pubspec.yaml` 与 `scripts/build_android_release.ps1` 顶部版本变量。
2. 运行 `scripts/build_android_release.ps1`，产物 `outputs/zhandui-release.apk`。
3. 把 APK 上传到一个**可公开下载的 https 地址**（对象存储 / VPS 静态目录 / 应用市场）。
4. 管理后台 `/admin/update-config` 填：`latestVersion` = `1.0.1`，`latestBuild` = `4024`，`updateUrl` = 上面的 https 地址，`minBuild` 按需。
5. 先 `enabled=true` + `forceUpdate=false` 灰度；确认无异常后，再考虑 `forceUpdate=true`。
6. 后端会**拒绝** `forceUpdate=true` + 空/非法 `updateUrl`；前端即使收到强制标记，没有有效 URL 也会降级成可关闭弹窗。双重保险。

### 以后数据库有 schema 变更

```bash
# 本地
npx prisma migrate dev --name add_xxx        # 生成 migration.sql，提交到仓库

# VPS（完成 Step 5 baseline 之后，就可以正常用）
npx prisma migrate deploy
```

**不要再对生产库用 `prisma db push`。**

---

## 7. 更新配置字段填写规范（防止死锁复发）

| 字段 | 规则 | 校验方 |
| --- | --- | --- |
| `platform` | 小写字母开头的 `[a-z][a-z0-9_-]{1,31}`，默认 `android` | 后端 DTO + Service 白名单 |
| `latestVersion` | `x.y.z` 格式 | 后端 `@Matches` |
| `latestBuild` | 整数 >= 1，且必须随每次发版递增 | 后端 `@Min(1)` |
| `minBuild` | 整数 >= 1，且 <= `latestBuild` | 后端 Service |
| `enabled` | 总开关，默认 false | - |
| `forceUpdate` | 仅当 `updateUrl` 是合法 http(s) 时才允许 true | 后端 Service 强校验 |
| `updateUrl` | 完整 `https://...` 地址，最长 2048；留空表示不下发下载按钮 | 后端 + 前端 `parseUpdateUrl` |
| `title` / `releaseNotes` | 最长 120 / 2000 | 后端 `@MaxLength` |

前端的判断链：`hasUpdate = enabled && latestBuild > 当前build`；`forceUpdate = hasUpdate && (forceUpdate || minBuild > 当前build) && canUpdate`。三层里任何一层不满足，都不会把用户锁在弹窗里。

---

## 8. 遗留事项 / 注意

- **线上代码可能与仓库快照不同步**：之前实测线上 `/search?q=test` 返回 401，但源码里 `SearchController` 没有 guard。部署后请以 VPS 上实际代码为准再复核一次搜索接口。
- **旧本地备份的定制改动未移植**：旧备份里存在 `actor.username === 'admin'` 权限放行（`assignUserRole` / `approveEdit` / 匿名查看），那是旧本地版本特有的改动，不属于本次审查修复。本次严格以 GitHub 最新版 HEAD 为基准，只叠加审查确认的修复点；如确需该放行逻辑，请单独评估后再加。
- **没有引入代码热更新（Shorebird）**：当前阶段用「远程配置 + 公告/广告 + H5」就够；Dart 热更新对原生代码/资源/权限无效，且在国内安卓市场与 iOS 审核有动态代码加载合规风险。等日活和功能迭代频率上来再评估。
- `ContentService.ensureDefaultAds()` / `ensureDefaultAnnouncements()` 每次请求都会 upsert 默认行，存在写放大；后续可改成启动时 seed 一次。不影响本次上线。
- 本次增量 SQL 已预置一行 `enabled=false` 的 `AppUpdateConfig`，避免首次并发请求同时 upsert；不要手工把它改成 `enabled=true` 而不填 `updateUrl`。
