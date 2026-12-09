import { Test, TestingModule } from '@nestjs/testing';
import { INestApplication, ValidationPipe } from '@nestjs/common';
import request from 'supertest';
import { App } from 'supertest/types';
import { AppModule } from './../src/app.module';
import { ApiResponseInterceptor } from './../src/common/api-response.interceptor';
import { HttpExceptionFilter } from './../src/common/http-exception.filter';

describe('AppController (e2e)', () => {
  let app: INestApplication<App>;

  beforeEach(async () => {
    const moduleFixture: TestingModule = await Test.createTestingModule({
      imports: [AppModule],
    }).compile();

    app = moduleFixture.createNestApplication();
    // 与 src/main.ts 保持一致的全局配置，断言才有意义。
    app.useGlobalPipes(
      new ValidationPipe({
        whitelist: true,
        transform: true,
        forbidNonWhitelisted: true,
      }),
    );
    app.useGlobalInterceptors(new ApiResponseInterceptor());
    app.useGlobalFilters(new HttpExceptionFilter());
    await app.init();
  });

  it('/ (GET)', async () => {
    const res = await request(app.getHttpServer()).get('/').expect(200);
    expect(res.body.success).toBe(true);
    expect(res.body.data).toMatchObject({
      name: 'anonymous-polls-api',
      status: 'ok',
      version: '1.0.0',
    });
    expect(typeof res.body.timestamp).toBe('string');
  });

  afterEach(async () => {
    await app.close();
  });
});
