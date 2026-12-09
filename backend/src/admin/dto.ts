import {
  IsArray,
  IsBoolean,
  IsEnum,
  IsInt,
  IsOptional,
  IsPositive,
  IsString,
  Matches,
  MaxLength,
  Min,
} from 'class-validator';

export class UpdateReportDto {
  @IsEnum(['RESOLVED', 'REJECTED'])
  status: 'RESOLVED' | 'REJECTED';

  @IsOptional()
  @IsString()
  result?: string;
}

export class UpdateUserStatusDto {
  @IsEnum(['ACTIVE', 'BANNED', 'DELETED'])
  status: 'ACTIVE' | 'BANNED' | 'DELETED';

  @IsOptional()
  @IsInt()
  @IsPositive()
  muteDays?: number;

  @IsOptional()
  @IsString()
  reason?: string;
}

export class ModerationDto {
  @IsOptional()
  @IsString()
  status?: string;

  @IsOptional()
  @IsString()
  result?: string;
}

export class UpsertCustomRoleDto {
  @IsString()
  name: string;

  @IsString()
  badge: string;

  @IsOptional()
  @IsString()
  badgeColor?: string;

  @IsArray()
  @IsEnum(
    [
      'REPORT_MANAGE',
      'USER_BAN',
      'USER_DELETE',
      'POLL_MODERATE',
      'COMMENT_MODERATE',
      'AD_MANAGE',
      'ANNOUNCEMENT_MANAGE',
      'ROLE_MANAGE',
    ],
    { each: true },
  )
  permissions: string[];
}

export class AssignRoleDto {
  @IsOptional()
  @IsEnum([
    'GUEST',
    'USER',
    'REVIEWER',
    'REPORT_HANDLER',
    'AD_MANAGER',
    'ADMIN',
    'SUPER_ADMIN',
  ])
  role?:
    | 'GUEST'
    | 'USER'
    | 'REVIEWER'
    | 'REPORT_HANDLER'
    | 'AD_MANAGER'
    | 'ADMIN'
    | 'SUPER_ADMIN';

  @IsOptional()
  @IsInt()
  customRoleId?: number;

  @IsOptional()
  @IsString()
  badge?: string;
}

export class UpsertAdDto {
  @IsString()
  key: string;

  @IsString()
  title: string;

  @IsOptional()
  @IsString()
  body?: string;

  @IsOptional()
  @IsString()
  imageUrl?: string;

  @IsOptional()
  @IsString()
  linkUrl?: string;

  @IsOptional()
  @IsBoolean()
  enabled?: boolean;

  @IsOptional()
  @IsInt()
  sortOrder?: number;
}

export class UpsertAnnouncementDto {
  @IsString()
  key: string;

  @IsString()
  title: string;

  @IsString()
  body: string;

  @IsOptional()
  @IsBoolean()
  enabled?: boolean;

  @IsOptional()
  @IsBoolean()
  showEveryLaunch?: boolean;
}

export class UpsertUpdateConfigDto {
  @IsOptional()
  @IsString()
  @Matches(/^[a-z][a-z0-9_-]{1,31}$/)
  platform?: string;

  @IsString()
  @Matches(/^\d+\.\d+\.\d+$/)
  latestVersion: string;

  @IsInt()
  @Min(1)
  latestBuild: number;

  @IsInt()
  @Min(1)
  minBuild: number;

  @IsBoolean()
  forceUpdate: boolean;

  @IsBoolean()
  enabled: boolean;

  @IsString()
  @MaxLength(120)
  title: string;

  @IsString()
  @MaxLength(2000)
  releaseNotes: string;

  // 允许空串（未配置下载地址），但强制更新时必须是合法 http(s) URL，
  // 该条件由 AdminService.saveUpdateConfig 做服务端校验。
  @IsString()
  @MaxLength(2048)
  updateUrl: string;
}
