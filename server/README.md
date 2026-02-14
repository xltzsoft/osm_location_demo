# OpenStreetMap 瓦片代理 - Redis 高性能版

## 性能优化特性

| 特性 | 说明 | 效果 |
|-----|------|------|
| **Redis 内存缓存** | 瓦片数据存储在 Redis 内存中 | 响应时间 <1ms |
| **请求合并** | 相同瓦片的并发请求只触发一次上游请求 | 减少 80%+ 上游流量 |
| **分布式锁** | 使用 Redis SETNX 实现锁 | 防止惊群效应 |
| **CURL 复用** | 单个请求复用 CURL 句柄 | 减少连接开销 |
| **文件备份** | Redis 故障时自动使用文件缓存 | 高可用保障 |
| **异步写入** | 文件备份使用非阻塞 I/O | 不影响响应速度 |

## 部署步骤

### 1. 确保 Redis 扩展已安装

```bash
# 检查 PHP Redis 扩展
php -m | grep redis

# 如未安装，宝塔面板：软件商店 → PHP → 设置 → 安装扩展 → redis
```

### 2. 上传新版 index.php

替换 `/www/wwwroot/map.stzo.cn/index.php`

### 3. 配置 Redis（如需）

编辑 index.php 第 23-30 行：

```php
'redis' => [
    'host' => '127.0.0.1',
    'port' => 6379,
    'password' => null,  // 如有密码请填写
    'database' => 0,
],
```

### 4. 验证部署

```bash
# 健康检查
curl https://map.stzo.cn/?health=1

# 测试瓦片（观察 X-Cache 头）
curl -I https://map.stzo.cn/voyager/10/843/392.png
```

## 响应头说明

| X-Cache 值 | 含义 |
|-----------|------|
| `REDIS` | 从 Redis 内存返回 |
| `FILE` | 从文件缓存返回（已回写 Redis）|
| `REDIS-WAIT` | 等待其他请求完成后从 Redis 返回 |
| `UPSTREAM` | 从上游获取（已缓存）|

## 管理后台

访问：`https://map.stzo.cn/?admin=1`

功能：
- 查看 Redis 连接状态
- 查看 Redis 键数量和内存使用
- 查看文件缓存统计
- 清理 Redis / 文件 / 全部缓存

## 性能对比

| 场景 | 旧版（纯文件）| 新版（Redis）|
|-----|-------------|-------------|
| 缓存命中 | ~5-10ms | **<1ms** |
| 并发 100 请求 | 阻塞严重 | **无阻塞** |
| 冷启动（相同瓦片 x10）| 10 次上游请求 | **1 次上游请求** |

## PHP-FPM 优化建议

配合 Redis 缓存，建议调整 PHP-FPM 配置：

```ini
; /www/server/php/82/etc/php-fpm.conf

pm = dynamic
pm.max_children = 50
pm.start_servers = 10
pm.min_spare_servers = 5
pm.max_spare_servers = 20
pm.max_requests = 500
```
