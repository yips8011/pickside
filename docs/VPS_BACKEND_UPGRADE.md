# 站队 App — 升级 VPS 上已部署的后端（基于 GitHub 最新版 `yips8011/pickside`）

> **结论先行：涉及后端，VPS 后端必须升级；同时数据库要补齐，但不需要重建、不需要导数据、不需要停机迁移。**
>
> 你原来的数据库已经部署在 VPS 上并有真实数据，所以本次采用「幂等增量 SQL + 原地替换后端代码」的方案。
>
> 发布顺序不可颠倒：**备份 → 数据库增量 → 部署新后端并重启 → 冒烟 → 前端 APK → 后台更新配置灰度**。

---

## 0. 为什么 VPS 必须动：本次改动归属

| 层 | 本次改了什么 | VPS 上要不要动 |
|---|---|---|
| **后端** | 5 个文件（`content.service.ts`、`admin/dto.ts`、`admin/admin.service.ts`、`polls/polls.service.ts`、`test/app.e2e-spec.ts`） | **要：重新部署后端并重启** |
| **数据库** | `schema.prisma` 有 24 个 model，但仓库 migrations 只建了 19 张表 | **要：执行一次幂等增量 SQL** |
| **前端** | `mobile_app/lib/main.dart` + 构建脚本 + 图标/清单 | 不需要在 VPS 上操作，但要重新编译 APK 分发 |
| **配置** | `/admin/update-config` 的更新策略 | 升级完成后在管理后台开启（默认关闭） |

### 后端 5 个文件具体修了什么

| 文件 | 修复 | 不升级会怎样 |
|---|---|---|
| `src/content/content.service.ts` | `platform` 白名单、`build` NaN/负数防御；新增 `canUpdate`；**服务端兜底**：库里即使有 `forceUpdate=true` + 空 `updateUrl` 的脏数据，也绝不返回 `forceUpdate:true` | 强制更新死锁风险仍存在；`/content/update` 不返回 `canUpdate` |
| `src/admin/dto.ts` | `UpsertUpdateConfigDto` 增加 `@Matches`（版本 `x.y.z`、平台名）、`@Min(1)`、`@MaxLength` | 后台可写入非法版本号/超长文本 |
| `src/admin/admin.service.ts` | `saveUpdateConfig()` 拒绝 `forceUpdate=true` + 无效 URL、拒绝 `minBuild > latestBuild`、拒绝非正数 build；删除 `announcements()` 中 `return` 后的不可达代码 | 后台能把用户锁死在更新弹窗里 |
| `src/polls/polls.service.ts` | 重复投票前置查重 + 捕获 Prisma `P2002`，返回 **409** 而不是 500 | 并发重复投票报 500 |
| `test/app.e2e-spec.ts` | 补全局 `ValidationPipe` / `ApiResponseInterceptor` / `HttpExceptionFilter`，断言改为 health 响应 | `npm test -- e2e` 必然失败 |

> **注意**：最新版的 `src/uploads/uploads.controller.ts` **没有改动**。它已经自带更完整的实现：`BLOB_READ_WRITE_TOKEN` 存在时走 Vercel Blob，否则写本地磁盘；并且已有 magic bytes 图片校验、文件名清洗、`GET /uploads/images/:file` 安全读取。旧本地备份里那套 `sendFile(file, {root})` 补丁**不适用于新版，不要套用**。

---

## 1. 前置体检（VPS 上执行，全部只读）

```bash
# 1.1 记录当前部署状态，回滚时要用到
cd /opt/zhandui/backend 2>/dev/null || cd <你的后端目录>
pwd
node -v                       # NestJS 11 需要 Node >= 20
npm -v
git rev-parse HEAD 2>/dev/null || echo "非 git 部署，记录当前目录快照"
pm2 list 2>/dev/null || systemctl status zhandui-api --no-pager 2>/dev/null

# 1.2 关键环境变量（不要打印到日志/聊天里，确认「存在」即可）
for k in DATABASE_URL JWT_ACCESS_SECRET JWT_REFRESH_SECRET PORT; do
  if [ -n "${!k}" ]; then echo "$k = SET"; else echo "$k = MISSING (检查 .env / systemd / pm2 环境)"; fi
done
echo "BLOB_READ_WRITE_TOKEN = $([ -n "$BLOB_READ_WRITE_TOKEN" ] && echo SET || echo UNSET→走本地磁盘)"

# 1.3 端口与进程
ss -lntp | grep 3000 || true
curl -s -o /dev/null -w "health_http=%{http_code}\n" http://127.0.0.1:3000/

# 1.4 磁盘：数据库/uploads 的剩余空间
df -h /opt /var/lib/postgresql 2>/dev/null
du -sh backend/uploads 2>/dev/null || true
```

### 数据库现状体检

```bash
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 <<'SQL'
SELECT version();
SELECT count(*) AS public_tables FROM pg_tables WHERE schemaname='public';
SELECT tablename FROM pg_tables
WHERE schemaname='public'
  AND tablename IN ('Topic','TopicFollow','PollDraft','AppUpdateConfig','AppFeedback')
ORDER BY 1;                      -- 应返回 5 行；少于 5 行说明需要执行第 3 节增量 SQL
SELECT to_regclass('public."_prisma_migrations"') AS has_history_table;
SQL
```

---

## 2. 备份（强制，未验证备份不要继续）

```bash
BK=/root/zhandui-backup/$(date +%F-%H%M)
mkdir -p "$BK"
echo "$BK" | tee /root/zhandui-backup/LAST

# 2.1 数据库（自定义格式 + 纯 schema，双份）
pg_dump -Fc --no-owner --no-acl "$DATABASE_URL" > "$BK/before_upgrade.dump"
pg_dump --schema-only "$DATABASE_URL"           > "$BK/schema_before.sql"
pg_restore --list "$BK/before_upgrade.dump" | head -20   # 验证备份可读

# 2.2 代码与配置（.env 含密钥，注意权限）
tar czf "$BK/backend_before.tgz" -C /opt/zhandui backend \
  --exclude=backend/node_modules --exclude=backend/dist
cp /opt/zhandui/backend/.env "$BK/env_before" 2>/dev/null || true
chmod 600 "$BK/env_before" 2>/dev/null || true

# 2.3 本地上传图片（VPS 未配置 Blob 时这是唯一副本）
if [ -d /opt/zhandui/backend/uploads ]; then
  tar czf "$BK/uploads_before.tgz" -C /opt/zhandui/backend uploads
fi
```

---

## 3. 数据库：执行幂等增量 SQL

完整原理、差异清单、验证 SQL、Prisma baseline 见 [`VPS_INCREMENTAL_DEPLOY.md`](./VPS_INCREMENTAL_DEPLOY.md)。这里给最短可执行路径。

```bash
# 把 SQL 传到 VPS（在你自己的电脑上执行）
scp pickside/backend/prisma/vps_incremental_migration.sql \
    user@your-vps:/opt/zhandui/vps_incremental_migration.sql

# VPS 上执行；单事务，任一步失败整体回滚；全部 IF NOT EXISTS，可重复执行
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 \
  -f /opt/zhandui/vps_incremental_migration.sql
```

执行后必须看到 5 张新表、8 个新列、5 个新外键，以及一行 `enabled=false` 的 `AppUpdateConfig`。

> **绝对不要**对生产库执行 `prisma db push` / `prisma migrate dev`：前者可能 DROP COLUMN 造成数据丢失，后者可能提示 reset。
> `prisma migrate deploy` 也补不出这 5 张表（仓库 migrations 里没有），必须靠这份增量 SQL。

---

## 4. 部署新后端代码

### 4.1 获取代码

二选一：

```bash
# 方式 A：git 部署（推荐，回滚最快）
cd /opt/zhandui
git fetch origin
git rev-parse HEAD            # 记下旧 commit，回滚用
git pull --ff-only

# 方式 B：打包上传（VPS 上没有 git 仓库时）
# 本地：
tar czf pickside-deploy.tgz -C pickside backend \
  --exclude=backend/node_modules --exclude=backend/dist
scp pickside-deploy.tgz user@your-vps:/opt/zhandui/
# VPS 上（先备份，见第 2 节）：
cd /opt/zhandui && tar xzf pickside-deploy.tgz
```

### 4.2 保留 `.env` 与 `uploads`

**新代码不能覆盖 `.env`**。最新版仓库**没有 `.env.example`**，请按下面清单人工核对（本次已补了一份模板到 `backend/.env.example` 供参考）：

| 变量 | 必填 | 说明 |
|---|---|---|
| `DATABASE_URL` | ✅ | PostgreSQL 连接串，与备份/体检用的是同一个 |
| `JWT_ACCESS_SECRET` | ✅ | 生产强随机值，**不要重新生成**，否则所有已登录用户被踢下线 |
| `JWT_REFRESH_SECRET` | ✅ | 同上，**必须保持原值** |
| `PORT` | | 默认 `3000`，与 Nginx `proxy_pass` 一致 |
| `CORS_ORIGIN` | | 仅浏览器端需要；原生 App 不带 Origin，可不管 |
| `SEED_PASSWORD` | | 仅 seed 时用 |
| `SLOW_REQUEST_MS` | | 慢请求日志阈值，默认 800 |
| `BLOB_READ_WRITE_TOKEN` | | **VPS 上请保持未设置**，这样图片走本地磁盘；一旦设置会改走 Vercel Blob |

```bash
# 确认 .env 还在、且密钥没被覆盖
grep -c 'JWT_ACCESS_SECRET' /opt/zhandui/backend/.env
# 确认图片目录还在
ls -ld /opt/zhandui/backend/uploads/images 2>/dev/null || echo "无本地图片目录（可能用了 Blob）"
```

> JWT 密钥一旦变化，所有用户现存的 access/refresh token 会全部失效；升级时**务必沿用旧值**。

### 4.3 安装依赖与构建

```bash
cd /opt/zhandui/backend
export DATABASE_URL="$DATABASE_URL"     # 确保 prisma generate 可用

npm ci --omit=dev 2>/dev/null || npm ci   # 若构建需要 devDependency 则不加 --omit=dev
# 注意：package.json 的 postinstall 会自动执行 `prisma generate && nest build`

npx prisma generate
npm run build
npm test -- --runInBand                 # 单元测试
# 可选：npm run test:e2e               # 需要能连到数据库
```

构建产物入口为 `dist/src/main.js`（`npm run start:prod` = `node dist/src/main`）。

### 4.4 重启服务（按你实际使用的方式选一个）

```bash
# pm2
pm2 restart zhandui-api
pm2 logs zhandui-api --lines 50

# systemd
systemctl restart zhandui-api
journalctl -u zhandui-api -n 50 --no-pager

# 直接 node（不推荐生产）
# pkill -f 'node dist/src/main'; nohup node dist/src/main > /var/log/zhandui.log 2>&1 &
```

> 若用 Docker Compose 只起了数据库（`docker compose up -d`），后端仍在宿主机跑，按上面的 pm2/systemd 重启即可。

---

## 5. 冒烟验证

把 `<API>` 换成你的线上域名，例如 `https://3000-agre53rsiolqpyccgpldpfls7q.instabox.tech`。

```bash
API=https://3000-agre53rsiolqpyccgpldpfls7q.instabox.tech

# 5.1 健康检查：期望 success=true, data.status=ok
curl -s "$API/" | head -c 300; echo

# 5.2 更新接口：期望 hasUpdate=false, forceUpdate=false, canUpdate=false
curl -s "$API/content/update?platform=android&build=4023" | head -c 400; echo

# 5.3 公告与广告（前端启动会拉这两个接口）
curl -s -o /dev/null -w "ads=%{http_code}\n" "$API/content/ads"
curl -s -o /dev/null -w "announcements=%{http_code}\n" "$API/content/announcements"

# 5.4 本地直连（绕过 Nginx，确认进程本身正常）
curl -s -o /dev/null -w "local_health=%{http_code}\n" http://127.0.0.1:3000/
```

**必须再手工走一遍业务闭环**（用新 APK 或现有客户端）：

- [ ] 登录 → 退出 → 重新登录（验证 `/auth/refresh` 自动续期不会把人踢下线）
- [ ] 发布投票 → 参与投票 → **对同一投票再点一次**（期望明确提示「已投票」/409，不是 500）
- [ ] 上传一张图片 → 能正常显示（VPS 走 `backend/uploads/images/`）
- [ ] 管理后台编辑广告 / 公告 → 保存后杀掉 App 重开，内容以服务端为准
- [ ] 管理后台保存更新配置：`forceUpdate=true` + 空 `updateUrl` → **接口应拒绝（400）**
- [ ] 设置页「检查更新」→ 有明确的「已是最新版本 / 检查失败」提示

---

## 6. 开启更新配置（灰度，最后一步）

更新提示默认关闭，需要在管理后台 `POST /admin/update-config` 显式开启：

```json
{
  "platform": "android",
  "latestVersion": "1.0.0",
  "latestBuild": 4023,
  "minBuild": 1,
  "forceUpdate": false,
  "enabled": true,
  "title": "发现新版本",
  "releaseNotes": "修复更新提示与登录续期问题",
  "updateUrl": "https://<你的APK下载地址>/zhandui-release.apk"
}
```

灰度顺序：先 `enabled=true` + `forceUpdate=false` → 观察 24 小时 → 再考虑 `forceUpdate=true`。

> 双重保险：后端会拒绝 `forceUpdate=true` + 空/非法 `updateUrl`；前端即使收到强制标记，没有有效 URL 也会降级为可关闭弹窗。**不要手工往数据库里写 `forceUpdate=true` 而不填 URL。**

---

## 7. 回滚

| 情况 | 止血动作 | 数据库要不要动 |
|---|---|---|
| 更新弹窗误触发 / 配置填错 | 管理后台把 `enabled=false` 保存，所有客户端立即不再弹窗，**无需发版** | 不用 |
| 新后端启动失败 / 接口 500 | 回退代码到旧 commit 或解压 `backend_before.tgz`，`npm ci && npm run build` 后重启 | **不用**（增量 SQL 只加不删，旧代码不查询新表也不会报错） |
| 新 APK 有问题 | 无法强制降级用户；用更新配置引导安装修复包，所以不要轻易开 `forceUpdate` | 不用 |
| 数据库结构必须回滚 | `pg_restore --clean --if-exists -d "$DATABASE_URL" "$BK/before_upgrade.dump"`，**仅在尚无新数据写入时** | 谨慎，最后手段 |

关键设计：增量 SQL **只新增表/列/索引/外键，不 DROP、不改写已有数据**，因此对旧版后端完全兼容。绝大多数情况只需回滚应用，不需要回滚数据库。

---

## 8. 故障排查

| 现象 | 排查方向 |
|---|---|
| `npm ci` 后构建报 `has no exported member 'UserRole'` | `prisma generate` 没跑或顺序不对；显式执行 `npx prisma generate && npm run build` |
| 启动即报 `DATABASE_URL` / Prisma 连接错误 | `.env` 未被加载或路径不对；`ConfigModule.forRoot({isGlobal:true})` 只自动读 `backend/.env`。systemd/pm2 需设置 `WorkingDirectory=/opt/zhandui/backend` 或在 Environment 里显式注入 |
| 登录频繁掉线 | `JWT_ACCESS_SECRET` / `JWT_REFRESH_SECRET` 被改了，恢复第 2 节备份的旧值 |
| 图片 404 | 检查 `backend/uploads/images/` 是否存在且可写；确认没有误设 `BLOB_READ_WRITE_TOKEN`；Nginx 需放行 `/uploads/` |
| `/content/update` 返回 500 | `AppUpdateConfig` 表不存在 → 第 3 节增量 SQL 没执行成功 |
| `/content/update` 一直 `hasUpdate:false` | 后台配置 `enabled=false` 或 `latestBuild <= 4023`，这是**预期行为**，按第 6 节开启 |
| `/search` 返回 401 | 线上部署代码可能与仓库快照不同步，按 VPS 上实际代码复核 SearchController；与本次修复无关 |
| `npm test` 失败 | 确认 `test/app.e2e-spec.ts` 已更新；e2e 需要数据库可连 |

---

## 9. 以后如何发版

1. 改 `mobile_app/pubspec.yaml` 的 `version: x.y.z+<build>`，同步改 `scripts/build_android_release.ps1` 顶部 `$versionName` / `$buildNumber`（两者必须一致，否则 `/content/update` 的 build 判断会错）。
2. 运行 `scripts/build_android_release.ps1`，产物 `outputs/zhandui-release.apk`，上传到可公开下载的 https 地址。
3. 管理后台 `/admin/update-config` 填 `latestVersion` / `latestBuild` / `updateUrl` / `minBuild`。
4. 后端有改动时：`git pull` → `npm ci && npx prisma generate && npm run build` → 重启。
5. 数据库有 schema 变更时：本地 `npx prisma migrate dev --name add_xxx` 生成 migration 并提交；VPS 上（完成 baseline 之后）`npx prisma migrate deploy`。**不要再用 `prisma db push`。**
6. 前端地址用编译期 `--dart-define=API_BASE_URL=...` 注入；后端域名或 http→https 变更后必须重新打包 APK。

---

## 附：本次交付物与本机验证结果

| 交付物 | 路径 |
|---|---|
| VPS 幂等增量 SQL | `backend/prisma/vps_incremental_migration.sql` |
| 数据库增量原理 / baseline / 发布回滚 | `docs/VPS_INCREMENTAL_DEPLOY.md` |
| 本文档（VPS 后端升级 SOP） | `docs/VPS_BACKEND_UPGRADE.md` |
| 前端主文件（已修复） | `mobile_app/lib/main.dart` |
| 后端 5 个文件（已修复） | `backend/src/content/`、`backend/src/admin/`、`backend/src/polls/`、`backend/test/` |
| 构建脚本 | `scripts/build_android_release.ps1` / `build_android_debug.ps1` |
| 新图标 + adaptive icon | `mobile_app/android/app/src/main/res/`、`mobile_app/ios/Runner/Assets.xcassets/AppIcon.appiconset/` |

本机验证：

```
flutter analyze              -> No issues found! (0)
npm run build                -> BUILD_EXIT=0
npx prisma generate          -> OK (v6.19.3)
schema.prisma / 7 migrations -> 与已验证基线逐字一致
release APK                  -> 见 outputs/zhandui-release.apk
```
