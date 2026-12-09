-- =============================================================================
-- 站队 App — VPS 已部署 PostgreSQL 数据库「增量」迁移脚本（幂等 / 可回滚）
--
-- 背景：VPS 上的库是按旧版本部署的。仓库 prisma/migrations 一共只有 19 张
--       CREATE TABLE，而 prisma/schema.prisma 已含 24 个 model；两者不一致。
-- 依据：本脚本里每个类型、默认值、索引名、外键名，都来自 Prisma 官方工具：
--         npx prisma migrate diff --from-empty \
--           --to-schema-datamodel prisma/schema.prisma --script
--       再与 prisma/migrations/*/migration.sql 逐项比对，取「差集」。
--
-- 适用：PostgreSQL 16 / schema = public / Prisma 6.19
-- 执行：psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f vps_incremental_migration.sql
--
-- 安全特性：
--   1) 全部 IF NOT EXISTS / DO 块，可重复执行，中断后可接着再跑；
--   2) 包在单个事务里，任一步失败整体回滚，不会留下「半套」结构；
--   3) 只做补齐：不 DROP、不 TRUNCATE、不改写任何已有业务数据；
--   4) 末尾带事务内自检，缺表/缺列直接 RAISE EXCEPTION 触发回滚。
--
-- 差集清单：
--   缺表 5：Topic / TopicFollow / PollDraft / AppUpdateConfig / AppFeedback
--   缺列 8：User(isMuted, mutedUntil, mutedReason, reputation)
--            Poll(shareCode, topicId, reviewReason)
--            UserSetting(blockedKeywords)
--   缺索引 10、缺外键 5（见下）
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. 补齐 5 张缺失的表
--    注意顺序：Topic 必须先于 Poll.topicId 外键建立。
--    createdAt/updatedAt 与 Prisma 保持一致：updatedAt 无 DB 默认值，由应用层写入。
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS "Topic" (
    "id" SERIAL NOT NULL,
    "name" TEXT NOT NULL,
    "slug" TEXT NOT NULL,
    "category" TEXT,
    "description" TEXT,
    "heat" INTEGER NOT NULL DEFAULT 0,
    "pollCount" INTEGER NOT NULL DEFAULT 0,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,
    CONSTRAINT "Topic_pkey" PRIMARY KEY ("id")
);

CREATE TABLE IF NOT EXISTS "TopicFollow" (
    "id" SERIAL NOT NULL,
    "userId" INTEGER NOT NULL,
    "topicId" INTEGER NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT "TopicFollow_pkey" PRIMARY KEY ("id")
);

CREATE TABLE IF NOT EXISTS "PollDraft" (
    "id" SERIAL NOT NULL,
    "userId" INTEGER NOT NULL,
    "title" TEXT NOT NULL,
    "description" TEXT,
    "options" TEXT[] DEFAULT ARRAY[]::TEXT[],
    "isAnonymous" BOOLEAN NOT NULL DEFAULT false,
    "allowAnonymousVote" BOOLEAN NOT NULL DEFAULT false,
    "allowAnonymousComment" BOOLEAN NOT NULL DEFAULT false,
    "endAt" TIMESTAMP(3),
    "topicName" TEXT,
    "templateKey" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,
    CONSTRAINT "PollDraft_pkey" PRIMARY KEY ("id")
);

CREATE TABLE IF NOT EXISTS "AppUpdateConfig" (
    "id" SERIAL NOT NULL,
    "platform" TEXT NOT NULL DEFAULT 'android',
    "latestVersion" TEXT NOT NULL DEFAULT '1.0.0',
    "latestBuild" INTEGER NOT NULL DEFAULT 1,
    "minBuild" INTEGER NOT NULL DEFAULT 1,
    "forceUpdate" BOOLEAN NOT NULL DEFAULT false,
    "enabled" BOOLEAN NOT NULL DEFAULT false,
    "title" TEXT NOT NULL DEFAULT '发现新版本',
    "releaseNotes" TEXT NOT NULL DEFAULT '',
    "updateUrl" TEXT NOT NULL DEFAULT '',
    "updatedAt" TIMESTAMP(3) NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT "AppUpdateConfig_pkey" PRIMARY KEY ("id")
);

CREATE TABLE IF NOT EXISTS "AppFeedback" (
    "id" SERIAL NOT NULL,
    "userId" INTEGER,
    "category" TEXT NOT NULL,
    "content" TEXT NOT NULL,
    "contact" TEXT,
    "includeLogs" BOOLEAN NOT NULL DEFAULT false,
    "logs" TEXT,
    "appVersion" TEXT,
    "buildNumber" INTEGER,
    "platform" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT "AppFeedback_pkey" PRIMARY KEY ("id")
);

-- -----------------------------------------------------------------------------
-- 2. 补齐 8 个缺失的列
--    ADD COLUMN IF NOT EXISTS：已存在则跳过，不会覆盖已有数据。
-- -----------------------------------------------------------------------------

ALTER TABLE "User"
    ADD COLUMN IF NOT EXISTS "isMuted" BOOLEAN NOT NULL DEFAULT false,
    ADD COLUMN IF NOT EXISTS "mutedUntil" TIMESTAMP(3),
    ADD COLUMN IF NOT EXISTS "mutedReason" TEXT,
    ADD COLUMN IF NOT EXISTS "reputation" INTEGER NOT NULL DEFAULT 100;

ALTER TABLE "Poll"
    ADD COLUMN IF NOT EXISTS "shareCode" TEXT,
    ADD COLUMN IF NOT EXISTS "topicId" INTEGER,
    ADD COLUMN IF NOT EXISTS "reviewReason" TEXT;

ALTER TABLE "UserSetting"
    ADD COLUMN IF NOT EXISTS "blockedKeywords" TEXT[] DEFAULT ARRAY[]::TEXT[];

-- -----------------------------------------------------------------------------
-- 3. 补齐 10 个索引 / 唯一约束
--    Prisma 的 @unique / @@unique 在 PostgreSQL 里是 UNIQUE INDEX，不是约束。
-- -----------------------------------------------------------------------------

CREATE UNIQUE INDEX IF NOT EXISTS "Poll_shareCode_key" ON "Poll"("shareCode");

CREATE UNIQUE INDEX IF NOT EXISTS "Topic_name_key" ON "Topic"("name");
CREATE UNIQUE INDEX IF NOT EXISTS "Topic_slug_key" ON "Topic"("slug");
CREATE INDEX IF NOT EXISTS "Topic_heat_pollCount_idx"
    ON "Topic"("heat", "pollCount");

CREATE INDEX IF NOT EXISTS "TopicFollow_topicId_idx"
    ON "TopicFollow"("topicId");
CREATE UNIQUE INDEX IF NOT EXISTS "TopicFollow_userId_topicId_key"
    ON "TopicFollow"("userId", "topicId");

CREATE INDEX IF NOT EXISTS "PollDraft_userId_updatedAt_idx"
    ON "PollDraft"("userId", "updatedAt");

CREATE UNIQUE INDEX IF NOT EXISTS "AppUpdateConfig_platform_key"
    ON "AppUpdateConfig"("platform");

CREATE INDEX IF NOT EXISTS "AppFeedback_userId_createdAt_idx"
    ON "AppFeedback"("userId", "createdAt");
CREATE INDEX IF NOT EXISTS "AppFeedback_category_createdAt_idx"
    ON "AppFeedback"("category", "createdAt");

-- -----------------------------------------------------------------------------
-- 4. 补齐 5 个外键
--    PostgreSQL 没有 ADD CONSTRAINT IF NOT EXISTS，用 DO 块查 pg_constraint 幂等。
-- -----------------------------------------------------------------------------

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'Poll_topicId_fkey') THEN
        ALTER TABLE "Poll" ADD CONSTRAINT "Poll_topicId_fkey"
            FOREIGN KEY ("topicId") REFERENCES "Topic"("id")
            ON DELETE SET NULL ON UPDATE CASCADE;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'TopicFollow_userId_fkey') THEN
        ALTER TABLE "TopicFollow" ADD CONSTRAINT "TopicFollow_userId_fkey"
            FOREIGN KEY ("userId") REFERENCES "User"("id")
            ON DELETE RESTRICT ON UPDATE CASCADE;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'TopicFollow_topicId_fkey') THEN
        ALTER TABLE "TopicFollow" ADD CONSTRAINT "TopicFollow_topicId_fkey"
            FOREIGN KEY ("topicId") REFERENCES "Topic"("id")
            ON DELETE CASCADE ON UPDATE CASCADE;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'PollDraft_userId_fkey') THEN
        ALTER TABLE "PollDraft" ADD CONSTRAINT "PollDraft_userId_fkey"
            FOREIGN KEY ("userId") REFERENCES "User"("id")
            ON DELETE RESTRICT ON UPDATE CASCADE;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'AppFeedback_userId_fkey') THEN
        ALTER TABLE "AppFeedback" ADD CONSTRAINT "AppFeedback_userId_fkey"
            FOREIGN KEY ("userId") REFERENCES "User"("id")
            ON DELETE SET NULL ON UPDATE CASCADE;
    END IF;
END $$;

-- -----------------------------------------------------------------------------
-- 5. 默认数据：预置一行「关闭」状态的更新配置
--    避免首次并发请求同时 upsert；且 enabled=false / forceUpdate=false，
--    上线后不会误触发任何更新弹窗。由管理后台再显式开启。
-- -----------------------------------------------------------------------------

INSERT INTO "AppUpdateConfig" (
    "platform", "latestVersion", "latestBuild", "minBuild",
    "forceUpdate", "enabled", "title", "releaseNotes", "updateUrl", "updatedAt"
)
VALUES (
    'android', '1.0.0', 1, 1,
    false, false, '发现新版本', '优化体验与稳定性。', '', CURRENT_TIMESTAMP
)
ON CONFLICT ("platform") DO NOTHING;

-- 说明：AdPlacement / Announcement 的默认行不在这里插入——后端
--       ContentService.ensureDefaultAds() / ensureDefaultAnnouncements()
--       会在首次调用 /content/ads、/content/announcements 时自动 upsert，
--       手写反而容易与后端文案不一致。

-- -----------------------------------------------------------------------------
-- 6. 事务内自检：任一缺失直接抛错并回滚整个事务
-- -----------------------------------------------------------------------------

DO $$
DECLARE
    missing_tables  text;
    missing_columns text;
BEGIN
    SELECT string_agg(t, ', ') INTO missing_tables
    FROM (VALUES ('Topic'), ('TopicFollow'), ('PollDraft'),
                 ('AppUpdateConfig'), ('AppFeedback')) AS v(t)
    WHERE NOT EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = v.t
    );
    IF missing_tables IS NOT NULL THEN
        RAISE EXCEPTION 'Migration incomplete, missing tables: %', missing_tables;
    END IF;

    SELECT string_agg(c, ', ') INTO missing_columns
    FROM (VALUES
        ('User', 'isMuted'), ('User', 'mutedUntil'), ('User', 'mutedReason'),
        ('User', 'reputation'), ('Poll', 'shareCode'), ('Poll', 'topicId'),
        ('Poll', 'reviewReason'), ('UserSetting', 'blockedKeywords')
    ) AS v(tbl, c)
    WHERE NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = v.tbl AND column_name = v.c
    );
    IF missing_columns IS NOT NULL THEN
        RAISE EXCEPTION 'Migration incomplete, missing columns: %', missing_columns;
    END IF;
END $$;

COMMIT;

-- =============================================================================
-- 执行后建议再跑一次人工核对（可选）：
--   SELECT tablename FROM pg_tables WHERE schemaname='public' ORDER BY 1;  -- 应 >= 24 张
--   \d "AppUpdateConfig"
--   SELECT * FROM "AppUpdateConfig";
-- =============================================================================
